// Package serve is the connector's side of the protocol the app speaks
// (docs/protocol.md): JSON lines over any stream, here standard input and
// output under SSH. It keeps a connection to the nerdr of each folder,
// passes requests on and tags nerdr's events with their folder.
package serve

import (
	"bufio"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"sync"
	"time"

	"github.com/nerdr-dev/nerdr-mobile/connector/internal/nerdrapi"
)

// Protocol is the version of the app's protocol; 0 while it is a draft.
const Protocol = 0

const maxLine = 4 << 20

// Config is what the connector serves.
type Config struct {
	// Version is the connector's own.
	Version string
	// Folders are the folders nerdr runs in, as absolute paths.
	Folders []string
	// Dial connects to the nerdr of a folder.
	Dial func(ctx context.Context, folder string) (*nerdrapi.Client, error)
	// Retry is how long to wait before trying a folder again.
	Retry time.Duration
}

// Folder is a folder and whether its nerdr is reached.
type Folder struct {
	Folder  string `json:"folder"`
	Running bool   `json:"running"`
	// Nerdr is nerdr's version there; Error why it is not reached.
	Nerdr string `json:"nerdr,omitempty"`
	Error string `json:"error,omitempty"`
}

type server struct {
	cfg Config

	wmu sync.Mutex
	out io.Writer

	mu      sync.Mutex
	folders map[string]*Folder
	clients map[string]*nerdrapi.Client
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
	if cfg.Retry <= 0 {
		cfg.Retry = 5 * time.Second
	}
	s := &server{cfg: cfg, out: out, folders: map[string]*Folder{}, clients: map[string]*nerdrapi.Client{}}
	for _, f := range cfg.Folders {
		s.folders[f] = &Folder{Folder: f, Error: "connecting"}
	}
	s.write(map[string]any{"protocol": Protocol, "connector": cfg.Version, "folders": cfg.Folders})
	for _, f := range cfg.Folders {
		go s.follow(ctx, f)
	}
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

// follow keeps a connection to folder's nerdr, trying again when there is
// none, and passes its events on.
func (s *server) follow(ctx context.Context, folder string) {
	for ctx.Err() == nil {
		c, err := s.cfg.Dial(ctx, folder)
		if err == nil {
			if _, err = c.Call("subscribe", nil); err != nil {
				c.Close()
			}
		}
		if err != nil {
			s.set(Folder{Folder: folder, Error: err.Error()}, nil)
		} else {
			s.set(Folder{Folder: folder, Running: true, Nerdr: c.Welcome.Version}, c)
			for ev := range c.Events() {
				s.event(folder, ev)
			}
			c.Close()
			s.set(Folder{Folder: folder, Error: "the connection to nerdr ended"}, nil)
		}
		select {
		case <-ctx.Done():
		case <-time.After(s.cfg.Retry):
		}
	}
}

// set records how folder is, and tells the app when that changed.
func (s *server) set(f Folder, c *nerdrapi.Client) {
	s.mu.Lock()
	changed := *s.folders[f.Folder] != f
	*s.folders[f.Folder] = f
	if c == nil {
		delete(s.clients, f.Folder)
	} else {
		s.clients[f.Folder] = c
	}
	s.mu.Unlock()
	if changed {
		s.write(struct {
			Event string `json:"event"`
			Folder
		}{"folder", f})
	}
}

// event passes on one of nerdr's events, with the folder it is from.
func (s *server) event(folder string, line json.RawMessage) {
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
		r.Result = s.list()
	case "subscribe":
		r.Error = "the connector sends every folder's events without being asked"
	default:
		c, err := s.client(folder)
		if err == nil {
			r.Result, err = c.Call(op, req)
		}
		if err != nil {
			r.Result, r.Error = nil, err.Error()
		}
	}
	return r
}

func (s *server) list() []Folder {
	s.mu.Lock()
	defer s.mu.Unlock()
	out := []Folder{}
	for _, f := range s.cfg.Folders {
		out = append(out, *s.folders[f])
	}
	return out
}

// client is the connection to folder's nerdr; "" is the folder when the
// connector serves only one.
func (s *server) client(folder string) (*nerdrapi.Client, error) {
	if folder == "" && len(s.cfg.Folders) == 1 {
		folder = s.cfg.Folders[0]
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	f := s.folders[folder]
	if f == nil {
		if folder == "" {
			return nil, fmt.Errorf("say which folder: the connector serves %d", len(s.cfg.Folders))
		}
		return nil, fmt.Errorf("the connector does not serve the folder %q", folder)
	}
	if c := s.clients[folder]; c != nil {
		return c, nil
	}
	return nil, fmt.Errorf("nerdr is not reached in %s: %s", folder, f.Error)
}
