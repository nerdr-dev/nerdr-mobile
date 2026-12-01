// Package upload keeps the files the app sends, such as a photo, on the
// connector's machine, for an agent to read: the app sends a file in
// parts, each under the protocol's line, and is told where it is kept,
// which it puts in what it says to the agent.
package upload

import (
	"crypto/rand"
	"encoding/hex"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"regexp"
	"strings"
	"sync"
	"time"
	"unicode"
	"unicode/utf8"
)

// MaxSize is how big a file may be.
const MaxSize = 50 << 20

// MaxPart is how big one part may be, so that its line, in base64, stays
// well under the protocol's 4 MB.
const MaxPart = 1 << 20

// MaxPending is how many files one connection may have begun and not
// ended: beginning another drops the one begun first, which an app that
// failed on it left behind.
const MaxPending = 4

// maxName is how long a file's name may be, in bytes, well under the 255
// file systems take.
const maxName = 120

// ownDir is the name of a folder a store made for a file; clean removes
// no other.
var ownDir = regexp.MustCompile(`^[0-9]{8}-[0-9]{6}-[0-9a-f]{8}$`)

// Keep is how long a file is kept: those older are removed when another
// comes.
const Keep = 7 * 24 * time.Hour

// Store keeps files in a folder of their own each, under Dir.
type Store struct {
	// Dir is where; made, readable by the user only, when the first
	// file comes.
	Dir string

	mu      sync.Mutex
	pending map[string]*pending
}

type pending struct {
	f     *os.File
	path  string
	size  int64
	begun time.Time
}

// Default is a store in the user's cache folder.
func Default() (*Store, error) {
	c, err := os.UserCacheDir()
	if err != nil {
		return nil, err
	}
	return &Store{Dir: filepath.Join(c, "nerdr-mobile", "uploads")}, nil
}

// Part takes one part of a file. With id "", it begins a new file named
// name; else it is the next part of the file id names. With last, the file
// is whole, and path says where it is; until then path is "".
func (s *Store) Part(id, name string, data []byte, last bool) (newID, path string, err error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if len(data) > MaxPart {
		s.drop(id)
		return "", "", fmt.Errorf("a part may be %d MB at most", MaxPart>>20)
	}
	var p *pending
	if id == "" {
		if id, p, err = s.begin(name); err != nil {
			return "", "", err
		}
	} else if p = s.pending[id]; p == nil {
		return "", "", errors.New("no such upload: it was ended, or the connection was")
	}
	if p.size+int64(len(data)) > MaxSize {
		s.drop(id)
		return "", "", fmt.Errorf("a file may be %d MB at most", MaxSize>>20)
	}
	if _, err := p.f.Write(data); err != nil {
		s.drop(id)
		return "", "", err
	}
	p.size += int64(len(data))
	if !last {
		return id, "", nil
	}
	delete(s.pending, id)
	if err := p.f.Close(); err != nil {
		_ = os.RemoveAll(filepath.Dir(p.path))
		return "", "", err
	}
	return id, p.path, nil
}

// begin makes the file, in a new folder so that two of the same name are
// both kept, and removes those kept longer than Keep.
func (s *Store) begin(name string) (string, *pending, error) {
	if err := s.root(); err != nil {
		return "", nil, err
	}
	s.clean()
	if len(s.pending) >= MaxPending {
		first := ""
		for id, p := range s.pending {
			if first == "" || p.begun.Before(s.pending[first].begun) {
				first = id
			}
		}
		s.drop(first)
	}
	b := make([]byte, 4)
	_, _ = rand.Read(b)
	id := time.Now().Format("20060102-150405") + "-" + hex.EncodeToString(b)
	dir := filepath.Join(s.Dir, id)
	if err := os.Mkdir(dir, 0o700); err != nil {
		return "", nil, err
	}
	path := filepath.Join(dir, SafeName(name))
	f, err := os.OpenFile(path, os.O_WRONLY|os.O_CREATE|os.O_EXCL, 0o600)
	if err != nil {
		_ = os.RemoveAll(dir)
		return "", nil, err
	}
	if s.pending == nil {
		s.pending = map[string]*pending{}
	}
	p := &pending{f: f, path: path, begun: time.Now()}
	s.pending[id] = p
	return id, p, nil
}

// Drop forgets the file id names, not yet whole, and removes it: a part
// of it could not be had.
func (s *Store) Drop(id string) {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.drop(id)
}

func (s *Store) drop(id string) {
	p := s.pending[id]
	if p == nil {
		return
	}
	delete(s.pending, id)
	_ = p.f.Close()
	_ = os.RemoveAll(filepath.Dir(p.path))
}

// Abort removes the files not yet whole: the connection they came over
// ended.
func (s *Store) Abort() {
	s.mu.Lock()
	defer s.mu.Unlock()
	for id := range s.pending {
		s.drop(id)
	}
}

// root makes Dir, or finds it: a folder of the user's own, not a link to
// one, which nobody else may read, so that what clean removes is only
// ever what a store put there.
func (s *Store) root() error {
	if err := os.MkdirAll(s.Dir, 0o700); err != nil {
		return err
	}
	fi, err := os.Lstat(s.Dir)
	if err != nil {
		return err
	}
	if !fi.IsDir() {
		return fmt.Errorf("%s is not a folder, so files are not kept there", s.Dir)
	}
	if !ownedByMe(fi) {
		return fmt.Errorf("%s is not the user's own, so files are not kept there", s.Dir)
	}
	if fi.Mode().Perm() != 0o700 {
		return os.Chmod(s.Dir, 0o700)
	}
	return nil
}

// clean removes the files kept longer than Keep: the folders a store
// made, and nothing else, by when their file was last written, so that
// one another connection still sends is not taken.
func (s *Store) clean() {
	es, err := os.ReadDir(s.Dir)
	if err != nil {
		return
	}
	old := time.Now().Add(-Keep)
	for _, e := range es {
		if _, busy := s.pending[e.Name()]; busy || !e.IsDir() || !ownDir.MatchString(e.Name()) {
			continue
		}
		if newest(filepath.Join(s.Dir, e.Name())).Before(old) {
			_ = os.RemoveAll(filepath.Join(s.Dir, e.Name()))
		}
	}
}

// newest is when the folder dir, or a file in it, last changed.
func newest(dir string) time.Time {
	var t time.Time
	if fi, err := os.Lstat(dir); err == nil {
		t = fi.ModTime()
	}
	es, _ := os.ReadDir(dir)
	for _, e := range es {
		if fi, err := e.Info(); err == nil && fi.ModTime().After(t) {
			t = fi.ModTime()
		}
	}
	return t
}

// SafeName is name as a file's name that is plain to type: its last part
// only, without characters a shell or an agent's prompt would take for
// something else, and never empty.
func SafeName(name string) string {
	name = filepath.Base(strings.ReplaceAll(name, "\\", "/"))
	var b strings.Builder
	for _, r := range name {
		switch {
		case r == '.' || r == '-' || r == '_':
			b.WriteRune(r)
		case unicode.IsLetter(r) || unicode.IsDigit(r):
			b.WriteRune(r)
		default:
			b.WriteRune('_')
		}
	}
	out := strings.TrimLeft(b.String(), ".")
	if len(out) > maxName {
		ext := filepath.Ext(out)
		if len(ext) > 16 {
			ext = ""
		}
		stem := out[:maxName-len(ext)]
		// Not in the middle of a letter.
		for !utf8.ValidString(stem) {
			stem = stem[:len(stem)-1]
		}
		out = stem + ext
	}
	if out == "" || out == "_" {
		out = "file"
	}
	return out
}
