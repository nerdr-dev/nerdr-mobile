//go:build live

package relay

import (
	"context"
	"os"
	"testing"
)

// TestLiveFCM sends to Firebase itself, with the service account key in
// FCM_KEY and the device token in FCM_TOKEN; without a token, to a token
// that is not one, which FCM should refuse for the token alone:
//
//	FCM_KEY=~/.config/nerdr-relay/firebase-key.json go test -tags live -run Live -v ./internal/relay/
func TestLiveFCM(t *testing.T) {
	key := os.Getenv("FCM_KEY")
	if key == "" {
		t.Skip("FCM_KEY is not set")
	}
	f, err := NewFCM(key)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := f.access(context.Background()); err != nil {
		t.Fatal(err)
	}
	token := os.Getenv("FCM_TOKEN")
	if token == "" {
		token = "not-a-token"
	}
	for _, m := range []Message{
		{Type: "notify", Key: "live1", Kind: "asks", Badge: 1, Folder: "f", TabID: "t", Tab: "live test", AgentID: "a", AgentNum: 1, AgentKind: "claude"},
		{Type: "retract", Key: "live1"},
		{Type: "badge", Badge: 0},
	} {
		t.Logf("%s: %v", m.Type, f.Send(context.Background(), Device{Token: token}, m))
	}
}
