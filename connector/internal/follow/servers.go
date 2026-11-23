package follow

import (
	"context"
	"encoding/json"
	"fmt"
	"sync"
	"time"

	"github.com/nerdr-dev/nerdr-mobile/connector/internal/nerdrapi"
)

// localMachine is how `nerdr api --servers` names this machine. Its
// folders are followed on their own, with `nerdr api`, so it is left out
// here.
const localMachine = "local"

// servers follows the other machines through one `nerdr api --servers`,
// connecting to it again when it ends. Which machines there are, and how
// each is, comes from it: its welcome and its machine events. Each request
// for a machine is sent on that one connection, naming the machine.
type servers struct {
	cfg Config
	h   Handler

	mu       sync.Mutex
	order    []string // the machines, as they came
	machines map[string]*Folder
	conn     *nerdrapi.Client // while connected
}

func newServers(cfg Config, h Handler) *servers {
	return &servers{cfg: cfg, h: h, machines: map[string]*Folder{}}
}

// run keeps the connection to `nerdr api --servers` until ctx ends.
func (s *servers) run(ctx context.Context) {
	said := ""
	for ctx.Err() == nil {
		c, err := s.cfg.Servers(ctx)
		if err == nil {
			if _, err = c.Call("subscribe", nil); err != nil {
				c.Close()
			}
		}
		if err != nil {
			if err.Error() != said && s.cfg.Log != nil && ctx.Err() == nil {
				s.cfg.Log("reaching the other machines with nerdr api --servers: %v", err)
			}
			said = err.Error()
			s.down("the other machines are not reached: " + err.Error())
		} else {
			said = ""
			s.connected(c)
			for line := range c.Events() {
				s.event(c, line)
			}
			c.Close()
			s.down("the connection to nerdr api --servers ended")
		}
		select {
		case <-ctx.Done():
		case <-time.After(s.cfg.Retry):
		}
	}
}

// connected takes c as the connection, and the machines in its welcome.
// The machine events subscribe brings say the same, and later changes.
func (s *servers) connected(c *nerdrapi.Client) {
	s.mu.Lock()
	s.conn = c
	now := map[string]bool{}
	for _, m := range c.Welcome.Machines {
		now[m.Machine] = true
	}
	var gone []Folder
	kept := s.order[:0]
	for _, name := range s.order {
		if now[name] {
			kept = append(kept, name)
			continue
		}
		f := *s.machines[name]
		delete(s.machines, name)
		gone = append(gone, Folder{Machine: name, Folder: f.Folder,
			Error: "no longer among [[servers]] of nerdr's config", Gone: true})
	}
	s.order = kept
	s.mu.Unlock()
	// A machine taken out of the config while the connection was down
	// is gone, not down.
	for _, f := range gone {
		s.h.Folder(f, nil)
	}
	for _, m := range c.Welcome.Machines {
		s.machine(c, m)
	}
}

// event hands on one line of `nerdr api --servers`, by its machine.
func (s *servers) event(c *nerdrapi.Client, line json.RawMessage) {
	var ev struct {
		Event string `json:"event"`
		nerdrapi.Machine
	}
	if json.Unmarshal(line, &ev) != nil || ev.Machine.Machine == "" || ev.Machine.Machine == localMachine {
		return
	}
	if ev.Event == "machine" {
		s.machine(c, ev.Machine)
		return
	}
	s.mu.Lock()
	f := s.machines[ev.Machine.Machine]
	var at Folder
	if f != nil {
		at = *f
	}
	s.mu.Unlock()
	if f != nil && at.Running {
		s.h.Event(at.Machine, at.Folder, line)
	}
}

// machine records how m is, as nerdr api --servers said it.
func (s *servers) machine(c *nerdrapi.Client, m nerdrapi.Machine) {
	if m.Machine == "" || m.Machine == localMachine {
		return
	}
	f := Folder{Machine: m.Machine, Folder: m.Root}
	switch m.Status {
	case "connected":
		f.Running, f.Nerdr = true, m.Version
	case "connecting":
		f.Error = "connecting"
	default:
		f.Error = m.Error
		if f.Error == "" {
			f.Error = "not reached"
		}
	}
	var caller Caller
	if f.Running {
		caller = machineCaller{c, m.Machine}
	}
	s.set(f, caller)
}

// down marks every machine not reached, for why.
func (s *servers) down(why string) {
	s.mu.Lock()
	s.conn = nil
	var list []Folder
	for _, name := range s.order {
		list = append(list, *s.machines[name])
	}
	s.mu.Unlock()
	for _, f := range list {
		s.set(Folder{Machine: f.Machine, Folder: f.Folder, Error: why}, nil)
	}
}

// set records f, keeping the folder the machine was last reached in, and
// tells the handler when it changed.
func (s *servers) set(f Folder, c Caller) {
	s.mu.Lock()
	was := s.machines[f.Machine]
	if was == nil {
		was = &Folder{}
		s.machines[f.Machine] = was
		s.order = append(s.order, f.Machine)
	}
	if f.Folder == "" {
		f.Folder = was.Folder
	}
	changed := *was != f
	*was = f
	s.mu.Unlock()
	if changed {
		s.h.Folder(f, c)
	}
}

func (s *servers) list() []Folder {
	s.mu.Lock()
	defer s.mu.Unlock()
	out := []Folder{}
	for _, name := range s.order {
		out = append(out, *s.machines[name])
	}
	return out
}

func (s *servers) client(machine string) (Caller, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	f := s.machines[machine]
	switch {
	case f == nil:
		return nil, fmt.Errorf("the connector does not reach a machine %q", machine)
	case !f.Running || s.conn == nil:
		return nil, fmt.Errorf("%s is not reached: %s", machine, f.Error)
	}
	return machineCaller{s.conn, machine}, nil
}

// machineCaller sends requests to one machine through
// `nerdr api --servers`.
type machineCaller struct {
	c       *nerdrapi.Client
	machine string
}

func (m machineCaller) Call(op string, params map[string]json.RawMessage) (json.RawMessage, error) {
	p := make(map[string]json.RawMessage, len(params)+1)
	for k, v := range params {
		p[k] = v
	}
	p["machine"], _ = json.Marshal(m.machine)
	return m.c.Call(op, p)
}
