package starter

import (
	"context"
	"os"
	"strings"
	"testing"
)

// TestMain runs the test binary as a stand-in for nerdr when asked.
func TestMain(m *testing.M) {
	switch os.Getenv("FAKE_NERDR") {
	case "list":
		os.Stdout.WriteString(`[
  {"root":"/running","running":true,"version":"v0.6.0","tabs":2},
  {"root":"/stopped","running":false,"tabs":3,"saved":"2026-11-22T22:52:11+01:00"}
]`)
		os.Exit(0)
	case "started":
		// The preamble, and nothing more: the core runs.
		os.Stdout.WriteString("\x00nerdr-bridge 2 v0.6.0\n")
		os.Exit(0)
	case "refused":
		os.Stdout.WriteString("\x00nerdr-bridge 2 v0.6.0\n\x02\x00\x00\x00\x30" +
			`{"reason":"on box: no folder /nope","gen":2}`)
		os.Exit(1)
	case "broken":
		os.Stderr.WriteString("nerdr: something broke\nmore\n")
		os.Exit(1)
	}
	os.Exit(m.Run())
}

// fake is a Nerdr that is the test binary, playing nerdr as how says.
func fake(t *testing.T, how string) Nerdr {
	t.Setenv("FAKE_NERDR", how)
	return Nerdr{Program: os.Args[0]}
}

func TestStoppedAreTheFoldersNotRunning(t *testing.T) {
	got, err := fake(t, "list").Stopped(context.Background())
	if err != nil {
		t.Fatal(err)
	}
	if len(got) != 1 || got[0].Folder != "/stopped" || got[0].Tabs != 3 || got[0].Saved == nil {
		t.Errorf("Stopped = %+v, want /stopped with its 3 tabs", got)
	}
}

func TestStart(t *testing.T) {
	ctx := context.Background()
	if err := fake(t, "started").Start(ctx, "/stopped"); err != nil {
		t.Errorf("a core started: %v", err)
	}
	if err := fake(t, "refused").Start(ctx, "/nope"); err == nil || err.Error() != "on box: no folder /nope" {
		t.Errorf("a refusal = %v, want the bridge's reason", err)
	}
	if err := fake(t, "broken").Start(ctx, "/x"); err == nil || !strings.Contains(err.Error(), "something broke") ||
		strings.Contains(err.Error(), "more") {
		t.Errorf("a failure = %v, want the first line of stderr", err)
	}
}
