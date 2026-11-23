package push

import (
	"bytes"
	"context"
	"crypto/ed25519"
	"crypto/rand"
	"crypto/sha256"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"time"
	"unicode/utf8"

	"github.com/nerdr-dev/nerdr-mobile/connector/internal/follow"
	"github.com/nerdr-dev/nerdr-mobile/connector/internal/watch"
)

// Relay sends watch's messages to the relay, for the devices that are
// on. The relay knows the connector by its key, made the first time and
// kept in Dir, and each request is signed with it (see relay/README.md).
type Relay struct {
	// URL is the relay's address, as in "http://127.0.0.1:8787".
	URL     string
	Devices Devices
	// Wait is how long to wait before each new try of a notify that
	// failed; after the last, the message is given up.
	Wait []time.Duration
	Log  func(format string, args ...any)

	key  ed25519.PrivateKey
	http *http.Client
	// registered are the devices the relay has been given, as it was
	// given them. gone are tokens the relay said are no longer valid, by
	// device: such a device is left alone until the app registers anew.
	registered map[string]Device
	gone       map[string]string
}

// NewRelay is a Relay with the connector's key from the devices' folder,
// made now if there is none.
func NewRelay(url string, devices Devices, log func(format string, args ...any)) (*Relay, error) {
	key, err := loadKey(devices.Dir)
	if err != nil {
		return nil, err
	}
	return &Relay{
		URL: strings.TrimRight(url, "/"), Devices: devices, Log: log,
		Wait: []time.Duration{time.Second, 5 * time.Second, 30 * time.Second},
		key:  key, http: &http.Client{Timeout: 30 * time.Second},
		registered: map[string]Device{}, gone: map[string]string{},
	}, nil
}

// loadKey is the connector's key: the seed, in base64, in the file key.
func loadKey(dir string) (ed25519.PrivateKey, error) {
	path := filepath.Join(dir, "key")
	data, err := os.ReadFile(path)
	if errors.Is(err, fs.ErrNotExist) {
		data, err = makeKey(dir, path)
	}
	if err != nil {
		return nil, err
	}
	seed, err := base64.RawURLEncoding.DecodeString(strings.TrimSpace(string(data)))
	if err != nil || len(seed) != ed25519.SeedSize {
		return nil, fmt.Errorf("%s is not a connector's key", path)
	}
	return ed25519.NewKeyFromSeed(seed), nil
}

// makeKey makes the key file at path, and is what it holds. serve and
// watch can both find none at once: the key is written whole to a file
// of its own and linked into place, which fails if the other was first,
// and then the other's is the key. So both have the one key, as the
// relay and the app's folder keys need.
func makeKey(dir, path string) ([]byte, error) {
	if err := os.MkdirAll(dir, 0o700); err != nil {
		return nil, err
	}
	seed := make([]byte, ed25519.SeedSize)
	_, _ = rand.Read(seed)
	tmp, err := os.CreateTemp(dir, "key-*")
	if err != nil {
		return nil, err
	}
	defer os.Remove(tmp.Name())
	data := []byte(base64.RawURLEncoding.EncodeToString(seed) + "\n")
	_, err = tmp.Write(data)
	if err == nil {
		err = tmp.Sync()
	}
	if cerr := tmp.Close(); err == nil {
		err = cerr
	}
	if err == nil {
		err = os.Chmod(tmp.Name(), 0o600)
	}
	if err != nil {
		return nil, err
	}
	if err := os.Link(tmp.Name(), path); errors.Is(err, fs.ErrExist) {
		return os.ReadFile(path)
	} else if err != nil {
		return nil, err
	}
	return data, nil
}

// sign is the Authorization header of a request, as the relay wants it.
func sign(key ed25519.PrivateKey, method, path string, unix int64, body []byte) string {
	sum := sha256.Sum256(body)
	msg := fmt.Appendf(nil, "%s\n%s\n%d\n%s", method, path, unix, hex.EncodeToString(sum[:]))
	enc := base64.RawURLEncoding
	return fmt.Sprintf("Nerdr-Connector %s.%d.%s", enc.EncodeToString(key.Public().(ed25519.PublicKey)),
		unix, enc.EncodeToString(ed25519.Sign(key, msg)))
}

// message is a watch.Message as the relay takes it.
type message struct {
	watch.Message
	// Folder is not the path, which can hold a user's name, but
	// FolderKey of it.
	Folder     string `json:"folder,omitempty"`
	QuestionID string `json:"question_id,omitempty"`
}

// FolderKey is how a notification names a nerdr, by its place (see
// follow.Place): the first 16 hex digits of the SHA-256 of the salt, a
// zero byte and the place; with no salt, of the place alone. The
// connector says each folder's key to the app.
func FolderKey(salt, place string) string {
	if salt != "" {
		place = salt + "\x00" + place
	}
	sum := sha256.Sum256([]byte(place))
	return hex.EncodeToString(sum[:8])
}

// Salt is the connector's salt for keys, from its key in dir, made now if
// there is none: so that two connectors, each with a folder of the same
// path, name it by different keys, and their notifications do not
// replace one another on a phone that has both.
func Salt(dir string) (string, error) {
	key, err := loadKey(dir)
	if err != nil {
		return "", err
	}
	return salt(key), nil
}

func salt(key ed25519.PrivateKey) string {
	sum := sha256.Sum256(key.Public().(ed25519.PublicKey))
	return hex.EncodeToString(sum[:8])
}

// short is s cut to the 100 bytes the relay takes of a field.
func short(s string) string {
	if len(s) <= 100 {
		return s
	}
	s = s[:100]
	for !utf8.ValidString(s) {
		s = s[:len(s)-1]
	}
	return s
}

// Send sends m to every device that is on. What cannot be sent after a
// few tries is given up: a notification that comes late is of no use.
func (r *Relay) Send(ctx context.Context, m watch.Message) {
	list, err := r.Devices.List()
	if err != nil {
		r.Log("the devices: %v", err)
		return
	}
	// Tell the relay of the devices that are no longer there, or are off:
	// so it forgets this connector's count for them, which it adds to the
	// others' on the same phone. One turned on again is registered anew.
	now := map[string]bool{}
	for _, d := range list {
		now[d.ID] = d.On
	}
	for id := range r.registered {
		if !now[id] {
			if _, err := r.call(ctx, "DELETE", "/v1/devices/"+id, nil, nil); err != nil {
				r.Log("unregistering a device: %v", err)
			}
			delete(r.registered, id)
		}
	}
	var to []Device
	for _, d := range list {
		if d.On && r.gone[d.ID] != d.Token {
			to = append(to, d)
		}
	}
	if len(to) == 0 {
		return
	}
	wire := message{Message: m, QuestionID: strings.Trim(string(m.QuestionID), `"`)}
	wire.Message.Folder, wire.Message.Machine, wire.Message.QuestionID = "", "", nil
	if m.Folder != "" || m.Machine != "" {
		wire.Folder = FolderKey(salt(r.key), follow.Place(m.Machine, m.Folder))
	}
	wire.Tab, wire.AgentKind, wire.QuestionKind = short(m.Tab), short(m.AgentKind), short(m.QuestionKind)

	for try := 0; ; try++ {
		unknown, err := r.notify(ctx, to, wire)
		if err == nil && len(unknown) == 0 {
			return
		}
		if try >= len(r.Wait) || ctx.Err() != nil {
			if err == nil {
				err = errors.New("the relay does not know the devices")
			}
			r.Log("gave up a %s: %v", m.Type, err)
			return
		}
		if err != nil {
			select {
			case <-ctx.Done():
			case <-time.After(r.Wait[try]):
			}
			continue
		}
		// The relay has forgotten some: register them again, and send
		// to them only.
		to = unknown
	}
}

// notify registers the devices the relay has not been given, and sends
// them the message. It returns those the relay did not know after all.
func (r *Relay) notify(ctx context.Context, to []Device, m message) (unknown []Device, err error) {
	var ids []string
	byID := map[string]Device{}
	for _, d := range to {
		reg := Device{ID: d.ID, Platform: d.Platform, Token: d.Token}
		if r.registered[d.ID] != reg {
			body := map[string]string{"platform": d.Platform, "token": d.Token}
			if _, err := r.call(ctx, "PUT", "/v1/devices/"+d.ID, body, nil); err != nil {
				return nil, fmt.Errorf("registering a device: %w", err)
			}
			r.registered[d.ID] = reg
		}
		ids = append(ids, d.ID)
		byID[d.ID] = d
	}
	var res struct {
		Gone    []string `json:"gone"`
		Unknown []string `json:"unknown"`
	}
	if _, err := r.call(ctx, "POST", "/v1/notify", map[string]any{"devices": ids, "message": m}, &res); err != nil {
		return nil, err
	}
	for _, id := range res.Gone {
		r.Log("the push token of the device %q is no longer valid; it is notified again once its app has connected", byID[id].Name)
		r.gone[id] = byID[id].Token
		delete(r.registered, id)
	}
	for _, id := range res.Unknown {
		delete(r.registered, id)
		unknown = append(unknown, byID[id])
	}
	return unknown, nil
}

// call makes one signed request of the relay, and reads the answer into
// res if it is given.
func (r *Relay) call(ctx context.Context, method, path string, body, res any) (int, error) {
	var data []byte
	if body != nil {
		data, _ = json.Marshal(body)
	}
	req, err := http.NewRequestWithContext(ctx, method, r.URL+path, bytes.NewReader(data))
	if err != nil {
		return 0, err
	}
	req.Header.Set("Authorization", sign(r.key, method, path, time.Now().Unix(), data))
	req.Header.Set("Content-Type", "application/json")
	resp, err := r.http.Do(req)
	if err != nil {
		return 0, err
	}
	defer resp.Body.Close()
	text, _ := io.ReadAll(io.LimitReader(resp.Body, 1<<20))
	if resp.StatusCode != http.StatusOK {
		var e struct {
			Error string `json:"error"`
		}
		if json.Unmarshal(text, &e) == nil && e.Error != "" {
			return resp.StatusCode, fmt.Errorf("the relay: %s", e.Error)
		}
		return resp.StatusCode, fmt.Errorf("the relay: %s", resp.Status)
	}
	if res != nil {
		return resp.StatusCode, json.Unmarshal(text, res)
	}
	return resp.StatusCode, nil
}
