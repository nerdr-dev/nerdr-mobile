package ports

import (
	"bufio"
	"bytes"
	"context"
	"errors"
	"fmt"
	"net"
	"os/exec"
	"strconv"
	"strings"
)

// command finds name in PATH, or else in the system's own folders, which
// SSH's PATH can lack: lsof is in /usr/sbin.
func command(ctx context.Context, name string, args ...string) *exec.Cmd {
	path, err := exec.LookPath(name)
	if err != nil {
		for _, d := range []string{"/usr/sbin", "/usr/bin", "/bin", "/sbin"} {
			if p, err := exec.LookPath(d + "/" + name); err == nil {
				path = p
				break
			}
		}
	}
	if path == "" {
		path = name
	}
	return exec.CommandContext(ctx, path, args...)
}

// listeners asks lsof for the TCP sockets in LISTEN of the user's own.
func listeners(ctx context.Context) ([]listener, error) {
	out, err := command(ctx, "lsof", "-nP", "-a", "-iTCP", "-sTCP:LISTEN", "-u", strconv.Itoa(uidNow()), "-Fptn").Output()
	if err != nil {
		// lsof exits 1, saying nothing, when there is nothing to list.
		var ee *exec.ExitError
		if errors.As(err, &ee) && ee.ExitCode() == 1 && len(bytes.TrimSpace(ee.Stderr)) == 0 && ctx.Err() == nil {
			return parseLsof(out), nil
		}
		if ctx.Err() != nil {
			return nil, errors.New("lsof took too long to list the ports")
		}
		return nil, fmt.Errorf("could not list the ports with lsof: %v", err)
	}
	return parseLsof(out), nil
}

// parseLsof reads lsof's -Fptn lines: p<pid>, then for each socket
// t<IPv4|IPv6> and n<addr>:<port>.
func parseLsof(b []byte) []listener {
	var ls []listener
	pid, v6 := 0, false
	sc := bufio.NewScanner(bytes.NewReader(b))
	for sc.Scan() {
		line := sc.Text()
		if line == "" {
			continue
		}
		switch line[0] {
		case 'p':
			pid, _ = strconv.Atoi(line[1:])
		case 't':
			v6 = line[1:] == "IPv6"
		case 'n':
			i := strings.LastIndex(line, ":")
			if i < 0 {
				continue
			}
			addr := line[1:i]
			port, err := strconv.Atoi(line[i+1:])
			if err != nil {
				continue
			}
			addr = strings.Trim(addr, "[]")
			if addr == "*" {
				// lsof's wildcard, of the family its t line said.
				addr = "0.0.0.0"
				if v6 {
					addr = "::"
				}
			}
			ip := net.ParseIP(addr)
			if ip == nil || !(ip.IsUnspecified() || ip.IsLoopback()) {
				continue
			}
			ls = append(ls, listener{port: port, addr: ip.String(), pid: pid})
		}
	}
	return ls
}

// describe is pid's name, command line and working directory.
func describe(ctx context.Context, pid int) (process, cmdline, dir string) {
	p := strconv.Itoa(pid)
	if out, err := command(ctx, "ps", "-o", "comm=", "-p", p).Output(); err == nil {
		process = strings.TrimSpace(string(out))
		if i := strings.LastIndex(process, "/"); i >= 0 {
			process = process[i+1:]
		}
	}
	if out, err := command(ctx, "ps", "-o", "command=", "-p", p).Output(); err == nil {
		cmdline = strings.TrimSpace(string(out))
	}
	if out, err := command(ctx, "lsof", "-a", "-p", p, "-d", "cwd", "-Fn").Output(); err == nil {
		for _, l := range strings.Split(string(out), "\n") {
			if strings.HasPrefix(l, "n") {
				dir = l[1:]
			}
		}
	}
	return
}
