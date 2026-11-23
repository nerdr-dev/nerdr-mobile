package serve

import (
	"bufio"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"os/exec"
	"sync/atomic"
	"testing"
	"time"

	"github.com/nerdr-dev/nerdr-mobile/connector/internal/follow"
	"github.com/nerdr-dev/nerdr-mobile/connector/internal/nerdrapi"
	"github.com/nerdr-dev/nerdr-mobile/connector/internal/push"
	"github.com/nerdr-dev/nerdr-mobile/connector/internal/starter"
)

// TestMain runs the test binary as a stand-in for `nerdr api` when asked.
func TestMain(m *testing.M) {
	if os.Getenv("FAKE_NERDR_API") == "1" {
		fakeNerdr()
		os.Exit(0)
	}
	os.Exit(m.Run())
}

func fakeNerdr() {
	fmt.Println(`{"api":1,"version":"v0.0.0-fake","root":"/work"}`)
	sc := bufio.NewScanner(os.Stdin)
	for sc.Scan() {
		var req struct {
			ID json.RawMessage `json:"id"`
			Op string          `json:"op"`
		}
		_ = json.Unmarshal(sc.Bytes(), &req)
		switch req.Op {
		case "subscribe":
			fmt.Printf(`{"id":%s,"result":{}}`+"\n", req.ID)
			fmt.Println(`{"event":"notice","text":"hello"}`)
		case "state":
			fmt.Printf(`{"id":%s,"result":{"root":"/work","tabs":[]}}`+"\n", req.ID)
		case "quit":
			os.Exit(0) // as nerdr can: closed before the answer
		default:
			fmt.Printf(`{"id":%s,"error":"there is no op %s"}`+"\n", req.ID, req.Op)
		}
	}
}

func TestServe(t *testing.T) {
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	cfg := Config{
		Version: "test",
		Push:    &push.Devices{Dir: t.TempDir()},
		Config: follow.Config{
			// The folder is not named: it is found.
			Discover: func(context.Context) ([]string, error) { return []string{"/work"}, nil },
			Retry:    50 * time.Millisecond,
			Dial: func(ctx context.Context, folder string) (*nerdrapi.Client, error) {
				cmd := exec.CommandContext(ctx, os.Args[0])
				cmd.Env = append(os.Environ(), "FAKE_NERDR_API=1")
				return nerdrapi.Start(cmd)
			},
		},
	}
	inR, inW := io.Pipe()
	outR, outW := io.Pipe()
	go func() { _ = Run(ctx, cfg, inR, outW); outW.Close() }()

	lines := make(chan map[string]any, 64)
	go func() {
		sc := bufio.NewScanner(outR)
		for sc.Scan() {
			var m map[string]any
			if json.Unmarshal(sc.Bytes(), &m) == nil {
				lines <- m
			}
		}
		close(lines)
	}()
	// next is the next line for which want holds.
	next := func(what string, want func(m map[string]any) bool) map[string]any {
		t.Helper()
		for {
			select {
			case m, ok := <-lines:
				if !ok {
					t.Fatalf("the connector ended before %s", what)
				}
				if want(m) {
					return m
				}
			case <-ctx.Done():
				t.Fatalf("no %s", what)
			}
		}
	}
	send := func(s string) {
		t.Helper()
		if _, err := io.WriteString(inW, s+"\n"); err != nil {
			t.Fatal(err)
		}
	}

	w := next("welcome", func(m map[string]any) bool { return m["protocol"] == float64(Protocol) })
	if l, _ := w["folders"].([]any); len(l) != 1 || l[0] != "/work" {
		t.Errorf("the welcome's folders = %v, want the one found", w["folders"])
	}
	f := next("folder event", func(m map[string]any) bool { return m["event"] == "folder" && m["running"] == true })
	if f["folder"] != "/work" || f["nerdr"] != "v0.0.0-fake" {
		t.Errorf("folder event = %v", f)
	}
	ev := next("nerdr's event", func(m map[string]any) bool { return m["event"] == "notice" })
	if ev["folder"] != "/work" || ev["text"] != "hello" {
		t.Errorf("event = %v", ev)
	}

	send(`{"id":"a","op":"state"}`)
	a := next("answer to state", func(m map[string]any) bool { return m["id"] == "a" })
	if res, _ := a["result"].(map[string]any); res["root"] != "/work" {
		t.Errorf("state = %v", a)
	}
	send(`{"id":2,"op":"nope","folder":"/work"}`)
	if a := next("nerdr's error", func(m map[string]any) bool { return m["id"] == float64(2) }); a["error"] != "there is no op nope" {
		t.Errorf("error = %v", a)
	}
	send(`{"id":3,"op":"state","folder":"/other"}`)
	if a := next("unknown folder", func(m map[string]any) bool { return m["id"] == float64(3) }); a["error"] == nil {
		t.Errorf("a folder not served was answered: %v", a)
	}
	send(`{"id":4,"op":"folders"}`)
	a = next("folders", func(m map[string]any) bool { return m["id"] == float64(4) })
	if l, _ := a["result"].([]any); len(l) != 1 || l[0].(map[string]any)["running"] != true {
		t.Errorf("folders = %v", a)
	}

	// The devices that are notified.
	send(`{"id":5,"op":"push_register","platform":"ios","token":"tok-1","name":"phone"}`)
	a = next("push_register", func(m map[string]any) bool { return m["id"] == float64(5) })
	device, _ := a["result"].(map[string]any)["device"].(string)
	if device == "" {
		t.Fatalf("push_register = %v", a)
	}
	send(fmt.Sprintf(`{"id":6,"op":"push_register","device":%q,"platform":"ios","token":"tok-2"}`, device))
	send(fmt.Sprintf(`{"id":7,"op":"push_set","device":%q,"on":false}`, device))
	send(`{"id":8,"op":"push_devices"}`)
	a = next("push_devices", func(m map[string]any) bool { return m["id"] == float64(8) })
	l, _ := a["result"].([]any)
	if len(l) != 1 {
		t.Fatalf("push_devices = %v", a)
	}
	if d := l[0].(map[string]any); d["device"] != device || d["on"] != false || d["platform"] != "ios" || d["token"] != nil {
		t.Errorf("the device = %v", d)
	}
	if list, _ := cfg.Push.List(); len(list) != 1 || list[0].Token != "tok-2" {
		t.Errorf("the devices kept = %v", list)
	}
	send(`{"id":9,"op":"push_register","platform":"windows","token":"tok"}`)
	if a := next("a bad platform", func(m map[string]any) bool { return m["id"] == float64(9) }); a["error"] == nil {
		t.Errorf("a windows phone was registered: %v", a)
	}
	send(fmt.Sprintf(`{"id":10,"op":"push_unregister","device":%q}`, device))
	send(`{"id":11,"op":"push_devices"}`)
	a = next("push_devices", func(m map[string]any) bool { return m["id"] == float64(11) })
	if l, ok := a["result"].([]any); !ok || len(l) != 0 {
		t.Errorf("push_devices after unregister = %v", a)
	}

	// nerdr is quit: it closes without an answer, which is the answer.
	// The folder is then gone, and comes back when nerdr is started.
	send(`{"id":12,"op":"quit"}`)
	answered, gone := false, false
	for !answered || !gone {
		m := next("quit and the folder gone", func(m map[string]any) bool {
			return m["id"] == float64(12) || m["event"] == "folder" && m["running"] == false
		})
		if m["event"] == nil {
			answered = true
			if m["error"] != nil {
				t.Errorf("quit = %v", m)
			}
		} else {
			gone = true
		}
	}
	next("the folder back", func(m map[string]any) bool { return m["event"] == "folder" && m["running"] == true })
	inW.Close()
}

// fakeStarter starts nerdr in a folder by letting dial reach it.
type fakeStarter struct {
	started chan string
}

func (f fakeStarter) Stopped(context.Context) ([]starter.Stopped, error) {
	return []starter.Stopped{{Folder: "/work", Tabs: 2}, {Folder: "/elsewhere", Tabs: 1}}, nil
}

func (f fakeStarter) Start(_ context.Context, folder string) error {
	if folder == "/broken" {
		return errors.New("no folder /broken")
	}
	f.started <- folder
	return nil
}

// TestStart: nerdr is started in a folder the connector serves, and the
// folder is reached once it runs; with folders named, no other.
func TestStart(t *testing.T) {
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	started := make(chan string, 1)
	var running atomic.Bool
	cfg := Config{
		Version: "test",
		Starter: fakeStarter{started},
		Config: follow.Config{
			Folders: []string{"/work"},
			Retry:   50 * time.Millisecond,
			Dial: func(ctx context.Context, folder string) (*nerdrapi.Client, error) {
				if !running.Load() {
					return nil, errors.New("nerdr does not run")
				}
				cmd := exec.CommandContext(ctx, os.Args[0])
				cmd.Env = append(os.Environ(), "FAKE_NERDR_API=1")
				return nerdrapi.Start(cmd)
			},
		},
	}
	inR, inW := io.Pipe()
	defer inW.Close()
	outR, outW := io.Pipe()
	go func() { _ = Run(ctx, cfg, inR, outW); outW.Close() }()
	lines := make(chan map[string]any, 64)
	go func() {
		sc := bufio.NewScanner(outR)
		for sc.Scan() {
			var m map[string]any
			if json.Unmarshal(sc.Bytes(), &m) == nil {
				lines <- m
			}
		}
		close(lines)
	}()
	next := func(what string, want func(m map[string]any) bool) map[string]any {
		t.Helper()
		for {
			select {
			case m, ok := <-lines:
				if !ok {
					t.Fatalf("the connector ended before %s", what)
				}
				if want(m) {
					return m
				}
			case <-ctx.Done():
				t.Fatalf("no %s", what)
			}
		}
	}
	answer := func(id float64) func(m map[string]any) bool {
		return func(m map[string]any) bool { return m["id"] == id }
	}
	send := func(s string) {
		t.Helper()
		if _, err := io.WriteString(inW, s+"\n"); err != nil {
			t.Fatal(err)
		}
	}

	send(`{"id":1,"op":"stopped"}`)
	a := next("stopped", answer(1))
	if l, _ := a["result"].([]any); len(l) != 1 || l[0].(map[string]any)["folder"] != "/work" {
		t.Errorf("stopped = %v, want only the folder served", a)
	}
	send(`{"id":2,"op":"start","folder":"/elsewhere"}`)
	if a := next("start elsewhere", answer(2)); a["error"] == nil {
		t.Errorf("nerdr was started in a folder not served: %v", a)
	}
	send(`{"id":3,"op":"start","folder":"/work"}`)
	if got := <-started; got != "/work" {
		t.Errorf("started in %q", got)
	}
	running.Store(true)
	if a := next("start", answer(3)); a["error"] != nil {
		t.Errorf("start = %v", a)
	}
	next("the folder reached", func(m map[string]any) bool {
		return m["event"] == "folder" && m["folder"] == "/work" && m["running"] == true
	})
}
