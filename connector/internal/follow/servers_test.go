package follow

import (
	"encoding/json"
	"sync"
	"testing"

	"github.com/nerdr-dev/nerdr-mobile/connector/internal/nerdrapi"
)

type recorder struct {
	mu      sync.Mutex
	folders []Folder
}

func (r *recorder) Folder(f Folder, _ Caller) {
	r.mu.Lock()
	r.folders = append(r.folders, f)
	r.mu.Unlock()
}

func (r *recorder) Event(string, string, json.RawMessage) {}

func welcome(machines ...nerdrapi.Machine) *nerdrapi.Client {
	return &nerdrapi.Client{Welcome: nerdrapi.Welcome{API: 1, Machines: machines}}
}

// TestServersGone: a machine taken out of [[servers]] while the
// connection was down is said to be gone when it comes back, and is not
// listed any more; the others are as the new welcome says.
func TestServersGone(t *testing.T) {
	r := &recorder{}
	s := newServers(Config{}, r)
	local := nerdrapi.Machine{Machine: "local", Status: "connected", Root: "/work"}
	s.connected(welcome(local,
		nerdrapi.Machine{Machine: "gpu", Status: "connected", Version: "v1", Root: "/src"},
		nerdrapi.Machine{Machine: "box", Status: "down", Error: "no key"}))
	s.down("the connection to nerdr api --servers ended")
	r.folders = nil

	s.connected(welcome(local, nerdrapi.Machine{Machine: "box", Status: "connecting"}))
	list := s.list()
	if len(list) != 1 || list[0].Machine != "box" {
		t.Errorf("list = %+v, want box alone", list)
	}
	var gone *Folder
	for i, f := range r.folders {
		if f.Gone {
			gone = &r.folders[i]
		}
	}
	if gone == nil || gone.Machine != "gpu" || gone.Folder != "/src" || gone.Running {
		t.Errorf("told %+v, want gpu gone", r.folders)
	}
	if _, err := s.client("gpu"); err == nil {
		t.Error("gpu, gone, is still reached")
	}
}
