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
	"github.com/nerdr-dev/nerdr-mobile/connector/internal/upload"
)

// TestMain runs the test binary as a stand-in for `nerdr api` when asked.
func TestMain(m *testing.M) {
	switch os.Getenv("FAKE_NERDR_API") {
	case "1":
		fakeNerdr()
		os.Exit(0)
	case "servers":
		fakeServers()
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
		case "repos":
			fmt.Printf(`{"id":%s,"result":[{"name":"shop","path":"/work/shop"}]}`+"\n", req.ID)
		case "quit":
			os.Exit(0) // as nerdr can: closed before the answer
		default:
			fmt.Printf(`{"id":%s,"error":"there is no op %s"}`+"\n", req.ID, req.Op)
		}
	}
}

// fakeServers is `nerdr api --servers`: this machine, gpu reached, box
// down.
func fakeServers() {
	fmt.Println(`{"api":1,"version":"v0.0.0-fake","machines":[` +
		`{"machine":"local","status":"connected","api":1,"version":"v0.0.0-fake","root":"/work"},` +
		`{"machine":"gpu","status":"connecting"},` +
		`{"machine":"box","status":"down","error":"Permission denied (publickey)."}]}`)
	sc := bufio.NewScanner(os.Stdin)
	for sc.Scan() {
		var req struct {
			ID      json.RawMessage `json:"id"`
			Op      string          `json:"op"`
			Machine string          `json:"machine"`
		}
		_ = json.Unmarshal(sc.Bytes(), &req)
		switch {
		case req.Op == "subscribe":
			fmt.Printf(`{"id":%s,"result":{}}`+"\n", req.ID)
			fmt.Println(`{"event":"machine","machine":"local","status":"connected","root":"/work","state":{}}`)
			fmt.Println(`{"event":"machine","machine":"gpu","status":"connected","api":1,"version":"v9","root":"/src","state":{"root":"/src"}}`)
			fmt.Println(`{"event":"machine","machine":"box","status":"down","error":"Permission denied (publickey)."}`)
			fmt.Println(`{"event":"notice","machine":"local","text":"local, twice"}`)
			fmt.Println(`{"event":"notice","machine":"gpu","text":"from gpu"}`)
		case req.Machine == "":
			fmt.Printf(`{"id":%s,"error":"say which machine"}`+"\n", req.ID)
		case req.Op == "state":
			fmt.Printf(`{"id":%s,"machine":%q,"result":{"root":"/src","tabs":[]}}`+"\n", req.ID, req.Machine)
		case req.Op == "quit":
			fmt.Printf(`{"id":%s,"machine":%q,"result":{}}`+"\n", req.ID, req.Machine)
			fmt.Printf(`{"event":"machine","machine":%q,"status":"down","error":"the connection was lost"}`+"\n", req.Machine)
		default:
			fmt.Printf(`{"id":%s,"machine":%q,"error":"there is no op %s"}`+"\n", req.ID, req.Machine, req.Op)
		}
	}
}

// TestServers: the machines behind nerdr api --servers are nerdrs more,
// each named by its machine, beside the folders here.
func TestServers(t *testing.T) {
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	fake := func(mode string) func(ctx context.Context) (*nerdrapi.Client, error) {
		return func(ctx context.Context) (*nerdrapi.Client, error) {
			cmd := exec.CommandContext(ctx, os.Args[0])
			cmd.Env = append(os.Environ(), "FAKE_NERDR_API="+mode)
			return nerdrapi.Start(cmd)
		}
	}
	cfg := Config{
		Version: "test",
		Salt:    "salt",
		Config: follow.Config{
			Folders: []string{"/work"},
			Retry:   time.Hour, // gpu is not reached again within the test
			Dial:    func(ctx context.Context, _ string) (*nerdrapi.Client, error) { return fake("1")(ctx) },
			Servers: fake("servers"),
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
				if m["text"] == "local, twice" {
					t.Errorf("this machine's event came through --servers too: %v", m)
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

	// /work and gpu are reached, and gpu's event comes, in any order.
	var gpu, work, ev map[string]any
	for gpu == nil || work == nil || ev == nil {
		m := next("/work and gpu reached", func(m map[string]any) bool {
			return m["event"] == "folder" && m["running"] == true ||
				m["event"] == "notice" && m["machine"] == "gpu"
		})
		switch {
		case m["event"] == "notice":
			ev = m
		case m["machine"] == "gpu":
			gpu = m
		case m["folder"] == "/work":
			work = m
		}
	}
	if gpu["folder"] != "/src" || gpu["nerdr"] != "v9" || gpu["key"] != push.FolderKey("salt", "\x00gpu") {
		t.Errorf("gpu = %v", gpu)
	}
	if ev["folder"] != "/src" || ev["text"] != "from gpu" {
		t.Errorf("gpu's event = %v", ev)
	}

	send(`{"id":1,"op":"state","machine":"gpu"}`)
	if a := next("gpu's state", answer(1)); a["result"].(map[string]any)["root"] != "/src" {
		t.Errorf("gpu's state = %v", a)
	}
	send(`{"id":2,"op":"state","machine":"box"}`)
	if a := next("box's state", answer(2)); a["error"] == nil {
		t.Errorf("box, down, was asked: %v", a)
	}
	send(`{"id":3,"op":"ports","machine":"gpu"}`)
	if a := next("gpu's ports", answer(3)); a["error"] == nil {
		t.Errorf("ports of another machine = %v", a)
	}
	send(`{"id":4,"op":"state","machine":"local","folder":"/work"}`)
	if a := next("local's state", answer(4)); a["result"].(map[string]any)["root"] != "/work" {
		t.Errorf("local's state = %v", a)
	}
	send(`{"id":5,"op":"folders"}`)
	a := next("folders", answer(5))
	l, _ := a["result"].([]any)
	got := map[string]map[string]any{}
	for _, f := range l {
		f := f.(map[string]any)
		name, _ := f["machine"].(string)
		got[name] = f
	}
	if len(l) != 3 || got[""]["folder"] != "/work" || got[""]["key"] != push.FolderKey("salt", "/work") ||
		got["gpu"]["running"] != true || got["box"]["running"] != false || got["box"]["error"] != "Permission denied (publickey)." {
		t.Errorf("folders = %v", l)
	}

	// quit, on gpu: gpu goes down; /work is left alone.
	// The answer and the event are written apart, in either order.
	send(`{"id":6,"op":"quit","machine":"gpu"}`)
	var quit, down map[string]any
	for quit == nil || down == nil {
		m := next("quit and gpu down", func(m map[string]any) bool {
			return m["id"] == float64(6) ||
				m["event"] == "folder" && m["machine"] == "gpu" && m["running"] == false
		})
		if m["id"] != nil {
			quit = m
		} else {
			down = m
		}
	}
	if quit["error"] != nil {
		t.Errorf("quit = %v", quit)
	}
	if down["folder"] != "/src" {
		t.Errorf("gpu down = %v, want where it was", down)
	}
	send(`{"id":7,"op":"state","folder":"/work"}`)
	if a := next("/work's state", answer(7)); a["error"] != nil {
		t.Errorf("/work after gpu quit = %v", a)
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

// TestUpload: a file sent in two parts is kept, and its path said; not
// on another machine, and not by a connector that takes no files.
func TestUpload(t *testing.T) {
	s := &server{cfg: Config{Uploads: &upload.Store{Dir: t.TempDir()}}}
	r := s.handle([]byte(`{"id":1,"op":"upload","name":"a.png","data":"aGVs"}`))
	first, _ := r.Result.(map[string]string)
	if r.Error != "" || first["upload"] == "" || first["path"] != "" {
		t.Fatalf("first part: %+v", r)
	}
	r = s.handle([]byte(`{"id":2,"op":"upload","upload":"` + first["upload"] + `","data":"bG8=","last":true}`))
	done, _ := r.Result.(map[string]string)
	if b, err := os.ReadFile(done["path"]); err != nil || string(b) != "hello" {
		t.Fatalf("kept %q, %v (%+v)", b, err, r)
	}
	if r := s.handle([]byte(`{"id":3,"op":"upload","machine":"gpu","data":""}`)); r.Error == "" {
		t.Error("took a file for another machine")
	}
	if r := s.handle([]byte(`{"id":4,"op":"upload","data":"%%"}`)); r.Error == "" {
		t.Error("took data not in base64")
	}
	for _, bad := range []string{
		`{"id":6,"op":"upload","name":"a","last":true}`,
		`{"id":7,"op":"upload","name":"a","data":null,"last":true}`,
		`{"id":8,"op":"upload","name":"a","data":5,"last":true}`,
		`{"id":9,"op":"upload","name":"a","data":"","last":"yes"}`,
	} {
		if r := s.handle([]byte(bad)); r.Error == "" {
			t.Errorf("took %s", bad)
		}
	}
	// A bad part ends the file it was of.
	r = s.handle([]byte(`{"id":10,"op":"upload","name":"b","data":""}`))
	id := r.Result.(map[string]string)["upload"]
	s.handle([]byte(`{"id":11,"op":"upload","upload":"` + id + `","data":"%%"}`))
	if r := s.handle([]byte(`{"id":12,"op":"upload","upload":"` + id + `","data":"","last":true}`)); r.Error == "" {
		t.Error("a file was kept after a bad part")
	}
	s.cfg.Uploads = nil
	if r := s.handle([]byte(`{"id":5,"op":"upload","data":""}`)); r.Error == "" {
		t.Error("a connector with no store took a file")
	}
}
