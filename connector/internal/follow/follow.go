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
	// Discover, if set, is asked now and then for the folders nerdr runs
	// in, and each new one is followed too.
	Discover func(ctx context.Context) ([]string, error)
	// Log, if set, is told when Discover fails.
	Log func(format string, args ...any)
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
	ctx     context.Context // Start's, once it was called
	order   []string        // the folders, as they came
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
		fo.add(f)
	}
	return fo
}

// add notes a folder, and says whether it is new.
func (fo *Follower) add(folder string) bool {
	fo.mu.Lock()
	defer fo.mu.Unlock()
	if fo.folders[folder] != nil {
		return false
	}
	fo.order = append(fo.order, folder)
	fo.folders[folder] = &Folder{Folder: folder, Error: "connecting"}
	return true
}

// Find asks Discover once, before Start, so that Folders has the folders
// nerdr runs in now.
func (fo *Follower) Find(ctx context.Context) {
	if fo.cfg.Discover == nil {
		return
	}
	found, err := fo.cfg.Discover(ctx)
	if err != nil && fo.cfg.Log != nil && ctx.Err() == nil {
		fo.cfg.Log("finding the folders nerdr runs in: %v", err)
	}
	for _, f := range found {
		fo.add(f)
	}
}

// Start follows every folder until ctx ends.
func (fo *Follower) Start(ctx context.Context) {
	fo.mu.Lock()
	fo.ctx = ctx
	fo.mu.Unlock()
	for _, f := range fo.Folders() {
		go fo.follow(ctx, f)
	}
	if fo.cfg.Discover != nil {
		go fo.discover(ctx)
	}
}

// Add follows folder too, as Discover finding it would, once Start was
// called.
func (fo *Follower) Add(folder string) {
	fo.mu.Lock()
	ctx := fo.ctx
	fo.mu.Unlock()
	if ctx != nil && fo.add(folder) {
		go fo.follow(ctx, folder)
	}
}

// Follows says whether folder is one of those followed.
func (fo *Follower) Follows(folder string) bool {
	fo.mu.Lock()
	defer fo.mu.Unlock()
	return fo.folders[folder] != nil
}

// discover follows each folder Discover finds. A folder once found is
// followed from then on, also while its nerdr does not run.
func (fo *Follower) discover(ctx context.Context) {
	said := ""
	for ctx.Err() == nil {
		found, err := fo.cfg.Discover(ctx)
		if err != nil && err.Error() != said && fo.cfg.Log != nil && ctx.Err() == nil {
			fo.cfg.Log("finding the folders nerdr runs in: %v", err)
		}
		said = ""
		if err != nil {
			said = err.Error()
		}
		for _, f := range found {
			if fo.add(f) {
				go fo.follow(ctx, f)
			}
		}
		select {
		case <-ctx.Done():
		case <-time.After(fo.cfg.Retry):
		}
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

// List is every folder and how it is, in the order they came.
func (fo *Follower) List() []Folder {
	fo.mu.Lock()
	defer fo.mu.Unlock()
	out := []Folder{}
	for _, f := range fo.order {
		out = append(out, *fo.folders[f])
	}
	return out
}

// Client is the connection to folder's nerdr; "" is the folder when
// there is only one.
func (fo *Follower) Client(folder string) (*nerdrapi.Client, error) {
	fo.mu.Lock()
	defer fo.mu.Unlock()
	if folder == "" && len(fo.order) == 1 {
		folder = fo.order[0]
	}
	f := fo.folders[folder]
	if f == nil {
		if folder == "" {
			return nil, fmt.Errorf("say which folder: the connector serves %d", len(fo.order))
		}
		return nil, fmt.Errorf("the connector does not serve the folder %q", folder)
	}
	if c := fo.clients[folder]; c != nil {
		return c, nil
	}
	return nil, fmt.Errorf("nerdr is not reached in %s: %s", folder, f.Error)
}

// Folders are the folders followed, in the order they came.
func (fo *Follower) Folders() []string {
	fo.mu.Lock()
	defer fo.mu.Unlock()
	return append([]string{}, fo.order...)
}
