// Package ports finds the TCP servers of the user's own on the machine,
// for the app to show one through SSH: a dev server, a preview, a
// storybook. It says which program listens, in which folder, and whether
// it answers HTTP; the app forwards the port over its SSH connection.
package ports

import (
	"bufio"
	"bytes"
	"context"
	"errors"
	"net"
	"sort"
	"strconv"
	"strings"
	"sync"
	"time"
)

// Port is a TCP port a program of the user's listens on.
type Port struct {
	Port int `json:"port"`
	// Host is the address to reach it at from the machine: the one it is
	// bound to, or for a wildcard 127.0.0.1 (0.0.0.0) or ::1 (::).
	Host string `json:"host"`
	// PID, Process and Command are the program's, when they could be read.
	PID     int    `json:"pid,omitempty"`
	Process string `json:"process,omitempty"`
	Command string `json:"command,omitempty"`
	// Dir is the program's working directory: the app matches it with a
	// tab's worktree.
	Dir string `json:"dir,omitempty"`
	// HTTP is whether it answered an HTTP request.
	HTTP bool `json:"http"`
}

// listener is one socket in LISTEN, as the system lists it.
type listener struct {
	port int
	// addr is the address it is bound to, as 127.0.0.1, ::1, 0.0.0.0 or ::.
	addr  string
	inode string
	pid   int
}

// reach is where a listener on addr is reached from the machine: the
// address itself, or loopback of its own family for a wildcard. A socket
// on :: may take IPv4 too, but need not (bindv6only), so ::1 it is.
func reach(addr string) string {
	switch addr {
	case "0.0.0.0":
		return "127.0.0.1"
	case "::":
		return "::1"
	}
	return addr
}

// probeTime is how long a port has to answer HTTP.
const probeTime = 400 * time.Millisecond

// List is the user's listening TCP ports, by port, each probed for HTTP.
// ctx bounds the whole of it, the programs it asks too.
func List(ctx context.Context) ([]Port, error) {
	ls, err := listeners(ctx)
	if err != nil {
		return nil, err
	}
	out := merge(ls)
	var wg sync.WaitGroup
	for i := range out {
		wg.Add(1)
		go func(p *Port) {
			defer wg.Done()
			p.HTTP = probe(ctx, p.Host, p.Port)
			if p.PID > 0 {
				p.Process, p.Command, p.Dir = describe(ctx, p.PID)
			}
		}(&out[i])
	}
	wg.Wait()
	if err := ctx.Err(); err != nil {
		return nil, errors.New("finding the ports took too long")
	}
	return out, nil
}

// merge makes a Port of each listener, at the address it is reached by.
// One program on the same port at the loopbacks of both families, as on
// 0.0.0.0 and ::, is one server, reached by IPv4; anything else stays
// apart: other programs, or one program on other addresses, as 127.0.0.1
// and 127.0.0.2, may be other servers.
func merge(ls []listener) []Port {
	type key struct {
		port, pid int
		at        string
	}
	var out []Port
	seen := map[key]int{}
	for _, l := range ls {
		host := reach(l.addr)
		at := host
		if host == "127.0.0.1" || host == "::1" {
			at = "localhost"
		}
		if l.pid > 0 {
			k := key{l.port, l.pid, at}
			if i, ok := seen[k]; ok {
				if strings.Contains(out[i].Host, ":") && !strings.Contains(host, ":") {
					out[i].Host = host
				}
				continue
			}
			seen[k] = len(out)
		}
		out = append(out, Port{Port: l.port, Host: host, PID: l.pid})
	}
	sort.SliceStable(out, func(i, j int) bool {
		if out[i].Port != out[j].Port {
			return out[i].Port < out[j].Port
		}
		return out[i].Host < out[j].Host
	})
	return out
}

// probe says whether host:port answers an HTTP request.
func probe(ctx context.Context, host string, port int) bool {
	ctx, cancel := context.WithTimeout(ctx, probeTime)
	defer cancel()
	var d net.Dialer
	c, err := d.DialContext(ctx, "tcp", net.JoinHostPort(host, strconv.Itoa(port)))
	if err != nil {
		return false
	}
	defer c.Close()
	deadline, _ := ctx.Deadline()
	_ = c.SetDeadline(deadline)
	if _, err := c.Write([]byte("HEAD / HTTP/1.0\r\nHost: localhost\r\n\r\n")); err != nil {
		return false
	}
	line, err := bufio.NewReader(c).ReadSlice('\n')
	return (err == nil || len(line) >= 5) && bytes.HasPrefix(line, []byte("HTTP/"))
}
