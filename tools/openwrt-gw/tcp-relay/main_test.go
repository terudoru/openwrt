package main

import (
	"encoding/binary"
	"errors"
	"io"
	"net"
	"net/netip"
	"syscall"
	"testing"
	"time"
)

func TestParseOriginalDst(t *testing.T) {
	v4 := make([]byte, 16)
	binary.NativeEndian.PutUint16(v4, syscall.AF_INET)
	binary.BigEndian.PutUint16(v4[2:], 8080)
	copy(v4[4:], netip.MustParseAddr("192.0.2.8").AsSlice())
	v6 := make([]byte, 28)
	binary.NativeEndian.PutUint16(v6, syscall.AF_INET6)
	binary.BigEndian.PutUint16(v6[2:], 443)
	copy(v6[8:], netip.MustParseAddr("fe80::8").AsSlice())
	binary.NativeEndian.PutUint32(v6[24:], 7)
	mapped := append([]byte(nil), v6...)
	copy(mapped[8:], netip.MustParseAddr("::ffff:192.0.2.8").AsSlice())
	zeroPort := append([]byte(nil), v4...)
	binary.BigEndian.PutUint16(zeroPort[2:], 0)
	unknown := append([]byte(nil), v4...)
	binary.NativeEndian.PutUint16(unknown, 99)

	for _, tc := range []struct {
		name string
		raw  []byte
		want string
	}{
		{"IPv4", v4, "192.0.2.8:8080"},
		{"scoped IPv6", v6, "[fe80::8%7]:443"},
		{"mapped IPv4", mapped, "192.0.2.8:443"},
		{"short family", v4[:1], ""},
		{"short IPv4", v4[:8], ""},
		{"short IPv6", v6[:24], ""},
		{"unknown family", unknown, ""},
		{"zero port", zeroPort, ""},
	} {
		t.Run(tc.name, func(t *testing.T) {
			got, err := parseOriginalDst(tc.raw)
			if tc.want == "" {
				if err == nil {
					t.Fatalf("accepted invalid sockaddr: %v", got)
				}
			} else if want := netip.MustParseAddrPort(tc.want); got != want || err != nil {
				t.Fatalf("got %v, %v, want %v", got, err, want)
			}
		})
	}
}

func TestLoopGuard(t *testing.T) {
	locals := []net.Addr{
		&net.IPNet{IP: net.ParseIP("192.0.2.1"), Mask: net.CIDRMask(24, 32)},
		&net.IPNet{IP: net.ParseIP("fe80::1"), Mask: net.CIDRMask(64, 128)},
	}
	listener := netip.MustParseAddrPort("[2001:db8::1]:18081")
	for _, tc := range []struct {
		dst  string
		want bool
	}{
		{"[2001:db8::1]:18081", true},
		{"[::ffff:192.0.2.1]:443", true},
		{"[fe80::1%5]:443", true},
		{"127.22.1.5:80", true},
		{"[::1]:80", true},
		{"0.0.0.0:18081", true},
		{"[::]:18081", true},
		{"192.0.2.2:18081", false},
		{"[2001:db8::2]:18081", false},
	} {
		if got := isLocalDestination(netip.MustParseAddrPort(tc.dst), listener, locals); got != tc.want {
			t.Errorf("%s: got %v, want %v", tc.dst, got, tc.want)
		}
	}
}

func tcpPair(t *testing.T) (*net.TCPConn, *net.TCPConn) {
	t.Helper()
	listener, err := net.ListenTCP("tcp4", &net.TCPAddr{IP: net.IPv4(127, 0, 0, 1)})
	if err != nil {
		t.Fatal(err)
	}
	defer listener.Close()
	client, err := net.DialTCP("tcp4", nil, listener.Addr().(*net.TCPAddr))
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { client.Close() })
	server, err := listener.AcceptTCP()
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { server.Close() })
	deadline := time.Now().Add(5 * time.Second)
	if err := client.SetDeadline(deadline); err != nil {
		t.Fatal(err)
	}
	if err := server.SetDeadline(deadline); err != nil {
		t.Fatal(err)
	}
	return client, server
}

func TestRelayHalfClose(t *testing.T) {
	client, incoming := tcpPair(t)
	outgoing, server := tcpPair(t)
	done := make(chan error, 1)
	go func() { done <- relay(incoming, outgoing) }()

	for _, flow := range []struct {
		src, dst *net.TCPConn
		data     string
	}{
		{client, server, "request"},
		{server, client, "response after request EOF"},
	} {
		if _, err := io.WriteString(flow.src, flow.data); err != nil {
			t.Fatal(err)
		}
		if err := flow.src.CloseWrite(); err != nil {
			t.Fatal(err)
		}
		got, err := io.ReadAll(flow.dst)
		if err != nil || string(got) != flow.data {
			t.Fatalf("got %q, %v, want %q", got, err, flow.data)
		}
	}
	select {
	case err := <-done:
		if err != nil {
			t.Fatal(err)
		}
	case <-time.After(5 * time.Second):
		t.Fatal("relay did not finish")
	}
}

func TestFailedDialResetsClient(t *testing.T) {
	client, incoming := tcpPair(t)
	// Documentation prefix. A host with IPv6 egress will time out; a
	// host without a route can fail immediately.
	dst := netip.MustParseAddrPort("[2001:db8:ffff::beef]:8080")
	const timeout = 75 * time.Millisecond
	deadline := time.Now().Add(timeout + 500*time.Millisecond)
	if err := client.SetReadDeadline(deadline); err != nil {
		t.Fatal(err)
	}
	report := reporter{dialTimeout: timeout}
	done := make(chan error, 1)
	go func() { done <- report.connect(incoming, dst) }()

	var buf [1]byte
	n, err := client.Read(buf[:])
	if n != 0 || !errors.Is(err, syscall.ECONNRESET) {
		t.Fatalf("got %d bytes and %v, want connection reset", n, err)
	}
	if time.Now().After(deadline) {
		t.Fatal("reset arrived after the dial timeout plus margin")
	}
	if err := <-done; !bypassDialError(err) {
		t.Fatalf("want unreachable or timed-out dial, got %v", err)
	}
}

func TestBypassCacheDeduplicatesAndExpires(t *testing.T) {
	cache := bypassCache{
		ttl:     10 * time.Minute,
		expires: make(map[netip.Addr]time.Time),
	}
	addr := netip.MustParseAddr("2001:db8::4")
	now := time.Now()
	const attempts = 32
	results := make(chan bool, attempts)
	for range attempts {
		go func() { results <- cache.reserve(addr, now) }()
	}
	var accepted int
	for range attempts {
		if <-results {
			accepted++
		}
	}
	if accepted != 1 {
		t.Fatalf("accepted %d concurrent updates, want 1", accepted)
	}
	if !cache.reserve(netip.MustParseAddr("192.0.2.4"), now) {
		t.Fatal("a different address was suppressed")
	}
	if cache.reserve(addr, now.Add(cache.ttl-time.Millisecond)) {
		t.Fatal("accepted an update before expiry")
	}
	if !cache.reserve(addr, now.Add(cache.ttl)) {
		t.Fatal("suppressed an update after expiry")
	}
}
