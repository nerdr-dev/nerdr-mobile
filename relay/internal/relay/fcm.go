package relay

import (
	"bytes"
	"context"
	"crypto"
	"crypto/rand"
	"crypto/rsa"
	"crypto/sha256"
	"crypto/x509"
	"encoding/base64"
	"encoding/json"
	"encoding/pem"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"os"
	"strconv"
	"strings"
	"sync"
	"time"
)

// FCM sends through Firebase Cloud Messaging's HTTP v1 API, to Android
// and, through Firebase's APNs key, to iOS.
//
// Not yet tried against Firebase itself, only against a stand-in built
// from its documentation.
type FCM struct {
	// URL is where messages are sent; for a test.
	URL string

	account serviceAccount
	key     *rsa.PrivateKey
	http    *http.Client

	mu      sync.Mutex
	token   string
	expires time.Time
}

// serviceAccount is the part of a Firebase service account's key file
// that is used.
type serviceAccount struct {
	ProjectID   string `json:"project_id"`
	ClientEmail string `json:"client_email"`
	PrivateKey  string `json:"private_key"`
	TokenURI    string `json:"token_uri"`
}

// NewFCM is a sender with the service account key file at path, as
// downloaded from the Firebase console.
func NewFCM(path string) (*FCM, error) {
	data, err := os.ReadFile(path)
	if err != nil {
		return nil, err
	}
	f := &FCM{http: &http.Client{Timeout: 20 * time.Second}}
	if err := json.Unmarshal(data, &f.account); err != nil {
		return nil, fmt.Errorf("%s: %w", path, err)
	}
	block, _ := pem.Decode([]byte(f.account.PrivateKey))
	if block == nil || f.account.ProjectID == "" || f.account.ClientEmail == "" || f.account.TokenURI == "" {
		return nil, fmt.Errorf("%s is not a service account's key file", path)
	}
	key, err := x509.ParsePKCS8PrivateKey(block.Bytes)
	if err != nil {
		return nil, fmt.Errorf("%s: %w", path, err)
	}
	var ok bool
	if f.key, ok = key.(*rsa.PrivateKey); !ok {
		return nil, fmt.Errorf("%s: the key is not an RSA key", path)
	}
	f.URL = "https://fcm.googleapis.com/v1/projects/" + url.PathEscape(f.account.ProjectID) + "/messages:send"
	return f, nil
}

const fcmScope = "https://www.googleapis.com/auth/firebase.messaging"

// access is an OAuth access token for FCM, fetched anew when the last
// is about to run out.
func (f *FCM) access(ctx context.Context) (string, error) {
	f.mu.Lock()
	defer f.mu.Unlock()
	now := time.Now()
	if f.token != "" && now.Before(f.expires) {
		return f.token, nil
	}
	enc := base64.RawURLEncoding
	claims, _ := json.Marshal(map[string]any{
		"iss": f.account.ClientEmail, "scope": fcmScope, "aud": f.account.TokenURI,
		"iat": now.Unix(), "exp": now.Add(time.Hour).Unix(),
	})
	jwt := enc.EncodeToString([]byte(`{"alg":"RS256","typ":"JWT"}`)) + "." + enc.EncodeToString(claims)
	sum := sha256.Sum256([]byte(jwt))
	sig, err := rsa.SignPKCS1v15(rand.Reader, f.key, crypto.SHA256, sum[:])
	if err != nil {
		return "", err
	}
	form := url.Values{
		"grant_type": {"urn:ietf:params:oauth:grant-type:jwt-bearer"},
		"assertion":  {jwt + "." + enc.EncodeToString(sig)},
	}
	req, err := http.NewRequestWithContext(ctx, "POST", f.account.TokenURI, strings.NewReader(form.Encode()))
	if err != nil {
		return "", err
	}
	req.Header.Set("Content-Type", "application/x-www-form-urlencoded")
	resp, err := f.http.Do(req)
	if err != nil {
		return "", err
	}
	defer resp.Body.Close()
	var res struct {
		AccessToken string `json:"access_token"`
		ExpiresIn   int    `json:"expires_in"`
	}
	body, _ := io.ReadAll(io.LimitReader(resp.Body, 64<<10))
	if resp.StatusCode != http.StatusOK || json.Unmarshal(body, &res) != nil || res.AccessToken == "" {
		return "", fmt.Errorf("no access token from %s: %s: %.200s", f.account.TokenURI, resp.Status, body)
	}
	f.token = res.AccessToken
	f.expires = now.Add(time.Duration(res.ExpiresIn)*time.Second - time.Minute)
	return f.token, nil
}

// Send sends m to the device.
func (f *FCM) Send(ctx context.Context, d Device, m Message) error {
	token, err := f.access(ctx)
	if err != nil {
		return err
	}
	body, _ := json.Marshal(map[string]any{"message": fcmMessage(d.Token, m)})
	req, err := http.NewRequestWithContext(ctx, "POST", f.URL, bytes.NewReader(body))
	if err != nil {
		return err
	}
	req.Header.Set("Authorization", "Bearer "+token)
	req.Header.Set("Content-Type", "application/json")
	resp, err := f.http.Do(req)
	if err != nil {
		return err
	}
	defer resp.Body.Close()
	if resp.StatusCode == http.StatusOK {
		return nil
	}
	if resp.StatusCode == http.StatusUnauthorized {
		f.mu.Lock()
		f.token = ""
		f.mu.Unlock()
	}
	// FCM says UNREGISTERED, with 404, of a token that is no longer any
	// device's.
	text, _ := io.ReadAll(io.LimitReader(resp.Body, 64<<10))
	var e struct {
		Error struct {
			Details []struct {
				ErrorCode string `json:"errorCode"`
			} `json:"details"`
		} `json:"error"`
	}
	_ = json.Unmarshal(text, &e)
	for _, d := range e.Error.Details {
		if d.ErrorCode == "UNREGISTERED" {
			return ErrGone
		}
	}
	if resp.StatusCode == http.StatusNotFound {
		return ErrGone
	}
	return fmt.Errorf("FCM: %s: %.300s", resp.Status, text)
}

// fcmMessage is m as FCM's message for the device with token.
//
// Every message carries its fields as data, for the app. A notify also
// carries a notification the phone shows without the app running: the
// tab's name as its title, and as its text one of the app's own strings,
// notify_asks, notify_done or notify_question, with the agent ("2:codex")
// as its argument. The relay sends no text of its own.
func fcmMessage(token string, m Message) map[string]any {
	data := map[string]string{"type": m.Type, "badge": strconv.Itoa(m.Badge)}
	for k, v := range map[string]string{
		"key": m.Key, "kind": m.Kind, "folder": m.Folder, "tab_id": m.TabID, "tab": m.Tab,
		"agent_id": m.AgentID, "agent_kind": m.AgentKind,
		"question_id": m.QuestionID, "question_kind": m.QuestionKind,
	} {
		if v != "" {
			data[k] = v
		}
	}
	if m.AgentNum != 0 {
		data["agent_num"] = strconv.Itoa(m.AgentNum)
	}
	msg := map[string]any{"token": token, "data": data}
	switch m.Type {
	case "notify":
		title, agent := m.Tab, ""
		if title == "" {
			title = "nerdr"
		}
		if m.AgentNum != 0 {
			agent = strconv.Itoa(m.AgentNum) + ":" + m.AgentKind
		}
		msg["android"] = map[string]any{
			"priority": "HIGH",
			"notification": map[string]any{
				"tag": m.Key, "title": title,
				"body_loc_key": "notify_" + m.Kind, "body_loc_args": []string{agent},
				"notification_count": m.Badge, "channel_id": "needs_you",
			},
		}
		aps := map[string]any{
			"alert": map[string]any{"title": title, "loc-key": "notify_" + m.Kind, "loc-args": []string{agent}},
			"badge": m.Badge, "sound": "default",
		}
		if m.TabID != "" {
			aps["thread-id"] = m.TabID
		}
		msg["apns"] = map[string]any{
			"headers": map[string]string{"apns-push-type": "alert", "apns-priority": "10", "apns-collapse-id": m.Key},
			"payload": map[string]any{"aps": aps},
		}
	case "retract":
		// The app is woken to take the notification away and set the
		// count; iOS does not promise that it is.
		msg["apns"] = map[string]any{
			"headers": map[string]string{"apns-push-type": "background", "apns-priority": "5"},
			"payload": map[string]any{"aps": map[string]any{"content-available": 1}},
		}
	default:
		// The count alone: iOS sets it without the app.
		msg["apns"] = map[string]any{
			"headers": map[string]string{"apns-push-type": "alert", "apns-priority": "5"},
			"payload": map[string]any{"aps": map[string]any{"badge": m.Badge}},
		}
	}
	return msg
}

// LogSender sends nothing: it says what would have been sent, to try
// the relay without a Firebase project.
type LogSender struct {
	Log func(format string, args ...any)
}

func (l LogSender) Send(_ context.Context, d Device, m Message) error {
	line, _ := json.Marshal(m)
	l.Log("would send to the %s device %s: %s", d.Platform, d.ID, line)
	return nil
}
