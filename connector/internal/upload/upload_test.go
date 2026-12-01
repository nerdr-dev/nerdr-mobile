package upload

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

func TestParts(t *testing.T) {
	s := &Store{Dir: filepath.Join(t.TempDir(), "up")}
	id, path, err := s.Part("", "skjerm bilete.png", []byte("ab"), false)
	if err != nil || id == "" || path != "" {
		t.Fatalf("first part: %q %q %v", id, path, err)
	}
	if _, path, err = s.Part(id, "", []byte("cd"), true); err != nil {
		t.Fatal(err)
	}
	if filepath.Base(path) != "skjerm_bilete.png" || filepath.Dir(filepath.Dir(path)) != s.Dir {
		t.Fatalf("kept at %s", path)
	}
	if b, _ := os.ReadFile(path); string(b) != "abcd" {
		t.Fatalf("holds %q", b)
	}
	if fi, _ := os.Stat(s.Dir); fi.Mode().Perm() != 0o700 {
		t.Fatalf("dir mode %v", fi.Mode())
	}
	if _, _, err := s.Part(id, "", []byte("e"), true); err == nil {
		t.Fatal("a whole file took another part")
	}
}

func TestOneShotAndAbort(t *testing.T) {
	s := &Store{Dir: t.TempDir()}
	if _, path, err := s.Part("", "a.txt", []byte("x"), true); err != nil || path == "" {
		t.Fatalf("%q %v", path, err)
	}
	id, _, _ := s.Part("", "b.txt", []byte("x"), false)
	s.Abort()
	if _, err := os.Stat(filepath.Join(s.Dir, id)); !os.IsNotExist(err) {
		t.Fatal("an aborted upload was kept")
	}
}

func TestTooBig(t *testing.T) {
	s := &Store{Dir: t.TempDir()}
	id, _, _ := s.Part("", "a", nil, false)
	for range MaxSize / MaxPart {
		if _, _, err := s.Part(id, "", make([]byte, MaxPart), false); err != nil {
			t.Fatal(err)
		}
	}
	if _, _, err := s.Part(id, "", []byte("x"), true); err == nil {
		t.Fatal("took more than MaxSize")
	}
	if _, err := os.Stat(filepath.Join(s.Dir, id)); !os.IsNotExist(err) {
		t.Fatal("kept a file too big")
	}
}

func TestClean(t *testing.T) {
	s := &Store{Dir: t.TempDir()}
	old := filepath.Join(s.Dir, "20200101-000000-0000000a")
	_ = os.Mkdir(old, 0o700)
	long := time.Now().Add(-Keep - time.Hour)
	_ = os.Chtimes(old, long, long)
	if _, _, err := s.Part("", "a", nil, true); err != nil {
		t.Fatal(err)
	}
	if _, err := os.Stat(old); !os.IsNotExist(err) {
		t.Fatal("an old file was kept")
	}
}

func TestSafeName(t *testing.T) {
	for in, want := range map[string]string{
		"IMG_0001.JPG":                    "IMG_0001.JPG",
		"../../etc/passwd":                "passwd",
		`C:\x\y.pdf`:                      "y.pdf",
		"":                                "file",
		".bashrc":                         "bashrc",
		"a b;$(rm).png":                   "a_b___rm_.png",
		"bilete av ø.jpg":                 "bilete_av_ø.jpg",
		strings.Repeat("ø", 200) + ".png": strings.Repeat("ø", 58) + ".png",
		"a" + strings.Repeat("写", 100):    "a" + strings.Repeat("写", 39),
	} {
		if got := SafeName(in); got != want {
			t.Errorf("SafeName(%q) = %q, want %q", in, got, want)
		}
	}
}

func TestPartTooBig(t *testing.T) {
	s := &Store{Dir: t.TempDir()}
	id, _, _ := s.Part("", "a", nil, false)
	if _, _, err := s.Part(id, "", make([]byte, MaxPart+1), true); err == nil {
		t.Fatal("took a part bigger than MaxPart")
	}
	if _, _, err := s.Part(id, "", nil, true); err == nil {
		t.Fatal("the upload was kept after a part too big")
	}
}

func TestPendingLimit(t *testing.T) {
	s := &Store{Dir: t.TempDir()}
	first, _, _ := s.Part("", "a", nil, false)
	for range MaxPending {
		if _, _, err := s.Part("", "b", nil, false); err != nil {
			t.Fatal(err)
		}
	}
	if _, _, err := s.Part(first, "", nil, true); err == nil {
		t.Fatal("the first of too many begun was kept")
	}
	if len(s.pending) != MaxPending {
		t.Fatalf("%d pending", len(s.pending))
	}
}

// TestRootLink: a root that is a link to another folder is not used, so
// clean never removes what is there.
func TestRootLink(t *testing.T) {
	other := t.TempDir()
	theirs := filepath.Join(other, "20200101-000000-00000000")
	_ = os.Mkdir(theirs, 0o755)
	long := time.Now().Add(-Keep - time.Hour)
	_ = os.Chtimes(theirs, long, long)
	link := filepath.Join(t.TempDir(), "up")
	if err := os.Symlink(other, link); err != nil {
		t.Skip(err)
	}
	s := &Store{Dir: link}
	if _, _, err := s.Part("", "a", nil, true); err == nil {
		t.Fatal("kept a file under a link")
	}
	if _, err := os.Stat(theirs); err != nil {
		t.Fatal("removed a folder through a link")
	}
}

// TestCleanOwnOnly: clean takes old folders a store made, and no others,
// and not one whose file was written lately.
func TestCleanOwnOnly(t *testing.T) {
	s := &Store{Dir: t.TempDir()}
	long := time.Now().Add(-Keep - time.Hour)
	foreign := filepath.Join(s.Dir, "keep-me")
	busy := filepath.Join(s.Dir, "20200101-000000-0000000b")
	_ = os.Mkdir(foreign, 0o700)
	_ = os.Mkdir(busy, 0o700)
	_ = os.WriteFile(filepath.Join(busy, "f"), nil, 0o600)
	_ = os.Chtimes(foreign, long, long)
	_ = os.Chtimes(busy, long, long)
	if _, _, err := s.Part("", "a", nil, true); err != nil {
		t.Fatal(err)
	}
	for _, d := range []string{foreign, busy} {
		if _, err := os.Stat(d); err != nil {
			t.Errorf("removed %s", d)
		}
	}
}
