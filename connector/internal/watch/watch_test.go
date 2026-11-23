package watch

import (
	"bufio"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net"
	"os"
	"os/exec"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/nerdr-dev/nerdr-mobile/connector/internal/follow"
	"github.com/nerdr-dev/nerdr-mobile/connector/internal/nerdrapi"
)

// TestMain runs the test binary as a stand-in for `nerdr api` when asked:
// it joins its standard input and output to the test, which plays nerdr.
func TestMain(m *testing.M) {
	if addr := os.Getenv("FAKE_NERDR_API"); addr != "" {
		conn, err := net.Dial("tcp", addr)
		if err != nil {
			os.Exit(1)
		}
		go func() { _, _ = io.Copy(conn, os.Stdin); conn.Close() }()
		_, _ = io.Copy(os.Stdout, conn)
		os.Exit(0)
	}
	os.Exit(m.Run())
}

// fakeNerdr plays nerdr's API to one connection at a time.
type fakeNerdr struct {
	ln net.Listener

	mu    sync.Mutex
	conn  net.Conn
	state string // the answer to state
	down  bool   // nerdr does not run: a connection is closed at once
	// asked is sent to each time state has been answered.
	asked chan struct{}
}

func (f *fakeNerdr) serve() {
	for {
		conn, err := f.ln.Accept()
		if err != nil {
			return
		}
		f.mu.Lock()
		f.conn = conn
		down := f.down
		f.mu.Unlock()
		if down {
			conn.Close()
			continue
		}
		f.line(`{"api":1,"version":"v0.0.0-fake","root":"/work"}`)
		sc := bufio.NewScanner(conn)
		for sc.Scan() {
			var req struct {
				ID json.RawMessage `json:"id"`
				Op string          `json:"op"`
			}
			_ = json.Unmarshal(sc.Bytes(), &req)
			f.mu.Lock()
			state := f.state
			f.mu.Unlock()
			if req.Op == "state" {
				f.line(fmt.Sprintf(`{"id":%s,"result":%s}`, req.ID, state))
				f.asked <- struct{}{}
			} else {
				f.line(fmt.Sprintf(`{"id":%s,"result":{}}`, req.ID))
			}
		}
	}
}

// line sends one line, an answer or an event, as nerdr would.
func (f *fakeNerdr) line(s string) {
	f.mu.Lock()
	defer f.mu.Unlock()
	_, _ = io.WriteString(f.conn, s+"\n")
}

func (f *fakeNerdr) setState(s string) {
	f.mu.Lock()
	f.state = s
	f.mu.Unlock()
}

func agentEvent(id, state string) string {
	return fmt.Sprintf(`{"event":"agent","tab_id":"t-%s","name":"tab-%s","agent":{"id":%q,"num":1,"kind":"claude","state":%q},"was":"working","screen":"SECRET"}`, id, id, id, state)
}

func TestWatch(t *testing.T) {
	ctx, cancel := context.WithTimeout(context.Background(), 20*time.Second)
	defer cancel()
	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer ln.Close()
	// At the start, a already asks: that is counted, not announced.
	nerdr := &fakeNerdr{ln: ln, asked: make(chan struct{}, 8), state: `{"tabs":[{"id":"t-a","name":"tab-a","agents":[{"id":"a","num":1,"kind":"claude","state":"blocked"}]}],"waiting":["a"],"questions":[]}`}
	go nerdr.serve()

	msgs := make(chan Message, 64)
	go func() {
		_ = Run(ctx, Config{
			Config: follow.Config{
				Folders: []string{"/work"},
				Retry:   10 * time.Millisecond,
				Dial: func(ctx context.Context, folder string) (*nerdrapi.Client, error) {
					cmd := exec.CommandContext(ctx, os.Args[0])
					cmd.Env = append(os.Environ(), "FAKE_NERDR_API="+ln.Addr().String())
					return nerdrapi.Start(cmd)
				},
			},
			Delay:  100 * time.Millisecond,
			Forget: 500 * time.Millisecond,
			Notify: func(_ context.Context, m Message) { msgs <- m },
		})
	}()

	var all []Message
	// next is the next message that is not only a count.
	next := func(what string) Message {
		t.Helper()
		for {
			select {
			case m := <-msgs:
				all = append(all, m)
				if m.Type != Badge {
					return m
				}
			case <-ctx.Done():
				t.Fatalf("no %s", what)
			}
		}
	}
	// expect is next, checked: a notify of kind for the agent or question
	// id, or with kind "" a retract of the notification key.
	expect := func(what, kind, id string, badge int) Message {
		t.Helper()
		m := next(what)
		if kind == "" {
			if m.Type != Retract || m.Key != id || m.Badge != badge {
				t.Fatalf("%s: got %+v, want a retract of %s with badge %d", what, m, id, badge)
			}
			return m
		}
		if m.Type != Notify || m.Kind != kind || (m.AgentID != id && string(m.QuestionID) != id) || m.Badge != badge {
			t.Fatalf("%s: got %+v, want a notify %s of %s with badge %d", what, m, kind, id, badge)
		}
		return m
	}

	select {
	case <-nerdr.asked:
	case <-ctx.Done():
		t.Fatal("the state was never asked for")
	}

	// b asks and goes on at once: never mentioned. c is done: mentioned.
	// An event is told twice only once.
	nerdr.line(agentEvent("b", "blocked"))
	nerdr.line(agentEvent("b", "working"))
	nerdr.line(agentEvent("c", "done"))
	nerdr.line(agentEvent("c", "done"))
	nerdr.line(`{"event":"waiting","waiting":["a","c"]}`)
	c := expect("c done", Done, "c", 2)
	if c.Folder != "/work" || c.TabID != "t-c" || c.Tab != "tab-c" || c.AgentNum != 1 || c.AgentKind != "claude" || c.Key == "" {
		t.Errorf("c done = %+v", c)
	}

	// c is looked at: its notification goes. Then d asks.
	nerdr.line(`{"event":"waiting","waiting":["a"]}`)
	nerdr.line(agentEvent("c", "idle"))
	expect("c retracted", "", c.Key, 1)
	nerdr.line(agentEvent("d", "blocked"))
	nerdr.line(`{"event":"waiting","waiting":["a","d"]}`)
	d := expect("d asks", Asks, "d", 2)

	// nerdr asks about d's plugin, and is answered.
	nerdr.line(`{"event":"question","question":{"id":4,"kind":"plugin_run","text":"SECRET","agent":"d","values":{"k":"SECRET"}}}`)
	q := expect("question", Question, "4", 3)
	if q.QuestionKind != "plugin_run" || q.Tab != "tab-d" || q.AgentID != "" {
		t.Errorf("question = %+v", q)
	}
	nerdr.line(`{"event":"answered","question_id":4}`)
	expect("question retracted", "", q.Key, 2)

	// Events were lost: the state is taken again. a and d are gone from
	// it, in no order, and e asks, which is news now.
	nerdr.setState(`{"tabs":[{"id":"t-e","name":"tab-e","agents":[{"id":"e","num":2,"kind":"codex","state":"blocked"}]}],"waiting":["e"],"questions":[]}`)
	nerdr.line(`{"event":"lost"}`)
	gone := map[string]bool{next("a or d retracted").Key: true, next("a or d retracted").Key: true}
	if !gone[d.Key] || len(gone) != 2 {
		t.Errorf("a and d were not both retracted: %v", gone)
	}
	expect("e asks", Asks, "e", 1)

	// nerdr goes and comes back with f done: also news. e is gone.
	nerdr.setState(`{"tabs":[{"id":"t-f","name":"tab-f","agents":[{"id":"f","num":1,"kind":"claude","state":"done"}]}],"waiting":["f"],"questions":[]}`)
	nerdr.mu.Lock()
	nerdr.conn.Close()
	nerdr.mu.Unlock()
	next("e retracted")
	f := expect("f done", Done, "f", 1)

	// nerdr is quit and stays away: f needs no one any longer.
	nerdr.mu.Lock()
	nerdr.down = true
	nerdr.conn.Close()
	nerdr.mu.Unlock()
	expect("f retracted", "", f.Key, 0)

	for _, m := range all {
		if m.Type == Notify && (m.AgentID == "a" || m.AgentID == "b") {
			t.Errorf("%s was mentioned: %+v", m.AgentID, m)
		}
		if line, _ := json.Marshal(m); strings.Contains(string(line), "SECRET") {
			t.Errorf("a message carries more than it should: %s", line)
		}
	}
}

// stateCaller answers state with state, and anything else with {}.
type stateCaller string

func (s stateCaller) Call(op string, _ map[string]json.RawMessage) (json.RawMessage, error) {
	if op == "state" {
		return json.RawMessage(s), nil
	}
	return json.RawMessage(`{}`), nil
}

// TestMachines: a nerdr on another machine is watched as one here is,
// apart from it even where their IDs are the same, and its messages say
// its machine.
func TestMachines(t *testing.T) {
	w := &watcher{cfg: Config{Delay: 10 * time.Millisecond, Salt: "salt", Log: t.Logf},
		out: make(chan Message, 16), folders: map[string]*folder{}, badge: -1}
	idle := stateCaller(`{"tabs":[{"id":"t-a","name":"tab-a","agents":[{"id":"a","num":1,"kind":"claude","state":"working"}]}],"waiting":[],"questions":[]}`)
	w.Folder(follow.Folder{Folder: "/work", Running: true}, idle)
	w.Folder(follow.Folder{Machine: "gpu", Folder: "/src", Running: true}, idle)
	w.Event("", "/work", json.RawMessage(agentEvent("a", "blocked")))
	w.Event("gpu", "/src", json.RawMessage(agentEvent("a", "blocked")))

	got := map[string]Message{}
	timeout := time.After(5 * time.Second)
	for len(got) < 2 {
		select {
		case m := <-w.out:
			if m.Type == Notify {
				got[m.Machine] = m
			}
		case <-timeout:
			t.Fatalf("notified of %v only", got)
		}
	}
	here, gpu := got[""], got["gpu"]
	if here.Folder != "/work" || gpu.Folder != "/src" || here.Kind != Asks || gpu.Kind != Asks {
		t.Errorf("messages = %+v, %+v", here, gpu)
	}
	if here.Key == gpu.Key {
		t.Errorf("the same agent ID on two machines has one key, %s", here.Key)
	}
	w.cfg.Salt = "other"
	w.mu.Lock()
	w.want(w.folders["/work"], "aa", Asks, true, Message{})
	other := w.folders["/work"].items["aa"].msg.Key
	w.cfg.Salt = "salt"
	w.want(w.folders["/work"], "aa", Asks, true, Message{})
	same := w.folders["/work"].items["aa"].msg.Key
	w.mu.Unlock()
	if other == same {
		t.Errorf("two connectors' keys for one folder are the same: %s", same)
	}
}

// TestMachineGone: a machine that left [[servers]] has its notifications
// taken away at once, and counts no more.
func TestMachineGone(t *testing.T) {
	w := &watcher{cfg: Config{Delay: 10 * time.Millisecond, Forget: time.Hour, Log: t.Logf},
		out: make(chan Message, 16), folders: map[string]*folder{}, badge: -1}
	w.Folder(follow.Folder{Machine: "gpu", Folder: "/src", Running: true},
		stateCaller(`{"tabs":[{"id":"t-a","name":"tab-a","agents":[{"id":"a","num":1,"kind":"claude","state":"working"}]}],"waiting":["a"],"questions":[]}`))
	w.Event("gpu", "/src", json.RawMessage(agentEvent("a", "blocked")))
	var notified Message
	for notified.Type != Notify {
		select {
		case notified = <-w.out:
		case <-time.After(5 * time.Second):
			t.Fatal("not notified")
		}
	}
	w.Folder(follow.Folder{Machine: "gpu", Folder: "/src", Gone: true}, nil)
	for {
		select {
		case m := <-w.out:
			if m.Type == Retract && m.Key == notified.Key {
				w.mu.Lock()
				defer w.mu.Unlock()
				if len(w.folders) != 0 || w.total() != 0 {
					t.Errorf("gpu is still watched: %d folders, %d need you", len(w.folders), w.total())
				}
				return
			}
		case <-time.After(5 * time.Second):
			t.Fatal("the notification was not taken away")
		}
	}
}
