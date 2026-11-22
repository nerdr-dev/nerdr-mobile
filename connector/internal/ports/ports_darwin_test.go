package ports

import "testing"

func TestParseLsof(t *testing.T) {
	out := []byte("p100\nf20\ntIPv4\nn127.0.0.1:5173\nf21\ntIPv6\nn*:5173\np200\nf5\ntIPv6\nn*:3000\nf6\ntIPv4\nn192.168.1.2:8080\n")
	got := parseLsof(out)
	want := []listener{
		{port: 5173, addr: "127.0.0.1", pid: 100},
		{port: 5173, addr: "::", pid: 100},
		{port: 3000, addr: "::", pid: 200},
	}
	if len(got) != len(want) {
		t.Fatalf("got %+v, want %+v", got, want)
	}
	for i := range want {
		if got[i] != want[i] {
			t.Fatalf("got %+v, want %+v", got, want)
		}
	}
}
