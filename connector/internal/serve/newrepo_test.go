package serve

import (
	"bufio"
	"context"
	"encoding/json"
	"io"
	"os"
	"os/exec"
	"testing"
	"time"

	"github.com/nerdr-dev/nerdr-mobile/connector/internal/follow"
	"github.com/nerdr-dev/nerdr-mobile/connector/internal/nerdrapi"
	"github.com/nerdr-dev/nerdr-mobile/connector/internal/newrepo"
)

type fakeMaker struct {
	asked     chan newrepo.Request
	published chan newrepo.Publish
}

func (f fakeMaker) Publish(_ context.Context, p newrepo.Publish) (newrepo.Published, error) {
	f.published <- p
	return newrepo.Published{Made: true, Pushed: []string{"main", p.Branch}}, nil
}

func (f fakeMaker) Where(_ context.Context, path string) (newrepo.Target, error) {
	return newrepo.Target{Repo: "you/" + path[len(path)-4:], URL: "https://github.com/you/shop"}, nil
}

func (f fakeMaker) Make(_ context.Context, r newrepo.Request) (newrepo.Made, error) {
	f.asked <- r
	return newrepo.Made{Name: r.Name, Path: r.Folder + "/" + r.Name}, nil
}

// TestNewRepo: a repository is made in a folder nerdr runs in and is
// reached, with what the app asked; not on another machine, nor in a
// folder not served.
func TestNewRepo(t *testing.T) {
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	asked := make(chan newrepo.Request, 1)
	published := make(chan newrepo.Publish, 1)
	cfg := Config{
		Version: "test",
		Repos:   fakeMaker{asked, published},
		Config: follow.Config{
			Folders: []string{"/work"},
			Retry:   50 * time.Millisecond,
			Dial: func(ctx context.Context, _ string) (*nerdrapi.Client, error) {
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

	next("/work reached", func(m map[string]any) bool {
		return m["event"] == "folder" && m["folder"] == "/work" && m["running"] == true
	})
	send(`{"id":1,"op":"new_repo","folder":"/elsewhere","name":"shop"}`)
	if a := next("new_repo elsewhere", answer(1)); a["error"] == nil {
		t.Errorf("made in a folder not served: %v", a)
	}
	send(`{"id":2,"op":"new_repo","machine":"gpu","name":"shop"}`)
	if a := next("new_repo on gpu", answer(2)); a["error"] == nil {
		t.Errorf("made on another machine: %v", a)
	}
	send(`{"id":3,"op":"new_repo","folder":"/work","name":"shop","github":"private","description":"A shop."}`)
	a := next("new_repo", answer(3))
	if res, _ := a["result"].(map[string]any); res["path"] != "/work/shop" {
		t.Errorf("new_repo = %v", a)
	}
	if r := <-asked; r != (newrepo.Request{Folder: "/work", Name: "shop", GitHub: "private", Description: "A shop."}) {
		t.Errorf("asked for %+v", r)
	}

	// Published later, found by the name nerdr knows it by.
	send(`{"id":4,"op":"publish_repo","folder":"/work","repo":"nope","github":"public"}`)
	if a := next("publish_repo nope", answer(4)); a["error"] == nil {
		t.Errorf("published a repository nerdr does not know: %v", a)
	}
	send(`{"id":5,"op":"publish_repo","folder":"/work","repo":"shop","branch":"start","github":"public","pr":true}`)
	if a := next("publish_repo", answer(5)); a["error"] != nil {
		t.Errorf("publish_repo = %v", a)
	}
	if p := <-published; p != (newrepo.Publish{Path: "/work/shop", Branch: "start", GitHub: "public", PR: true}) {
		t.Errorf("published %+v", p)
	}

	// Where it would go is said first, and sent back with the push.
	send(`{"id":6,"op":"publish_where","folder":"/work","repo":"shop"}`)
	a = next("publish_where", answer(6))
	if res, _ := a["result"].(map[string]any); res["repo"] != "you/shop" {
		t.Errorf("publish_where = %v", a)
	}
	send(`{"id":7,"op":"publish_where","machine":"gpu","repo":"shop"}`)
	if a := next("publish_where on gpu", answer(7)); a["error"] == nil {
		t.Errorf("publish_where on another machine: %v", a)
	}
	send(`{"id":8,"op":"publish_repo","folder":"/work","repo":"shop","branch":"start","to":"you/shop","base":"main"}`)
	next("publish_repo to", answer(8))
	if p := <-published; p != (newrepo.Publish{Path: "/work/shop", Branch: "start", CheckTo: true, To: "you/shop", Base: "main"}) {
		t.Errorf("published %+v", p)
	}
	send(`{"id":9,"op":"publish_repo","folder":"/work","repo":"shop","base":""}`)
	if a := next("publish_repo of no base", answer(9)); a["error"] == nil {
		t.Errorf("publish_repo of no base: %v", a)
	}
}
