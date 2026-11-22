// Package serve is the connector's side of the protocol the app speaks
// (docs/protocol.md): JSON lines over any stream, here standard input and
// output under SSH. It keeps a connection to the nerdr of each folder,
// passes requests on and tags nerdr's events with their folder.
package serve

import (
	"bufio"
	"context"
	"encoding/json"
	"errors"
	"io"
	"sync"
	"time"

	"github.com/nerdr-dev/nerdr-mobile/connector/internal/follow"
	"github.com/nerdr-dev/nerdr-mobile/connector/internal/nerdrapi"
	"github.com/nerdr-dev/nerdr-mobile/connector/internal/ports"
	"github.com/nerdr-dev/nerdr-mobile/connector/internal/push"
)

// Protocol is the version of the app's protocol; 0 while it is a draft.
const Protocol = 0

const maxLine = 4 << 20

// Config is what the connector serves.
type Config struct {
	// Version is the connector's own.
	Version string
	// Config says which folders, and how their nerdr is reached.
	follow.Config
	// Push are the devices that are notified; nil if there are none to
	// be had.
	Push *push.Devices
}

type server struct {
	cfg Config
	fo  *follow.Follower

	wmu sync.Mutex
	out io.Writer
}

type reply struct {
	ID     json.RawMessage `json:"id,omitempty"`
	Result any             `json:"result,omitempty"`
	Error  string          `json:"error,omitempty"`
}

// findTime is how long the welcome waits for nerdr to say its folders.
const findTime = 5 * time.Second

// Run serves one app over in and out until in ends.
func Run(ctx context.Context, cfg Config, in io.Reader, out io.Writer) error {
	ctx, cancel := context.WithCancel(ctx)
	defer cancel()
	s := &server{cfg: cfg, out: out}
	s.fo = follow.New(cfg.Config, s)
	// The welcome says the folders nerdr runs in now, if nerdr says them
	// soon; those it finds later come as folder events.
	find, cancelFind := context.WithTimeout(ctx, findTime)
	s.fo.Find(find)
	cancelFind()
	s.write(map[string]any{"protocol": Protocol, "connector": cfg.Version, "folders": s.fo.Folders()})
	s.fo.Start(ctx)
	sc := bufio.NewScanner(in)
	sc.Buffer(make([]byte, 64<<10), maxLine)
	for sc.Scan() {
		if len(sc.Bytes()) > 0 {
			s.write(s.handle(sc.Bytes()))
		}
	}
	return sc.Err()
}

func (s *server) write(v any) {
	line, err := json.Marshal(v)
	if err != nil {
		return
	}
	s.wmu.Lock()
	_, _ = s.out.Write(append(line, '\n'))
	s.wmu.Unlock()
}

// Folder tells the app that a folder's nerdr was reached, or no longer is.
func (s *server) Folder(f follow.Folder, _ *nerdrapi.Client) {
	s.write(struct {
		Event string `json:"event"`
		follow.Folder
	}{"folder", f})
}

// Event passes on one of nerdr's events, with the folder it is from.
func (s *server) Event(folder string, line json.RawMessage) {
	var ev map[string]json.RawMessage
	if json.Unmarshal(line, &ev) != nil {
		return
	}
	ev["folder"], _ = json.Marshal(folder)
	s.write(ev)
}

// handle answers one request of the app's.
func (s *server) handle(line []byte) reply {
	var req map[string]json.RawMessage
	if err := json.Unmarshal(line, &req); err != nil {
		return reply{Error: "a request is one JSON object on a line"}
	}
	r := reply{ID: req["id"]}
	var op, folder string
	_ = json.Unmarshal(req["op"], &op)
	_ = json.Unmarshal(req["folder"], &folder)
	delete(req, "id")
	delete(req, "op")
	delete(req, "folder")
	switch op {
	case "":
		r.Error = "the request has no op"
	case "folders":
		r.Result = s.fo.List()
	case "subscribe":
		r.Error = "the connector sends every folder's events without being asked"
	case "ports":
		// The servers on the machine, for the app to show through SSH.
		ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
		ps, err := ports.List(ctx)
		cancel()
		if r.Result = ps; err != nil {
			r.Result, r.Error = nil, err.Error()
		}
	case "push_devices", "push_register", "push_set", "push_unregister":
		res, err := s.push(op, req)
		if r.Result = res; err != nil {
			r.Result, r.Error = nil, err.Error()
		}
	default:
		c, err := s.fo.Client(folder)
		if err == nil {
			r.Result, err = c.Call(op, req)
		}
		if op == "quit" && errors.Is(err, nerdrapi.ErrEnded) {
			// nerdr can close before it answers a quit.
			r.Result, err = struct{}{}, nil
		}
		if err != nil {
			r.Result, r.Error = nil, err.Error()
		}
	}
	return r
}

// push answers the requests about the devices that are notified.
func (s *server) push(op string, req map[string]json.RawMessage) (any, error) {
	if s.cfg.Push == nil {
		return nil, errors.New("this connector keeps no devices to notify")
	}
	var d push.Device
	_ = json.Unmarshal(req["device"], &d.ID)
	switch op {
	case "push_register":
		_ = json.Unmarshal(req["platform"], &d.Platform)
		_ = json.Unmarshal(req["token"], &d.Token)
		_ = json.Unmarshal(req["name"], &d.Name)
		d, err := s.cfg.Push.Register(d)
		return map[string]string{"device": d.ID}, err
	case "push_set":
		var on bool
		if json.Unmarshal(req["on"], &on) != nil {
			return nil, errors.New("on is true or false")
		}
		return struct{}{}, s.cfg.Push.Set(d.ID, on)
	case "push_unregister":
		return struct{}{}, s.cfg.Push.Unregister(d.ID)
	}
	list, err := s.cfg.Push.List()
	for i := range list {
		list[i].Token = ""
	}
	if list == nil {
		list = []push.Device{}
	}
	return list, err
}
