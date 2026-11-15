// Package follow keeps a connection to the nerdr of each folder: it
// subscribes, tries again when there is none, and hands on nerdr's events.
// Both `serve` and `watch` are built on it.
package follow

import (
	"context"
	"encoding/json"
	"fmt"
	"sync"
	"time"

	"github.com/nerdr-dev/nerdr-mobile/connector/internal/nerdrapi"
)

// Config is what to follow.
type Config struct {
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

// Handler is told what happens. The calls for one folder come in order,
// from one goroutine; those for different folders can come at once.
type Handler interface {
	// Folder is called when a folder's nerdr was reached, with its
	// connection, or no longer is, with nil.
	Folder(f Folder, c *nerdrapi.Client)
	// Event is one of nerdr's events, the line as nerdr sent it.
	Event(folder string, line json.RawMessage)
}

// Follower follows the folders of its Config.
type Follower struct {
	cfg Config
	h   Handler

	mu      sync.Mutex
	folders map[string]*Folder
	clients map[string]*nerdrapi.Client
}

// New makes a follower; Start sets it going.
func New(cfg Config, h Handler) *Follower {
	if cfg.Retry <= 0 {
		cfg.Retry = 5 * time.Second
	}
	fo := &Follower{cfg: cfg, h: h, folders: map[string]*Folder{}, clients: map[string]*nerdrapi.Client{}}
	for _, f := range cfg.Folders {
		fo.folders[f] = &Folder{Folder: f, Error: "connecting"}
	}
	return fo
}

// Start follows every folder until ctx ends.
func (fo *Follower) Start(ctx context.Context) {
	for _, f := range fo.cfg.Folders {
		go fo.follow(ctx, f)
	}
}

// follow keeps a connection to folder's nerdr, trying again when there is
// none, and passes its events on.
func (fo *Follower) follow(ctx context.Context, folder string) {
	for ctx.Err() == nil {
		c, err := fo.cfg.Dial(ctx, folder)
		if err == nil {
			if _, err = c.Call("subscribe", nil); err != nil {
				c.Close()
			}
		}
		if err != nil {
			fo.set(Folder{Folder: folder, Error: err.Error()}, nil)
		} else {
			fo.set(Folder{Folder: folder, Running: true, Nerdr: c.Welcome.Version}, c)
			for ev := range c.Events() {
				fo.h.Event(folder, ev)
			}
			c.Close()
			fo.set(Folder{Folder: folder, Error: "the connection to nerdr ended"}, nil)
		}
		select {
		case <-ctx.Done():
		case <-time.After(fo.cfg.Retry):
		}
	}
}

// set records how folder is, and tells the handler when that changed.
func (fo *Follower) set(f Folder, c *nerdrapi.Client) {
	fo.mu.Lock()
	changed := *fo.folders[f.Folder] != f
	*fo.folders[f.Folder] = f
	if c == nil {
		delete(fo.clients, f.Folder)
	} else {
		fo.clients[f.Folder] = c
	}
	fo.mu.Unlock()
	if changed {
		fo.h.Folder(f, c)
	}
}

// List is every folder and how it is, in the order of the Config.
func (fo *Follower) List() []Folder {
	fo.mu.Lock()
	defer fo.mu.Unlock()
	out := []Folder{}
	for _, f := range fo.cfg.Folders {
		out = append(out, *fo.folders[f])
	}
	return out
}

// Client is the connection to folder's nerdr; "" is the folder when
// there is only one.
func (fo *Follower) Client(folder string) (*nerdrapi.Client, error) {
	if folder == "" && len(fo.cfg.Folders) == 1 {
		folder = fo.cfg.Folders[0]
	}
	fo.mu.Lock()
	defer fo.mu.Unlock()
	f := fo.folders[folder]
	if f == nil {
		if folder == "" {
			return nil, fmt.Errorf("say which folder: the connector serves %d", len(fo.cfg.Folders))
		}
		return nil, fmt.Errorf("the connector does not serve the folder %q", folder)
	}
	if c := fo.clients[folder]; c != nil {
		return c, nil
	}
	return nil, fmt.Errorf("nerdr is not reached in %s: %s", folder, f.Error)
}
