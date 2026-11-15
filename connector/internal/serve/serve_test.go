package serve

import (
	"bufio"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"os"
	"os/exec"
	"testing"
	"time"

	"github.com/nerdr-dev/nerdr-mobile/connector/internal/follow"
	"github.com/nerdr-dev/nerdr-mobile/connector/internal/nerdrapi"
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
		Config: follow.Config{
			Folders: []string{"/work"},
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

	lines := make(chan map[string]any)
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

	next("welcome", func(m map[string]any) bool { return m["protocol"] == float64(Protocol) })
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
	inW.Close()
}
