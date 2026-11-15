// Package serve is the connector's side of the protocol the app speaks
// (docs/protocol.md): JSON lines over any stream, here standard input and
// output under SSH. It keeps a connection to the nerdr of each folder,
// passes requests on and tags nerdr's events with their folder.
package serve

import (
	"bufio"
	"context"
	"encoding/json"
	"io"
	"sync"

	"github.com/nerdr-dev/nerdr-mobile/connector/internal/follow"
	"github.com/nerdr-dev/nerdr-mobile/connector/internal/nerdrapi"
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

// Run serves one app over in and out until in ends.
func Run(ctx context.Context, cfg Config, in io.Reader, out io.Writer) error {
	ctx, cancel := context.WithCancel(ctx)
	defer cancel()
	s := &server{cfg: cfg, out: out}
	s.fo = follow.New(cfg.Config, s)
	s.write(map[string]any{"protocol": Protocol, "connector": cfg.Version, "folders": cfg.Folders})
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
	default:
		c, err := s.fo.Client(folder)
		if err == nil {
			r.Result, err = c.Call(op, req)
		}
		if err != nil {
			r.Result, r.Error = nil, err.Error()
		}
	}
	return r
}
