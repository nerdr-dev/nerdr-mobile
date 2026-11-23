// Package starter starts nerdr in a folder where it does not run, and
// finds the folders it could be started in: those with saved tabs.
//
// nerdr has no command that only starts its core. `nerdr bridge FOLDER`,
// what `nerdr connect` runs over SSH, starts one when none runs, as nerdr
// started in the folder would: with the login shell's environment, and out
// of the SSH session where logind would end it. Run with nothing on its
// standard input, it starts the core, finds no client and ends; the core
// works on, and starts the agents of the saved tabs by itself.
package starter

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"os/exec"
	"strings"
	"time"
)

// Stopped is a folder with saved tabs where no nerdr runs.
type Stopped struct {
	Folder string `json:"folder"`
	// Tabs is how many tabs were saved; Saved when.
	Tabs  int        `json:"tabs"`
	Saved *time.Time `json:"saved,omitempty"`
}

// Nerdr starts nerdr through the nerdr program.
type Nerdr struct {
	// Program is the nerdr program.
	Program string
}

// Stopped are the folders with saved tabs where no nerdr runs, as
// `nerdr list --all --json` says them.
func (n Nerdr) Stopped(ctx context.Context) ([]Stopped, error) {
	out, err := run(exec.CommandContext(ctx, n.Program, "list", "--all", "--json"))
	if err != nil {
		return nil, err
	}
	var list []struct {
		Root    string     `json:"root"`
		Running bool       `json:"running"`
		Tabs    int        `json:"tabs"`
		Saved   *time.Time `json:"saved"`
	}
	if err := json.Unmarshal(out, &list); err != nil {
		return nil, fmt.Errorf("nerdr list --all --json: %w", err)
	}
	stopped := []Stopped{}
	for _, f := range list {
		if !f.Running && f.Root != "" {
			stopped = append(stopped, Stopped{Folder: f.Root, Tabs: f.Tabs, Saved: f.Saved})
		}
	}
	return stopped, nil
}

// Start starts nerdr in folder, unless it runs there already. It returns
// once the core runs, or with why it could not be started.
func (n Nerdr) Start(ctx context.Context, folder string) error {
	cmd := exec.CommandContext(ctx, n.Program, "bridge", folder)
	// Nothing on stdin: the bridge has no client to pass on, and ends.
	cmd.Stdin = nil
	out, err := run(cmd)
	if why := refusal(out); why != "" {
		return errors.New(why)
	}
	return err
}

// run runs cmd, and is its output, or an error with the first line it
// wrote on stderr.
func run(cmd *exec.Cmd) ([]byte, error) {
	var stderr strings.Builder
	cmd.Stderr = &stderr
	out, err := cmd.Output()
	if err != nil {
		if msg, _, _ := strings.Cut(strings.TrimSpace(stderr.String()), "\n"); msg != "" {
			return out, errors.New(msg)
		}
		return out, err
	}
	return out, nil
}

// refusal is the reason a bridge gave for not reaching a core, or "". The
// bridge writes it as JSON in a frame of nerdr's own, after its preamble;
// only the JSON is read, which a new frame layout leaves as it is.
func refusal(out []byte) string {
	i := bytes.Index(out, []byte(`{"reason"`))
	if i < 0 {
		return ""
	}
	var r struct {
		Reason string `json:"reason"`
	}
	if json.NewDecoder(bytes.NewReader(out[i:])).Decode(&r) != nil {
		return ""
	}
	return r.Reason
}
