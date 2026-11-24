// Package nerdrapi is a client of nerdr's API: it runs `nerdr api FOLDER`
// and talks JSON lines with it, matching answers to requests and handing
// on the events. See nerdr's docs, chapter "Build on nerdr".
package nerdrapi

import (
	"bufio"
	"bytes"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os/exec"
	"strings"
	"sync"
)

// maxLine is the longest line nerdr's API sends, and a little more.
const maxLine = 4<<20 + 1024

// ErrEnded is Call's error when the connection ended before the answer
// came. For a quit that is the answer: nerdr may close before it says so.
var ErrEnded = errors.New("the connection to nerdr ended before it answered")

// Welcome is the first line of `nerdr api`. That of
// `nerdr api --servers` has no Root, and lists the Machines.
type Welcome struct {
	API      int       `json:"api"`
	Version  string    `json:"version"`
	Root     string    `json:"root"`
	Error    string    `json:"error,omitempty"`
	Machines []Machine `json:"machines,omitempty"`
}

// Machine is a machine `nerdr api --servers` reaches, as its welcome and
// its machine events say it.
type Machine struct {
	Machine string `json:"machine"`
	// Status is "connected", "connecting" or "down"; Error says why down.
	Status  string `json:"status"`
	Error   string `json:"error,omitempty"`
	Version string `json:"version,omitempty"`
	Root    string `json:"root,omitempty"`
}

// Client is a connection to the API of one folder's nerdr.
type Client struct {
	Welcome Welcome

	cmd   *exec.Cmd
	stdin io.WriteCloser

	mu      sync.Mutex
	next    int64
	waiting map[int64]chan answer
	ended   bool

	events chan json.RawMessage
}

type answer struct {
	ID     *int64          `json:"id"`
	Event  string          `json:"event"`
	Result json.RawMessage `json:"result"`
	Error  string          `json:"error"`
}

// Start runs cmd, a `nerdr api FOLDER`, and reads its welcome. The error
// is what nerdr said on standard error when it did not connect.
func Start(cmd *exec.Cmd) (*Client, error) {
	stdin, err := cmd.StdinPipe()
	if err != nil {
		return nil, err
	}
	stdout, err := cmd.StdoutPipe()
	if err != nil {
		return nil, err
	}
	var stderr bytes.Buffer
	cmd.Stderr = &stderr
	if err := cmd.Start(); err != nil {
		return nil, err
	}
	sc := bufio.NewScanner(stdout)
	sc.Buffer(make([]byte, 64<<10), maxLine)
	c := &Client{cmd: cmd, stdin: stdin, waiting: map[int64]chan answer{}, events: make(chan json.RawMessage, 64)}
	if !sc.Scan() {
		_ = stdin.Close()
		_ = cmd.Wait()
		// The first line says why; an older nerdr goes on with its usage.
		if msg, _, _ := strings.Cut(strings.TrimSpace(stderr.String()), "\n"); msg != "" {
			return nil, errors.New(msg)
		}
		return nil, errors.New("nerdr api ended without a welcome")
	}
	if err := json.Unmarshal(sc.Bytes(), &c.Welcome); err != nil {
		c.Close()
		_ = cmd.Wait()
		return nil, fmt.Errorf("nerdr api's welcome: %w", err)
	}
	if c.Welcome.Error != "" {
		c.Close()
		_ = cmd.Wait()
		return nil, errors.New(c.Welcome.Error)
	}
	go c.read(sc)
	return c, nil
}

// read sorts nerdr's lines into answers and events until it ends.
func (c *Client) read(sc *bufio.Scanner) {
	for sc.Scan() {
		var a answer
		if json.Unmarshal(sc.Bytes(), &a) != nil {
			continue
		}
		if a.Event != "" {
			c.events <- json.RawMessage(bytes.Clone(sc.Bytes()))
			continue
		}
		if a.ID == nil {
			continue
		}
		c.mu.Lock()
		ch := c.waiting[*a.ID]
		delete(c.waiting, *a.ID)
		c.mu.Unlock()
		if ch != nil {
			ch <- a
		}
	}
	c.mu.Lock()
	c.ended = true
	for id, ch := range c.waiting {
		close(ch)
		delete(c.waiting, id)
	}
	c.mu.Unlock()
	close(c.events)
	_ = c.cmd.Wait()
}

// Call sends the request op with params and waits for its result; the
// error is nerdr's own sentence when it refused.
func (c *Client) Call(op string, params map[string]json.RawMessage) (json.RawMessage, error) {
	req := map[string]any{}
	for k, v := range params {
		req[k] = v
	}
	ch := make(chan answer, 1)
	c.mu.Lock()
	if c.ended {
		c.mu.Unlock()
		return nil, errors.New("the connection to nerdr has ended")
	}
	c.next++
	id := c.next
	req["id"], req["op"] = id, op
	line, err := json.Marshal(req)
	if err == nil {
		c.waiting[id] = ch
		_, err = c.stdin.Write(append(line, '\n'))
		if err != nil {
			delete(c.waiting, id)
		}
	}
	c.mu.Unlock()
	if err != nil {
		return nil, err
	}
	a, ok := <-ch
	if !ok {
		return nil, ErrEnded
	}
	if a.Error != "" {
		return nil, errors.New(a.Error)
	}
	if len(a.Result) == 0 {
		return json.RawMessage("{}"), nil
	}
	return a.Result, nil
}

// Events are nerdr's events, each the line as nerdr sent it, once
// subscribe has been called. The channel closes when the connection ends.
func (c *Client) Events() <-chan json.RawMessage { return c.events }

// Close ends the connection and stops `nerdr api`.
func (c *Client) Close() {
	_ = c.stdin.Close()
	if c.cmd.Process != nil {
		_ = c.cmd.Process.Kill()
	}
}
