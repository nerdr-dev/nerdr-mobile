package ports

import (
	"bufio"
	"context"
	"encoding/hex"
	"io"
	"net"
	"os"
	"path/filepath"
	"strconv"
	"strings"
)

// listeners reads /proc/net/tcp and tcp6 for the sockets in LISTEN of the
// user's own, and /proc/*/fd for the programs that hold them.
func listeners(ctx context.Context) ([]listener, error) {
	uid := os.Getuid()
	var ls []listener
	for _, f := range []struct {
		path string
		v6   bool
	}{{"/proc/net/tcp", false}, {"/proc/net/tcp6", true}} {
		r, err := os.Open(f.path)
		if err != nil {
			if os.IsNotExist(err) && f.v6 {
				continue
			}
			return nil, err
		}
		got, err := parseNetTCP(r, f.v6, uid)
		r.Close()
		if err != nil {
			return nil, err
		}
		ls = append(ls, got...)
	}
	owners := socketOwners(ctx)
	for i := range ls {
		ls[i].pid = owners[ls[i].inode]
	}
	return ls, nil
}

// parseNetTCP takes the lines of /proc/net/tcp or tcp6 that listen and
// are uid's.
func parseNetTCP(r io.Reader, v6 bool, uid int) ([]listener, error) {
	var out []listener
	sc := bufio.NewScanner(r)
	first := true
	for sc.Scan() {
		if first {
			first = false
			continue
		}
		f := strings.Fields(sc.Text())
		// sl local rem st tx:rx tr:when retrnsmt uid timeout inode
		if len(f) < 10 || f[3] != "0A" {
			continue
		}
		if u, err := strconv.Atoi(f[7]); err != nil || u != uid {
			continue
		}
		addr, port, ok := strings.Cut(f[1], ":")
		if !ok {
			continue
		}
		n, err := strconv.ParseUint(port, 16, 16)
		if err != nil {
			continue
		}
		raw, err := hex.DecodeString(addr)
		if err != nil {
			continue
		}
		ip := procIP(raw)
		if ip == nil || !(ip.IsUnspecified() || ip.IsLoopback()) {
			// On a particular address, as a LAN one: not reached by
			// loopback; left out.
			continue
		}
		out = append(out, listener{port: int(n), addr: ip.String(), inode: f[9]})
	}
	return out, sc.Err()
}

// procIP is raw, an address as /proc/net/tcp* writes it: each 32-bit word
// in the host's order, little-endian here.
func procIP(raw []byte) net.IP {
	if len(raw) != 4 && len(raw) != 16 {
		return nil
	}
	ip := make(net.IP, len(raw))
	for w := 0; w < len(raw); w += 4 {
		for i := 0; i < 4; i++ {
			ip[w+i] = raw[w+3-i]
		}
	}
	if len(raw) == 16 {
		if v4 := ip.To4(); v4 != nil && !ip.IsUnspecified() {
			// ::ffff:a.b.c.d: an IPv4 address.
			return v4
		}
	}
	return ip
}

// socketOwners maps socket inodes to the pid holding them, for the
// processes whose fds can be read: the user's own.
func socketOwners(ctx context.Context) map[string]int {
	out := map[string]int{}
	dirs, _ := os.ReadDir("/proc")
	for _, d := range dirs {
		if ctx.Err() != nil {
			break
		}
		pid, err := strconv.Atoi(d.Name())
		if err != nil {
			continue
		}
		fds, err := os.ReadDir(filepath.Join("/proc", d.Name(), "fd"))
		if err != nil {
			continue
		}
		for _, fd := range fds {
			l, err := os.Readlink(filepath.Join("/proc", d.Name(), "fd", fd.Name()))
			if err != nil || !strings.HasPrefix(l, "socket:[") {
				continue
			}
			inode := strings.TrimSuffix(strings.TrimPrefix(l, "socket:["), "]")
			if _, ok := out[inode]; !ok {
				out[inode] = pid
			}
		}
	}
	return out
}

// describe is pid's name, command line and working directory.
func describe(_ context.Context, pid int) (process, command, dir string) {
	p := filepath.Join("/proc", strconv.Itoa(pid))
	if b, err := os.ReadFile(filepath.Join(p, "comm")); err == nil {
		process = strings.TrimSpace(string(b))
	}
	if b, err := os.ReadFile(filepath.Join(p, "cmdline")); err == nil {
		command = strings.TrimSpace(strings.ReplaceAll(string(b), "\x00", " "))
		if len(command) > 300 {
			command = command[:300] + "…"
		}
	}
	dir, _ = os.Readlink(filepath.Join(p, "cwd"))
	return
}
