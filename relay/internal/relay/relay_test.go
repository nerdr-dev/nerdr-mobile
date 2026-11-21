package relay

import (
	"bytes"
	"crypto"
	"crypto/ed25519"
	"crypto/rand"
	"crypto/rsa"
	"crypto/sha256"
	"crypto/x509"
	"encoding/base64"
	"encoding/json"
	"encoding/pem"
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"testing"
	"time"
)

// TestSign holds the signature to one that the connector's own test also
// expects, so the two cannot drift apart unnoticed.
func TestSign(t *testing.T) {
	key := ed25519.NewKeyFromSeed(bytes.Repeat([]byte{1}, ed25519.SeedSize))
	got := Sign(key, "POST", "/v1/notify", 1700000000, []byte(`{}`))
	const want = "Nerdr-Connector iojj3XQJ8ZX9UtstPLpdcspnCb8dlBIb83SIAbQPb1w.1700000000.7upvkGj_ShKoAaWRXUezPDSL8QsPLJ_D3Ti6psP5P4GroMp9GBpWpjR_FX0GP1XJ_qUt86xDkgN1bb165vrxAw"
	if got != want {
		t.Errorf("Sign = %s", got)
	}
}

// fakeFirebase stands in for Google's token endpoint and for FCM.
type fakeFirebase struct {
	t   *testing.T
	pub *rsa.PublicKey

	mu     sync.Mutex
	tokens int              // access tokens handed out
	sent   []map[string]any // the messages FCM was given
}

func (f *fakeFirebase) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	f.mu.Lock()
	defer f.mu.Unlock()
	switch r.URL.Path {
	case "/token":
		// The assertion is a JWT signed by the service account.
		parts := strings.Split(r.FormValue("assertion"), ".")
		if r.FormValue("grant_type") != "urn:ietf:params:oauth:grant-type:jwt-bearer" || len(parts) != 3 {
			f.t.Errorf("token request = %v", r.Form)
			http.Error(w, "bad", 400)
			return
		}
		sum := sha256.Sum256([]byte(parts[0] + "." + parts[1]))
		sig, _ := base64.RawURLEncoding.DecodeString(parts[2])
		if err := rsa.VerifyPKCS1v15(f.pub, crypto.SHA256, sum[:], sig); err != nil {
			f.t.Errorf("the JWT's signature: %v", err)
		}
		var claims map[string]any
		raw, _ := base64.RawURLEncoding.DecodeString(parts[1])
		_ = json.Unmarshal(raw, &claims)
		if claims["iss"] != "relay@example.iam.gserviceaccount.com" || claims["scope"] != fcmScope {
			f.t.Errorf("the JWT's claims = %v", claims)
		}
		f.tokens++
		_, _ = io.WriteString(w, `{"access_token":"access-1","expires_in":3600,"token_type":"Bearer"}`)
	case "/v1/projects/example/messages:send":
		if r.Header.Get("Authorization") != "Bearer access-1" {
			http.Error(w, `{"error":{"code":401,"status":"UNAUTHENTICATED"}}`, 401)
			return
		}
		var req struct {
			Message map[string]any `json:"message"`
		}
		_ = json.NewDecoder(r.Body).Decode(&req)
		if req.Message["token"] == "dead-token" {
			w.WriteHeader(404)
			_, _ = io.WriteString(w, `{"error":{"code":404,"message":"Requested entity was not found.","status":"NOT_FOUND","details":[{"@type":"type.googleapis.com/google.firebase.fcm.v1.FcmError","errorCode":"UNREGISTERED"}]}}`)
			return
		}
		if req.Message["token"] == "broken-token" {
			http.Error(w, `{"error":{"code":503,"status":"UNAVAILABLE"}}`, 503)
			return
		}
		f.sent = append(f.sent, req.Message)
		_, _ = io.WriteString(w, `{"name":"projects/example/messages/1"}`)
	default:
		http.NotFound(w, r)
	}
}

func (f *fakeFirebase) take() []map[string]any {
	f.mu.Lock()
	defer f.mu.Unlock()
	sent := f.sent
	f.sent = nil
	return sent
}

// dig is the value at the path of keys in m.
func dig(m any, keys ...string) any {
	for _, k := range keys {
		mm, _ := m.(map[string]any)
		m = mm[k]
	}
	return m
}

func TestRelay(t *testing.T) {
	dir := t.TempDir()
	rsaKey, err := rsa.GenerateKey(rand.Reader, 2048)
	if err != nil {
		t.Fatal(err)
	}
	firebase := &fakeFirebase{t: t, pub: &rsaKey.PublicKey}
	fb := httptest.NewServer(firebase)
	defer fb.Close()
	der, _ := x509.MarshalPKCS8PrivateKey(rsaKey)
	account, _ := json.Marshal(map[string]string{
		"project_id": "example", "client_email": "relay@example.iam.gserviceaccount.com",
		"private_key": string(pem.EncodeToMemory(&pem.Block{Type: "PRIVATE KEY", Bytes: der})),
		"token_uri":   fb.URL + "/token",
	})
	keyFile := filepath.Join(dir, "account.json")
	if err := os.WriteFile(keyFile, account, 0o600); err != nil {
		t.Fatal(err)
	}
	fcm, err := NewFCM(keyFile)
	if err != nil {
		t.Fatal(err)
	}
	fcm.URL = fb.URL + "/v1/projects/example/messages:send"

	storePath := filepath.Join(dir, "devices.json")
	store, err := OpenFileStore(storePath)
	if err != nil {
		t.Fatal(err)
	}
	srv := httptest.NewServer((&Server{Store: store, Sender: fcm}).Handler())
	defer srv.Close()

	_, key, _ := ed25519.GenerateKey(rand.Reader)
	_, other, _ := ed25519.GenerateKey(rand.Reader)
	// call sends a request signed with k at time at, and gives the status
	// and the answer.
	call := func(k ed25519.PrivateKey, at time.Time, method, path, body string) (int, map[string]any) {
		t.Helper()
		req, _ := http.NewRequest(method, srv.URL+path, strings.NewReader(body))
		if k != nil {
			req.Header.Set("Authorization", Sign(k, method, path, at.Unix(), []byte(body)))
		}
		resp, err := http.DefaultClient.Do(req)
		if err != nil {
			t.Fatal(err)
		}
		defer resp.Body.Close()
		var res map[string]any
		_ = json.NewDecoder(resp.Body).Decode(&res)
		return resp.StatusCode, res
	}
	now := time.Now()
	ok := func(code int, res map[string]any) map[string]any {
		t.Helper()
		if code != 200 {
			t.Fatalf("refused: %d %v", code, res)
		}
		return res
	}

	// Only a signed request, signed now, gets in.
	if code, _ := call(nil, now, "PUT", "/v1/devices/phone", `{"platform":"android","token":"tok-a"}`); code != 401 {
		t.Errorf("an unsigned request: %d", code)
	}
	if code, _ := call(key, now.Add(-time.Hour), "PUT", "/v1/devices/phone", `{"platform":"android","token":"tok-a"}`); code != 401 {
		t.Errorf("an old request: %d", code)
	}
	if code, _ := call(key, now, "PUT", "/v1/devices/phone", `{"platform":"windows","token":"tok-a"}`); code != 400 {
		t.Errorf("an unknown platform: %d", code)
	}
	ok(call(key, now, "PUT", "/v1/devices/phone", `{"platform":"android","token":"tok-a"}`))
	ok(call(key, now, "PUT", "/v1/devices/pad", `{"platform":"ios","token":"tok-i"}`))
	ok(call(key, now, "PUT", "/v1/devices/dead", `{"platform":"ios","token":"dead-token"}`))

	// A notify reaches the devices named, and says which are gone or
	// not known.
	notify := `{"devices":["phone","pad","dead","nope"],"message":{"type":"notify","key":"ab12","kind":"asks","badge":2,
		"folder":"0011","tab_id":"t1","tab":"fix-login","agent_id":"a1","agent_num":2,"agent_kind":"codex","screen":"SECRET","text":"SECRET"}}`
	res := ok(call(key, now, "POST", "/v1/notify", notify))
	if res["sent"] != float64(2) || len(res["gone"].([]any)) != 1 || res["gone"].([]any)[0] != "dead" || res["unknown"].([]any)[0] != "nope" {
		t.Errorf("notify = %v", res)
	}
	sent := firebase.take()
	if len(sent) != 2 || sent[0]["token"] != "tok-a" || sent[1]["token"] != "tok-i" {
		t.Fatalf("FCM was sent %v", sent)
	}
	m := sent[0]
	if dig(m, "data", "tab") != "fix-login" || dig(m, "data", "agent_num") != "2" || dig(m, "data", "badge") != "2" ||
		dig(m, "android", "notification", "tag") != "ab12" || dig(m, "android", "notification", "title") != "fix-login" ||
		dig(m, "android", "notification", "body_loc_key") != "notify_asks" ||
		dig(m, "apns", "payload", "aps", "alert", "loc-key") != "notify_asks" ||
		dig(m, "apns", "payload", "aps", "alert", "loc-args").([]any)[0] != "2:codex" ||
		dig(m, "apns", "payload", "aps", "badge") != float64(2) || dig(m, "apns", "headers", "apns-collapse-id") != "ab12" {
		t.Errorf("the FCM message = %v", m)
	}
	if line, _ := json.Marshal(sent); strings.Contains(string(line), "SECRET") {
		t.Errorf("FCM was sent more than it should be: %s", line)
	}
	if firebase.tokens != 1 {
		t.Errorf("%d access tokens were fetched for one notify", firebase.tokens)
	}

	// A retract shows nothing, and the dead device is forgotten.
	res = ok(call(key, now, "POST", "/v1/notify", `{"devices":["phone","dead"],"message":{"type":"retract","key":"ab12","badge":1}}`))
	if res["sent"] != float64(1) || res["unknown"].([]any)[0] != "dead" {
		t.Errorf("retract = %v", res)
	}
	m = firebase.take()[0]
	if m["android"] != nil || dig(m, "apns", "payload", "aps", "alert") != nil || dig(m, "data", "type") != "retract" {
		t.Errorf("the retract = %v", m)
	}

	// What is not a message is refused, and so is free text.
	for _, bad := range []string{
		`{"type":"notify","key":"ab12","kind":"shout"}`,
		`{"type":"hello","key":"ab12"}`,
		`{"type":"notify","key":"not hex","kind":"asks"}`,
		`{"type":"notify","key":"ab12","kind":"asks","tab":"` + strings.Repeat("x", 101) + `"}`,
	} {
		if code, _ := call(key, now, "POST", "/v1/notify", `{"devices":["phone"],"message":`+bad+`}`); code != 400 {
			t.Errorf("%s: %d", bad, code)
		}
	}
	// FCM failing is the relay's 502, so the connector tries again.
	ok(call(key, now, "PUT", "/v1/devices/broken", `{"platform":"android","token":"broken-token"}`))
	if code, _ := call(key, now, "POST", "/v1/notify", `{"devices":["broken"],"message":{"type":"badge","badge":1}}`); code != 502 {
		t.Errorf("FCM failing: %d", code)
	}

	// Another connector does not reach these devices.
	res = ok(call(other, now, "POST", "/v1/notify", `{"devices":["phone"],"message":{"type":"badge","badge":1}}`))
	if res["sent"] != float64(0) || len(firebase.take()) != 0 {
		t.Errorf("another connector's notify = %v", res)
	}

	// The devices outlast the relay, and a deleted one is gone.
	ok(call(key, now, "DELETE", "/v1/devices/pad", ``))
	again, err := OpenFileStore(storePath)
	if err != nil {
		t.Fatal(err)
	}
	connector := base64.RawURLEncoding.EncodeToString(key.Public().(ed25519.PublicKey))
	if got, _ := again.Get(connector, []string{"phone", "pad", "dead"}); len(got) != 1 || got["phone"].Token != "tok-a" {
		t.Errorf("the store read again = %v", got)
	}

	// A connector has its limits: of devices, and of requests.
	for i := range maxDevices + 1 {
		code, _ := call(other, now, "PUT", "/v1/devices/d"+string(rune('a'+i)), `{"platform":"android","token":"t"}`)
		if want := map[bool]int{true: 200, false: 403}[i < maxDevices]; code != want {
			t.Errorf("device %d: %d, want %d", i, code, want)
		}
	}
	limited := false
	for range 80 {
		if code, _ := call(other, now, "DELETE", "/v1/devices/none", ``); code == 429 {
			limited = true
			break
		}
	}
	if !limited {
		t.Error("80 requests at once were all let through")
	}
}
