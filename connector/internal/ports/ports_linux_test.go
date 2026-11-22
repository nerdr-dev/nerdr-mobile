package ports

import (
	"strings"
	"testing"
)

const netTCP = `  sl  local_address rem_address   st tx_queue rx_queue tr tm->when retrnsmt   uid  timeout inode
   0: 0100007F:1435 00000000:0000 0A 00000000:00000000 00:00000000 00000000  1000        0 111 1 0 100 0 0 10 0
   1: 00000000:0BB8 00000000:0000 0A 00000000:00000000 00:00000000 00000000  1000        0 222 1 0 100 0 0 10 0
   2: 0100007F:0016 00000000:0000 0A 00000000:00000000 00:00000000 00000000     0        0 333 1 0 100 0 0 10 0
   3: 0101A8C0:1F90 00000000:0000 0A 00000000:00000000 00:00000000 00000000  1000        0 444 1 0 100 0 0 10 0
   4: 0100007F:1435 0100007F:D431 01 00000000:00000000 00:00000000 00000000  1000        0 555 1 0 100 0 0 10 0
`

func TestParseNetTCP(t *testing.T) {
	ls, err := parseNetTCP(strings.NewReader(netTCP), false, 1000)
	if err != nil {
		t.Fatal(err)
	}
	// 5173 on loopback, 3000 on every address; not root's 22, not one on a
	// LAN address, not a connection.
	want := []listener{{port: 5173, addr: "127.0.0.1", inode: "111"}, {port: 3000, addr: "0.0.0.0", inode: "222"}}
	if len(ls) != len(want) || ls[0] != want[0] || ls[1] != want[1] {
		t.Fatalf("got %+v, want %+v", ls, want)
	}
}

func TestParseNetTCP6(t *testing.T) {
	const tcp6 = `  sl  local_address                         remote_address                        st tx_queue rx_queue tr tm->when retrnsmt   uid  timeout inode
   0: 00000000000000000000000001000000:1435 00000000000000000000000000000000:0000 0A 00000000:00000000 00:00000000 00000000  1000        0 666 1 0 100 0 0 10 0
   1: 00000000000000000000000000000000:0BB8 00000000000000000000000000000000:0000 0A 00000000:00000000 00:00000000 00000000  1000        0 777 1 0 100 0 0 10 0
   2: 0000000000000000FFFF00000200007F:2328 00000000000000000000000000000000:0000 0A 00000000:00000000 00:00000000 00000000  1000        0 888 1 0 100 0 0 10 0
`
	want := []listener{{port: 5173, addr: "::1", inode: "666"}, {port: 3000, addr: "::", inode: "777"}, {port: 9000, addr: "127.0.0.2", inode: "888"}}
	ls, err := parseNetTCP(strings.NewReader(tcp6), true, 1000)
	if err != nil {
		t.Fatal(err)
	}
	if len(ls) != len(want) {
		t.Fatalf("got %+v, want %+v", ls, want)
	}
	for i := range want {
		if ls[i] != want[i] {
			t.Fatalf("got %+v, want %+v", ls, want)
		}
	}
}
