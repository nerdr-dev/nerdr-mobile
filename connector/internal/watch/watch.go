// Package watch is the connector as a service: it follows the nerdr of
// each folder all the time and says when an agent, or nerdr itself, needs
// you, so that a phone can be notified while the app is closed.
//
// A message says which tab and agent, and whether it asks or is done. It
// never carries what an agent shows: that can hold code and secrets, and
// a notification passes through Google and Apple.
package watch

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"sync"
	"time"

	"github.com/nerdr-dev/nerdr-mobile/connector/internal/follow"
)

// Config is what to watch, and where to say it.
type Config struct {
	follow.Config
	// Delay is how long something must have needed you before it is
	// said. An agent that asks and goes on within it is never mentioned.
	Delay time.Duration
	// Forget is how long a folder's nerdr may be away before what needed
	// you there is taken to need you no longer: its agents have stopped.
	Forget time.Duration
	// Notify is given each message, one at a time.
	Notify func(ctx context.Context, m Message)
	// Log, if set, is told what goes wrong.
	Log func(format string, args ...any)
	// Salt is mixed into each Message's Key, so that two connectors'
	// keys differ: the connector's, push.Salt.
	Salt string
}

// The types of a Message.
const (
	Notify  = "notify"  // something needs you
	Retract = "retract" // it no longer does: take the notification away
	Badge   = "badge"   // only the count changed
)

// The kinds of a notify Message.
const (
	Asks     = "asks"     // an agent asks something, on its screen
	Done     = "done"     // an agent has finished
	Question = "question" // nerdr itself asks, for a yes or no
)

// Message is what a phone is told.
type Message struct {
	Type string `json:"type"`
	// Key names the notification: a later notify with the same key
	// replaces it, and a retract removes it. It gives nothing away.
	Key  string `json:"key,omitempty"`
	Kind string `json:"kind,omitempty"`
	// Badge counts everything that needs you, in every folder.
	Badge int `json:"badge"`

	// Machine is the nerdr's machine, when it is another one than this,
	// and Folder where nerdr runs on it.
	Machine string `json:"machine,omitempty"`
	Folder  string `json:"folder,omitempty"`
	TabID   string `json:"tab_id,omitempty"`
	// Tab is the tab's name.
	Tab string `json:"tab,omitempty"`
	// AgentID, AgentNum and AgentKind are the agent, as in "2:codex".
	AgentID   string `json:"agent_id,omitempty"`
	AgentNum  int    `json:"agent_num,omitempty"`
	AgentKind string `json:"agent_kind,omitempty"`
	// QuestionID and QuestionKind are nerdr's question, as in its API.
	QuestionID   json.RawMessage `json:"question_id,omitempty"`
	QuestionKind string          `json:"question_kind,omitempty"`
}

// item is an agent, or a question of nerdr's, in one folder.
type item struct {
	msg Message
	// want is the kind it needs you for now, "" when it does not; sent
	// is the kind the phone was last told and still shows.
	want, sent string
	timer      *time.Timer
}

// folder is what is known of one folder's nerdr, here or on another
// machine.
type folder struct {
	place   string // as follow.Place
	machine string
	name    string // the folder
	client  follow.Caller
	// synced says a state has been taken: what needed you before the
	// first one is not news.
	synced bool
	// While a state is asked for, events wait in pending. gen tells an
	// answer that came too late from the one waited for.
	syncing bool
	gen     int
	pending []json.RawMessage

	items   map[string]*item // by "a"+agent ID or "q"+question ID
	waiting int
	// forget runs while nerdr is away, and fires when it has been long.
	forget *time.Timer
}

type watcher struct {
	cfg Config
	out chan Message

	mu         sync.Mutex
	folders    map[string]*folder
	badge      int // the count last sent, -1 before the first
	badgeTimer *time.Timer
}

// Run watches until ctx ends.
func Run(ctx context.Context, cfg Config) error {
	if cfg.Log == nil {
		cfg.Log = func(string, ...any) {}
	}
	if cfg.Forget <= 0 {
		cfg.Forget = time.Minute
	}
	cfg.Config.Log = cfg.Log
	w := &watcher{cfg: cfg, out: make(chan Message, 256), folders: map[string]*folder{}, badge: -1}
	follow.New(cfg.Config, w).Start(ctx)
	for {
		select {
		case <-ctx.Done():
			return nil
		case m := <-w.out:
			cfg.Notify(ctx, m)
		}
	}
}

// folder is what is known of the nerdr of folder, on machine. Called
// with w.mu held.
func (w *watcher) folder(machine, name string) *folder {
	place := follow.Place(machine, name)
	fo := w.folders[place]
	if fo == nil {
		fo = &folder{place: place, machine: machine, items: map[string]*item{}}
		w.folders[place] = fo
	}
	if name != "" {
		fo.name = name
	}
	return fo
}

// where names fo in the log.
func (fo *folder) where() string {
	if fo.machine != "" {
		return fo.machine + ":" + fo.name
	}
	return fo.name
}

// Folder takes the state anew each time a folder's nerdr is reached.
func (w *watcher) Folder(f follow.Folder, c follow.Caller) {
	w.mu.Lock()
	defer w.mu.Unlock()
	fo := w.folder(f.Machine, f.Folder)
	fo.client = c
	if f.Gone {
		// Followed no longer: what needed you there is taken away now.
		w.cfg.Log("%s: %s", fo.where(), f.Error)
		if fo.forget != nil {
			fo.forget.Stop()
		}
		fo.syncing, fo.gen = false, fo.gen+1
		for id := range fo.items {
			w.drop(fo, id)
		}
		delete(w.folders, fo.place)
		w.count()
		return
	}
	if c == nil {
		fo.syncing = false
		w.cfg.Log("%s: %s", fo.where(), f.Error)
		if fo.forget == nil {
			fo.forget = time.AfterFunc(w.cfg.Forget, func() { w.forget(fo) })
		}
		return
	}
	if fo.forget != nil {
		fo.forget.Stop()
		fo.forget = nil
	}
	w.cfg.Log("%s: following nerdr %s", fo.where(), f.Nerdr)
	w.sync(fo)
}

// forget takes away everything of a folder whose nerdr has been away for
// long: it was quit, and its agents with it. When it comes back, what
// waits there is counted, not announced, as at the start.
func (w *watcher) forget(fo *folder) {
	w.mu.Lock()
	defer w.mu.Unlock()
	fo.forget = nil
	if fo.client != nil {
		return
	}
	fo.waiting, fo.synced = 0, false
	for id := range fo.items {
		w.drop(fo, id)
	}
	w.count()
}

// Event applies one of nerdr's events.
func (w *watcher) Event(machine, name string, line json.RawMessage) {
	w.mu.Lock()
	defer w.mu.Unlock()
	fo := w.folder(machine, name)
	if fo.syncing {
		fo.pending = append(fo.pending, line)
		return
	}
	w.apply(fo, line)
}

// sync asks for the folder's state; events wait until it has come.
func (w *watcher) sync(fo *folder) {
	fo.gen++
	fo.syncing, fo.pending = true, nil
	gen, c := fo.gen, fo.client
	go func() {
		res, err := c.Call("state", nil)
		w.mu.Lock()
		defer w.mu.Unlock()
		if fo.gen != gen || !fo.syncing {
			return
		}
		fo.syncing = false
		if err != nil {
			w.cfg.Log("%s: state: %v", fo.where(), err)
		} else {
			w.state(fo, res)
		}
		pending := fo.pending
		fo.pending = nil
		for i, line := range pending {
			if fo.syncing { // a lost among them asked for the state again
				fo.pending = append(fo.pending, pending[i:]...)
				break
			}
			w.apply(fo, line)
		}
	}()
}

// The parts of nerdr's API that are read; everything else is ignored.
type apiAgent struct {
	ID    string `json:"id"`
	Num   int    `json:"num"`
	Kind  string `json:"kind"`
	State string `json:"state"`
}

type apiQuestion struct {
	ID   json.RawMessage `json:"id"`
	Kind string          `json:"kind"`
	// Agent is the agent a plugin_run question is about.
	Agent string `json:"agent"`
}

type apiState struct {
	Tabs []struct {
		ID     string     `json:"id"`
		Name   string     `json:"name"`
		Agents []apiAgent `json:"agents"`
	} `json:"tabs"`
	Waiting   []string      `json:"waiting"`
	Questions []apiQuestion `json:"questions"`
}

type apiEvent struct {
	Event      string          `json:"event"`
	TabID      string          `json:"tab_id"`
	Name       string          `json:"name"`
	Agent      *apiAgent       `json:"agent"`
	Waiting    []string        `json:"waiting"`
	Question   *apiQuestion    `json:"question"`
	QuestionID json.RawMessage `json:"question_id"`
}

// state takes nerdr's whole state as the truth. The first time, what
// already needs you is counted but not announced.
func (w *watcher) state(fo *folder, res json.RawMessage) {
	var st apiState
	if err := json.Unmarshal(res, &st); err != nil {
		w.cfg.Log("%s: state: %v", fo.where(), err)
		return
	}
	quiet := !fo.synced
	fo.synced = true
	fo.waiting = len(st.Waiting)
	seen := map[string]bool{}
	for _, t := range st.Tabs {
		for _, a := range t.Agents {
			seen["a"+a.ID] = true
			w.agent(fo, t.ID, t.Name, a, quiet)
		}
	}
	for _, q := range st.Questions {
		seen["q"+string(q.ID)] = true
		w.question(fo, q, quiet)
	}
	for id := range fo.items {
		if !seen[id] {
			w.drop(fo, id)
		}
	}
	w.count()
}

func (w *watcher) apply(fo *folder, line json.RawMessage) {
	var ev apiEvent
	if json.Unmarshal(line, &ev) != nil {
		return
	}
	switch ev.Event {
	case "agent":
		if ev.Agent != nil {
			w.agent(fo, ev.TabID, ev.Name, *ev.Agent, false)
		}
	case "tab_closed":
		for id, it := range fo.items {
			if it.msg.TabID == ev.TabID && it.msg.AgentID != "" {
				w.drop(fo, id)
			}
		}
	case "waiting":
		fo.waiting = len(ev.Waiting)
	case "question":
		if ev.Question != nil {
			w.question(fo, *ev.Question, false)
		}
	case "answered":
		w.drop(fo, "q"+string(ev.QuestionID))
	case "lost":
		if fo.client != nil {
			w.sync(fo)
		}
	}
	w.count()
}

func (w *watcher) agent(fo *folder, tabID, tab string, a apiAgent, quiet bool) {
	id := "a" + a.ID
	if a.State == "gone" {
		w.drop(fo, id)
		return
	}
	kind := ""
	switch a.State {
	case "blocked":
		kind = Asks
	case "done":
		kind = Done
	}
	w.want(fo, id, kind, quiet, Message{
		Machine: fo.machine, Folder: fo.name, TabID: tabID, Tab: tab,
		AgentID: a.ID, AgentNum: a.Num, AgentKind: a.Kind,
	})
}

func (w *watcher) question(fo *folder, q apiQuestion, quiet bool) {
	m := Message{Machine: fo.machine, Folder: fo.name, QuestionID: q.ID, QuestionKind: q.Kind}
	if it := fo.items["a"+q.Agent]; it != nil {
		m.TabID, m.Tab = it.msg.TabID, it.msg.Tab
		m.AgentNum, m.AgentKind = it.msg.AgentNum, it.msg.AgentKind
	}
	w.want(fo, "q"+string(q.ID), Question, quiet, m)
}

// want records that the item id needs you for kind, or with "" that it
// does not, and sees to it that the phone is told once, after the delay.
func (w *watcher) want(fo *folder, id, kind string, quiet bool, m Message) {
	it := fo.items[id]
	if it == nil {
		it = &item{}
		fo.items[id] = it
	}
	sum := sha256.Sum256([]byte(w.cfg.Salt + "\x00" + fo.place + "\x00" + id))
	m.Key = hex.EncodeToString(sum[:8])
	it.msg = m
	if it.want == kind {
		return
	}
	it.want = kind
	if it.timer != nil {
		it.timer.Stop()
	}
	switch {
	case kind == "":
		w.retract(it)
	case quiet:
		it.sent = kind
	default:
		it.timer = time.AfterFunc(w.cfg.Delay, func() {
			w.mu.Lock()
			defer w.mu.Unlock()
			if fo.items[id] != it || it.want != kind || it.sent == kind {
				return
			}
			it.sent = kind
			m := it.msg
			m.Type, m.Kind = Notify, kind
			w.send(m)
		})
	}
}

// drop forgets an agent or question that is gone.
func (w *watcher) drop(fo *folder, id string) {
	it := fo.items[id]
	if it == nil {
		return
	}
	if it.timer != nil {
		it.timer.Stop()
	}
	delete(fo.items, id)
	w.retract(it)
}

// retract takes away the notification of it, if the phone has one.
func (w *watcher) retract(it *item) {
	if it.sent == "" {
		return
	}
	it.sent = ""
	w.send(Message{Type: Retract, Key: it.msg.Key})
}

// total is how much needs you: the waiting agents and nerdr's questions.
func (w *watcher) total() int {
	n := 0
	for _, fo := range w.folders {
		n += fo.waiting
		for _, it := range fo.items {
			if it.msg.AgentID == "" {
				n++
			}
		}
	}
	return n
}

// count sends the count on its own when it has changed and stayed so for
// the delay; a notify or retract in between carries it too.
func (w *watcher) count() {
	if w.badgeTimer != nil || w.total() == w.badge {
		return
	}
	w.badgeTimer = time.AfterFunc(w.cfg.Delay, func() {
		w.mu.Lock()
		defer w.mu.Unlock()
		w.badgeTimer = nil
		if w.total() != w.badge {
			w.send(Message{Type: Badge})
		}
	})
}

// send queues m with the count of now. Called with w.mu held, so it must
// not wait: a slow receiver would make nerdr drop events.
func (w *watcher) send(m Message) {
	m.Badge = w.total()
	select {
	case w.out <- m:
		w.badge = m.Badge
	default:
		w.cfg.Log("dropped a %s: too many wait to be sent", m.Type)
	}
}
