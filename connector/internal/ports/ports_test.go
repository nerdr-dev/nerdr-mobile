package ports

import (
	"context"
	"net"
	"net/http"
	"testing"
)

func TestMerge(t *testing.T) {
	got := merge([]listener{
		// One program on both families: one server, reached by IPv4.
		{port: 3000, addr: "::", pid: 7},
		{port: 3000, addr: "0.0.0.0", pid: 7},
		// Two programs on one port, one on each loopback: two servers.
		{port: 5173, addr: "::1", pid: 9},
		{port: 5173, addr: "127.0.0.1", pid: 8},
		// IPv6 only, on every address: reached at ::1, not by IPv4.
		{port: 8080, addr: "::", pid: 10},
		// Another loopback address: reached at it.
		{port: 9000, addr: "127.0.0.2", pid: 11},
		// One program on two IPv4 loopbacks, one port: two servers.
		{port: 9100, addr: "127.0.0.1", pid: 12},
		{port: 9100, addr: "127.0.0.2", pid: 12},
	})
	want := []Port{
		{Port: 3000, Host: "127.0.0.1", PID: 7},
		{Port: 5173, Host: "127.0.0.1", PID: 8},
		{Port: 5173, Host: "::1", PID: 9},
		{Port: 8080, Host: "::1", PID: 10},
		{Port: 9000, Host: "127.0.0.2", PID: 11},
		{Port: 9100, Host: "127.0.0.1", PID: 12},
		{Port: 9100, Host: "127.0.0.2", PID: 12},
	}
	if len(got) != len(want) {
		t.Fatalf("merge = %+v, want %+v", got, want)
	}
	for i := range want {
		if got[i] != want[i] {
			t.Fatalf("merge = %+v, want %+v", got, want)
		}
	}
}

func TestProbe(t *testing.T) {
	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer ln.Close()
	go http.Serve(ln, http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {}))
	port := ln.Addr().(*net.TCPAddr).Port
	if !probe(context.Background(), "127.0.0.1", port) {
		t.Error("an HTTP server is not taken for one")
	}

	raw, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer raw.Close()
	go func() {
		for {
			c, err := raw.Accept()
			if err != nil {
				return
			}
			c.Write([]byte("SSH-2.0-not-http\r\n"))
			c.Close()
		}
	}()
	if probe(context.Background(), "127.0.0.1", raw.Addr().(*net.TCPAddr).Port) {
		t.Error("a server that is not HTTP is taken for one")
	}
}

func TestListFindsOwnServer(t *testing.T) {
	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer ln.Close()
	go http.Serve(ln, http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {}))
	port := ln.Addr().(*net.TCPAddr).Port
	ps, err := List(context.Background())
	if err != nil {
		t.Fatal(err)
	}
	for _, p := range ps {
		if p.Port == port {
			if !p.HTTP || p.Host != "127.0.0.1" || p.Dir == "" || p.PID == 0 {
				t.Errorf("found %+v", p)
			}
			return
		}
	}
	t.Errorf("port %d not in %+v", port, ps)
}

func TestListIPv6Only(t *testing.T) {
	ln, err := net.Listen("tcp6", "[::1]:0")
	if err != nil {
		t.Skip("no IPv6 loopback:", err)
	}
	defer ln.Close()
	go http.Serve(ln, http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {}))
	port := ln.Addr().(*net.TCPAddr).Port
	ps, err := List(context.Background())
	if err != nil {
		t.Fatal(err)
	}
	for _, p := range ps {
		if p.Port == port {
			if p.Host != "::1" || !p.HTTP {
				t.Errorf("found %+v, want it at ::1, answering HTTP", p)
			}
			return
		}
	}
	t.Errorf("port %d not in %+v", port, ps)
}
