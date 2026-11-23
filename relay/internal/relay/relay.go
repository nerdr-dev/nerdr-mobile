// Package relay is the hosted server of nerdr's mobile app. Today it is
// the push gateway only: connectors register their devices' push tokens
// and ask for notifications, and the relay sends those on to Firebase,
// whose keys a connector on a user's machine must not hold.
//
// A connector is known by its Ed25519 key and signs each request; there
// is no sign-in yet. See README.md for the API.
package relay

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"regexp"
	"sync"
	"time"
)

// Device is a phone, as its connector registered it.
type Device struct {
	ID       string `json:"id"`
	Platform string `json:"platform"` // "android" or "ios"
	Token    string `json:"token"`    // its push token
}

// Message is what a phone is told: which tab and agent, and whether it
// asks or is done. It has no field for what an agent shows, and never
// may: a notification passes through Google and Apple.
type Message struct {
	Type  string `json:"type"` // "notify", "retract" or "badge"
	Key   string `json:"key,omitempty"`
	Kind  string `json:"kind,omitempty"` // "asks", "done" or "question"
	Badge int    `json:"badge"`

	Folder       string `json:"folder,omitempty"`
	TabID        string `json:"tab_id,omitempty"`
	Tab          string `json:"tab,omitempty"`
	AgentID      string `json:"agent_id,omitempty"`
	AgentNum     int    `json:"agent_num,omitempty"`
	AgentKind    string `json:"agent_kind,omitempty"`
	QuestionID   string `json:"question_id,omitempty"`
	QuestionKind string `json:"question_kind,omitempty"`
}

// ErrGone is a Sender's error for a token that no longer reaches a
// device: the app was removed, or the token replaced.
var ErrGone = errors.New("the push token is no longer valid")

// Sender sends a message to a device.
type Sender interface {
	Send(ctx context.Context, d Device, m Message) error
}

// Store keeps the devices of each connector.
type Store interface {
	// Put adds a connector's device, or replaces the one with its ID.
	Put(connector string, d Device) error
	Delete(connector, id string) error
	// Get is the connector's devices among ids, by ID.
	Get(connector string, ids []string) (map[string]Device, error)
}

// ErrFull is a Store's error when it will not hold more.
var ErrFull = errors.New("too many devices")

// The limits of a request.
const (
	maxBody    = 64 << 10
	maxDevices = 20  // of a connector, and in one notify
	maxField   = 100 // bytes of a field of a message
	maxToken   = 4096
)

// Server is the relay.
type Server struct {
	Store  Store
	Sender Sender
	// Now is the clock, time.Now if not set.
	Now func() time.Time
	// Log, if set, is told what goes wrong.
	Log func(format string, args ...any)

	mu      sync.Mutex
	buckets map[string]*bucket
	// badges is each connector's last count, by push token: one phone
	// with servers on several connectors is told the sum of them, as
	// the count it shows is the app's, not a connector's. Kept in memory:
	// after a restart a connector counts again from its next message.
	badges map[string]map[string]int
	// tokens serializes, by push token, working out a count and sending
	// it, so that a later count is never overtaken by an earlier one.
	tokens map[string]*sync.Mutex
}

// lockToken holds token's messages to its device until the unlock it
// gives.
func (s *Server) lockToken(token string) func() {
	s.mu.Lock()
	if s.tokens == nil {
		s.tokens = map[string]*sync.Mutex{}
	}
	l := s.tokens[token]
	if l == nil {
		l = &sync.Mutex{}
		s.tokens[token] = l
	}
	s.mu.Unlock()
	l.Lock()
	return l.Unlock
}

// badge records that connector counts n for the device with token, and
// is what the device should show: every connector's count together.
func (s *Server) badge(token, connector string, n int) int {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.badges == nil {
		s.badges = map[string]map[string]int{}
	}
	of := s.badges[token]
	if of == nil {
		of = map[string]int{}
		s.badges[token] = of
	}
	of[connector] = n
	sum := 0
	for _, c := range of {
		sum += c
	}
	return sum
}

// forgetBadge drops connector's count for token, as when its device is
// gone or unregistered.
func (s *Server) forgetBadge(token, connector string) {
	s.mu.Lock()
	defer s.mu.Unlock()
	delete(s.badges[token], connector)
	if len(s.badges[token]) == 0 {
		delete(s.badges, token)
	}
}

func (s *Server) now() time.Time {
	if s.Now != nil {
		return s.Now()
	}
	return time.Now()
}

func (s *Server) logf(format string, args ...any) {
	if s.Log != nil {
		s.Log(format, args...)
	}
}

// Handler is the relay's HTTP API.
func (s *Server) Handler() http.Handler {
	mux := http.NewServeMux()
	mux.HandleFunc("PUT /v1/devices/{id}", s.signed(s.putDevice))
	mux.HandleFunc("DELETE /v1/devices/{id}", s.signed(s.deleteDevice))
	mux.HandleFunc("POST /v1/notify", s.signed(s.notify))
	return mux
}

type httpError struct {
	code int
	msg  string
}

func (e *httpError) Error() string { return e.msg }

func refuse(code int, format string, args ...any) error {
	return &httpError{code, fmt.Sprintf(format, args...)}
}

// signed wraps a handler of a request a connector signed: h is given the
// connector and the body, and its result is the answer.
func (s *Server) signed(h func(r *http.Request, connector string, body []byte) (any, error)) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		var res any
		body, err := io.ReadAll(http.MaxBytesReader(w, r.Body, maxBody))
		if err != nil {
			err = refuse(http.StatusRequestEntityTooLarge, "the request is too large")
		}
		var connector string
		if err == nil {
			connector, err = verify(r.Header.Get("Authorization"), r.Method, r.URL.Path, body, s.now())
		}
		if err == nil && !s.allow(connector) {
			err = refuse(http.StatusTooManyRequests, "too many requests; wait a little")
		}
		if err == nil {
			res, err = h(r, connector, body)
		}
		w.Header().Set("Content-Type", "application/json")
		if err != nil {
			code := http.StatusInternalServerError
			var he *httpError
			if errors.As(err, &he) {
				code = he.code
			} else {
				s.logf("%s %s: %v", r.Method, r.URL.Path, err)
				err = errors.New("the relay failed")
			}
			w.WriteHeader(code)
			res = map[string]string{"error": err.Error()}
		}
		_ = json.NewEncoder(w).Encode(res)
	}
}

var (
	idRE  = regexp.MustCompile(`^[0-9a-zA-Z_-]{1,64}$`)
	keyRE = regexp.MustCompile(`^[0-9a-f]{1,32}$`)
)

func (s *Server) putDevice(r *http.Request, connector string, body []byte) (any, error) {
	d := Device{}
	if json.Unmarshal(body, &d) != nil {
		return nil, refuse(http.StatusBadRequest, "the device is not JSON")
	}
	d.ID = r.PathValue("id")
	switch {
	case !idRE.MatchString(d.ID):
		return nil, refuse(http.StatusBadRequest, "a device's ID is 1 to 64 letters, digits, - and _")
	case d.Platform != "android" && d.Platform != "ios":
		return nil, refuse(http.StatusBadRequest, "a device's platform is android or ios")
	case d.Token == "" || len(d.Token) > maxToken:
		return nil, refuse(http.StatusBadRequest, "a device has a push token")
	}
	// A new token is another device to the push service: the count kept
	// for the old one is not this connector's any more.
	if was, err := s.Store.Get(connector, []string{d.ID}); err == nil {
		if old, ok := was[d.ID]; ok && old.Token != d.Token {
			s.forgetBadge(old.Token, connector)
		}
	}
	if err := s.Store.Put(connector, d); errors.Is(err, ErrFull) {
		return nil, refuse(http.StatusForbidden, "the relay holds no more devices for this connector")
	} else if err != nil {
		return nil, err
	}
	return struct{}{}, nil
}

func (s *Server) deleteDevice(r *http.Request, connector string, _ []byte) (any, error) {
	id := r.PathValue("id")
	if ds, err := s.Store.Get(connector, []string{id}); err == nil {
		if d, ok := ds[id]; ok {
			s.forgetBadge(d.Token, connector)
		}
	}
	return struct{}{}, s.Store.Delete(connector, id)
}

// notified is the answer to a notify.
type notified struct {
	// Sent counts the devices the message was sent to.
	Sent int `json:"sent"`
	// Gone are the devices whose token is no longer valid; the relay
	// has forgotten them. Unknown are those it did not know.
	Gone    []string `json:"gone"`
	Unknown []string `json:"unknown"`
}

func (s *Server) notify(r *http.Request, connector string, body []byte) (any, error) {
	var req struct {
		Devices []string `json:"devices"`
		Message Message  `json:"message"`
	}
	if json.Unmarshal(body, &req) != nil {
		return nil, refuse(http.StatusBadRequest, "the request is not JSON")
	}
	if len(req.Devices) > maxDevices {
		return nil, refuse(http.StatusBadRequest, "at most %d devices at a time", maxDevices)
	}
	if err := req.Message.check(); err != nil {
		return nil, refuse(http.StatusBadRequest, "%v", err)
	}
	devices, err := s.Store.Get(connector, req.Devices)
	if err != nil {
		return nil, err
	}
	res := notified{Gone: []string{}, Unknown: []string{}}
	var failed error
	for _, id := range req.Devices {
		d, ok := devices[id]
		if !ok {
			res.Unknown = append(res.Unknown, id)
			continue
		}
		m := req.Message
		unlock := s.lockToken(d.Token)
		m.Badge = s.badge(d.Token, connector, m.Badge)
		err := s.Sender.Send(r.Context(), d, m)
		unlock()
		switch {
		case err == nil:
			res.Sent++
		case errors.Is(err, ErrGone):
			res.Gone = append(res.Gone, id)
			s.forgetBadge(d.Token, connector)
			if err := s.Store.Delete(connector, id); err != nil {
				return nil, err
			}
		default:
			s.logf("sending: %v", err)
			failed = err
		}
	}
	if failed != nil {
		return nil, refuse(http.StatusBadGateway, "the push service could not be reached; try again")
	}
	return res, nil
}

// check says what is wrong with a message, if anything.
func (m Message) check() error {
	switch m.Type {
	case "notify":
		if m.Kind != "asks" && m.Kind != "done" && m.Kind != "question" {
			return errors.New("a notify's kind is asks, done or question")
		}
	case "retract", "badge":
		if m.Kind != "" {
			return errors.New("only a notify has a kind")
		}
	default:
		return errors.New("a message's type is notify, retract or badge")
	}
	if m.Type != "badge" && !keyRE.MatchString(m.Key) {
		return errors.New("a message's key is 1 to 32 hex digits")
	}
	if m.Badge < 0 || m.Badge > 9999 || m.AgentNum < 0 || m.AgentNum > 9999 {
		return errors.New("a number is out of range")
	}
	for _, f := range []string{m.Folder, m.TabID, m.Tab, m.AgentID, m.AgentKind, m.QuestionID, m.QuestionKind} {
		if len(f) > maxField {
			return fmt.Errorf("a field is longer than %d bytes", maxField)
		}
	}
	return nil
}

// bucket limits how often a connector may ask: 60 requests at once, and
// one more each second.
type bucket struct {
	left float64
	at   time.Time
}

func (s *Server) allow(connector string) bool {
	s.mu.Lock()
	defer s.mu.Unlock()
	now := s.now()
	if s.buckets == nil || len(s.buckets) > 100000 {
		s.buckets = map[string]*bucket{}
	}
	b := s.buckets[connector]
	if b == nil {
		b = &bucket{left: 60, at: now}
		s.buckets[connector] = b
	}
	b.left = min(60, b.left+now.Sub(b.at).Seconds())
	b.at = now
	if b.left < 1 {
		return false
	}
	b.left--
	return true
}
