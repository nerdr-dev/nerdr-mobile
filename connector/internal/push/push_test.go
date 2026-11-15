package push

import (
	"bytes"
	"context"
	"crypto/ed25519"
	"encoding/json"
	"io"
	"net/http"
	"net/http/httptest"
	"reflect"
	"strings"
	"testing"
	"time"

	"github.com/nerdr-dev/nerdr-mobile/connector/internal/watch"
)

// TestSign holds the signature to the one the relay's own test expects
// of the same request, so the two cannot drift apart unnoticed.
func TestSign(t *testing.T) {
	key := ed25519.NewKeyFromSeed(bytes.Repeat([]byte{1}, ed25519.SeedSize))
	got := sign(key, "POST", "/v1/notify", 1700000000, []byte(`{}`))
	const want = "Nerdr-Connector iojj3XQJ8ZX9UtstPLpdcspnCb8dlBIb83SIAbQPb1w.1700000000.7upvkGj_ShKoAaWRXUezPDSL8QsPLJ_D3Ti6psP5P4GroMp9GBpWpjR_FX0GP1XJ_qUt86xDkgN1bb165vrxAw"
	if got != want {
		t.Errorf("sign = %s", got)
	}
}

// fakeRelay stands in for the relay: it notes what it is asked, and
// answers a notify with what the test has laid out.
type fakeRelay struct {
	t       *testing.T
	asked   []string // "METHOD path body"
	answers []string // of the notifies to come: a status, or the body
}

func (f *fakeRelay) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	body, _ := io.ReadAll(r.Body)
	if !strings.HasPrefix(r.Header.Get("Authorization"), "Nerdr-Connector ") {
		f.t.Errorf("%s %s is not signed", r.Method, r.URL.Path)
	}
	f.asked = append(f.asked, strings.TrimSpace(r.Method+" "+r.URL.Path+" "+string(body)))
	answer := `{}`
	if r.URL.Path == "/v1/notify" {
		answer = `{"sent":1,"gone":[],"unknown":[]}`
		if len(f.answers) > 0 {
			answer, f.answers = f.answers[0], f.answers[1:]
		}
	}
	if answer == "502" {
		w.WriteHeader(502)
		answer = `{"error":"the push service could not be reached; try again"}`
	}
	_, _ = io.WriteString(w, answer)
}

func (f *fakeRelay) take() []string {
	asked := f.asked
	f.asked = nil
	return asked
}

func TestRelay(t *testing.T) {
	fake := &fakeRelay{t: t}
	srv := httptest.NewServer(fake)
	defer srv.Close()
	devices := Devices{Dir: t.TempDir()}
	r, err := NewRelay(srv.URL+"/", devices, t.Logf)
	if err != nil {
		t.Fatal(err)
	}
	r.Wait = []time.Duration{time.Millisecond, time.Millisecond}
	if again, err := NewRelay(srv.URL, devices, t.Logf); err != nil || !again.key.Equal(r.key) {
		t.Errorf("the key was not kept: %v", err)
	}
	ctx := context.Background()
	check := func(what string, want ...string) {
		t.Helper()
		if got := fake.take(); !reflect.DeepEqual(got, want) {
			t.Errorf("%s: the relay was asked\n%s\nwant\n%s", what, strings.Join(got, "\n"), strings.Join(want, "\n"))
		}
	}
	m := watch.Message{Type: watch.Notify, Key: "ab12", Kind: watch.Question, Badge: 1, Folder: "/home/someone/develop",
		Tab: "fix-login", QuestionID: json.RawMessage(`4`), QuestionKind: "plugin_run"}
	const wire = `"message":{"type":"notify","key":"ab12","kind":"question","badge":1,"tab":"fix-login","question_kind":"plugin_run","folder":"` +
		"45df91662c71c6aa" + `","question_id":"4"}}`
	if FolderKey(m.Folder) != "45df91662c71c6aa" {
		t.Errorf("FolderKey = %s", FolderKey(m.Folder))
	}

	// With no device, the relay is left alone.
	r.Send(ctx, m)
	check("no devices")

	// A device is registered with the relay before its first message,
	// once; one that is off is not. The folder goes as its key.
	phone, _ := devices.Register(Device{ID: "phone", Platform: "android", Token: "tok-a", Name: "phone"})
	_, _ = devices.Register(Device{ID: "pad", Platform: "ios", Token: "tok-i"})
	_ = devices.Set("pad", false)
	r.Send(ctx, m)
	check("the first message",
		`PUT /v1/devices/phone {"platform":"android","token":"tok-a"}`,
		`POST /v1/notify {"devices":["phone"],`+wire)
	r.Send(ctx, m)
	check("the second message", `POST /v1/notify {"devices":["phone"],`+wire)

	// The relay failing is tried again; having forgotten the device, it
	// is given it again.
	fake.answers = []string{"502", `{"sent":0,"gone":[],"unknown":["phone"]}`}
	r.Send(ctx, m)
	check("a failure, then a relay that forgot",
		`POST /v1/notify {"devices":["phone"],`+wire,
		`POST /v1/notify {"devices":["phone"],`+wire,
		`PUT /v1/devices/phone {"platform":"android","token":"tok-a"}`,
		`POST /v1/notify {"devices":["phone"],`+wire)

	// A token that is no longer valid is left alone, until the app
	// registers a new one.
	fake.answers = []string{`{"sent":0,"gone":["phone"],"unknown":[]}`}
	r.Send(ctx, m)
	fake.take()
	r.Send(ctx, m)
	check("a dead token")
	phone.Token = "tok-b"
	_, _ = devices.Register(phone)
	r.Send(ctx, m)
	check("a new token",
		`PUT /v1/devices/phone {"platform":"android","token":"tok-b"}`,
		`POST /v1/notify {"devices":["phone"],`+wire)

	// A device unregistered is taken from the relay.
	_ = devices.Unregister("phone")
	r.Send(ctx, m)
	check("unregistered", `DELETE /v1/devices/phone`)
}
