//go:build linux

package main

import (
	"context"
	"encoding/binary"
	"errors"
	"flag"
	"fmt"
	"io"
	"log"
	"net"
	"net/netip"
	"os"
	"os/exec"
	"os/signal"
	"strings"
	"sync"
	"sync/atomic"
	"syscall"
	"time"
	"unsafe"
)

// Linux uses option 80 at both SOL_IP and SOL_IPV6.
const soOriginalDst = 80

func parseOriginalDst(raw []byte) (netip.AddrPort, error) {
	if len(raw) < 4 {
		return netip.AddrPort{}, errors.New("short original-destination sockaddr")
	}
	port := binary.BigEndian.Uint16(raw[2:4])
	var addr netip.Addr
	switch family := binary.NativeEndian.Uint16(raw[:2]); family {
	case syscall.AF_INET:
		if len(raw) < 16 {
			return netip.AddrPort{}, errors.New("short sockaddr_in")
		}
		addr = netip.AddrFrom4([4]byte(raw[4:8]))
	case syscall.AF_INET6:
		if len(raw) < 28 {
			return netip.AddrPort{}, errors.New("short sockaddr_in6")
		}
		addr = netip.AddrFrom16([16]byte(raw[8:24])).Unmap()
		if scope := binary.NativeEndian.Uint32(raw[24:28]); scope != 0 && addr.Is6() {
			addr = addr.WithZone(fmt.Sprint(scope))
		}
	default:
		return netip.AddrPort{}, fmt.Errorf("unexpected sockaddr family %d", family)
	}
	if port == 0 {
		return netip.AddrPort{}, errors.New("zero original-destination port")
	}
	return netip.AddrPortFrom(addr, port), nil
}

func originalDst(client *net.TCPConn) (netip.AddrPort, error) {
	level := syscall.IPPROTO_IPV6
	if client.RemoteAddr().(*net.TCPAddr).AddrPort().Addr().Unmap().Is4() {
		level = syscall.IPPROTO_IP
	}
	socket, err := client.SyscallConn()
	if err != nil {
		return netip.AddrPort{}, err
	}
	var raw [28]byte
	size := uint32(len(raw))
	var socketErr syscall.Errno
	err = socket.Control(func(fd uintptr) {
		_, _, socketErr = syscall.Syscall6(syscall.SYS_GETSOCKOPT, fd,
			uintptr(level), soOriginalDst, uintptr(unsafe.Pointer(&raw[0])),
			uintptr(unsafe.Pointer(&size)), 0)
	})
	if err != nil {
		return netip.AddrPort{}, err
	}
	if socketErr != 0 {
		return netip.AddrPort{}, socketErr
	}
	if size > uint32(len(raw)) {
		return netip.AddrPort{}, errors.New("oversized original-destination sockaddr")
	}
	return parseOriginalDst(raw[:size])
}

func isLocalDestination(dst, listener netip.AddrPort, locals []net.Addr) bool {
	addr := dst.Addr().Unmap().WithZone("")
	if addr.IsUnspecified() || addr.IsLoopback() || addr == listener.Addr().Unmap().WithZone("") {
		return true
	}
	for _, local := range locals {
		if ipnet, ok := local.(*net.IPNet); ok {
			ip, _ := netip.AddrFromSlice(ipnet.IP)
			if addr == ip.Unmap() {
				return true
			}
		}
	}
	return false
}

func relay(client, upstream *net.TCPConn) error {
	defer client.Close()
	defer upstream.Close()

	results := make(chan error, 2)
	pump := func(dst, src *net.TCPConn) {
		_, err := io.Copy(dst, src)
		if err == nil {
			err = dst.CloseWrite()
		}
		results <- err
	}
	go pump(upstream, client)
	go pump(client, upstream)
	first := <-results
	if first != nil {
		client.Close()
		upstream.Close()
	}
	return errors.Join(first, <-results)
}

const maxBypassDestinations = 4096

type bypassCache struct {
	ttl       time.Duration
	workers   chan struct{}
	mu        sync.Mutex
	expires   map[netip.Addr]time.Time
	nextSweep time.Time
}

// Reserve before invoking nft so concurrent failures share one update.
func (c *bypassCache) reserve(addr netip.Addr, now time.Time) bool {
	c.mu.Lock()
	defer c.mu.Unlock()

	if !now.Before(c.nextSweep) {
		for addr, expiry := range c.expires {
			if !now.Before(expiry) {
				delete(c.expires, addr)
			}
		}
		c.nextSweep = now.Add(time.Minute)
	}
	expiry, seen := c.expires[addr]
	if now.Before(expiry) || (!seen && len(c.expires) >= maxBypassDestinations) {
		return false
	}
	c.expires[addr] = now.Add(c.ttl)
	return true
}

func (c *bypassCache) add(addr netip.Addr) error {
	if c.ttl == 0 {
		return nil
	}
	// Cap concurrent nft processes even when failures span many addresses.
	select {
	case c.workers <- struct{}{}:
		defer func() { <-c.workers }()
	default:
		return nil
	}
	addr = addr.Unmap().WithZone("")
	if !c.reserve(addr, time.Now()) {
		return nil
	}

	set := "tcp_relay_bypass6"
	if addr.Is4() {
		set = "tcp_relay_bypass4"
	}
	timeout := fmt.Sprintf("%dms", c.ttl.Milliseconds())
	ctx, cancel := context.WithTimeout(context.Background(), time.Second)
	defer cancel()
	out, err := exec.CommandContext(ctx, "/usr/sbin/nft", "add", "element", "inet", "fw4",
		set, "{", addr.String(), "timeout", timeout, "}").CombinedOutput()
	if err != nil {
		// Retry later on a transient update error without spawning on every failure.
		c.mu.Lock()
		c.expires[addr] = time.Now().Add(min(time.Second, c.ttl))
		c.mu.Unlock()
		return fmt.Errorf("add %s to %s: %w: %s", addr, set, err, strings.TrimSpace(string(out)))
	}
	return nil
}

func bypassDialError(err error) bool {
	var netErr net.Error
	return (errors.As(err, &netErr) && netErr.Timeout()) ||
		errors.Is(err, syscall.ECONNREFUSED) ||
		errors.Is(err, syscall.ENETUNREACH) || errors.Is(err, syscall.EHOSTUNREACH) ||
		errors.Is(err, syscall.ENETDOWN) || errors.Is(err, syscall.EHOSTDOWN)
}

type reporter struct {
	verbose     bool
	dialTimeout time.Duration
	bypass      bypassCache
	nextLog     atomic.Int64
}

func (r *reporter) failure(peer net.Addr, err error) {
	if r.verbose {
		log.Printf("%v: %v", peer, err)
		return
	}
	now, next := time.Now().UnixNano(), r.nextLog.Load()
	if now >= next && r.nextLog.CompareAndSwap(next, now+int64(time.Second)) {
		log.Printf("%v", err)
	}
}

func (r *reporter) handle(client *net.TCPConn) error {
	defer client.Close()
	dst, err := originalDst(client)
	if err != nil {
		return fmt.Errorf("get original destination: %w", err)
	}
	locals, err := net.InterfaceAddrs()
	if err != nil {
		return fmt.Errorf("list local addresses: %w", err)
	}
	if isLocalDestination(dst, client.LocalAddr().(*net.TCPAddr).AddrPort(), locals) {
		return fmt.Errorf("refused local destination %s", dst)
	}
	if r.verbose {
		log.Printf("%s -> %s", client.RemoteAddr(), dst)
	}
	return r.connect(client, dst)
}

func (r *reporter) connect(client *net.TCPConn, dst netip.AddrPort) error {
	upstream, err := net.DialTimeout("tcp", dst.String(), r.dialTimeout)
	if err != nil {
		// The client handshake has already completed due to REDIRECT.
		// Signal the upstream failure immediately, before invoking nft.
		client.SetLinger(0)
		client.Close()
		if bypassDialError(err) {
			return errors.Join(err, r.bypass.add(dst.Addr()))
		}
		return err
	}
	return relay(client, upstream.(*net.TCPConn))
}

func main() {
	listen := flag.String("listen", ":18081", "TCP listen address")
	maxConns := flag.Int("max-conns", 4096, "maximum concurrent connections")
	verbose := flag.Bool("v", false, "log individual connections and errors")
	dialTimeout := flag.Duration("dial-timeout", 3*time.Second, "timeout for connecting to the original destination")
	bypassTTL := flag.Duration("bypass-ttl", 10*time.Minute, "bypass failed destination addresses for this long (0 disables)")
	readyFile := flag.String("ready-file", "", "create this file after binding the listener")
	flag.Parse()
	if *maxConns < 1 {
		log.Fatal("-max-conns must be positive")
	}
	if *dialTimeout <= 0 {
		log.Fatal("-dial-timeout must be positive")
	}
	if *bypassTTL != 0 && *bypassTTL < time.Millisecond {
		log.Fatal("-bypass-ttl must be zero or at least 1ms")
	}

	ctx, stop := signal.NotifyContext(context.Background(), syscall.SIGTERM, os.Interrupt)
	defer stop()
	// On Linux the wildcard address with network "tcp" binds an IPv6 socket
	// with IPV6_V6ONLY disabled, also accepting IPv4-mapped peers.
	listener, err := net.Listen("tcp", *listen)
	if err != nil {
		log.Fatal(err)
	}
	tcpListener := listener.(*net.TCPListener)
	if *readyFile != "" {
		if err := os.WriteFile(*readyFile, nil, 0600); err != nil {
			log.Fatal(err)
		}
	}
	log.Printf("listening on %s (max %d connections)", listener.Addr(), *maxConns)
	go func() {
		<-ctx.Done()
		listener.Close()
	}()

	slots := make(chan struct{}, *maxConns)
	var active sync.WaitGroup
	report := reporter{
		verbose:     *verbose,
		dialTimeout: *dialTimeout,
		bypass: bypassCache{
			ttl:     *bypassTTL,
			workers: make(chan struct{}, 4),
			expires: make(map[netip.Addr]time.Time),
		},
	}
	for ctx.Err() == nil {
		client, err := tcpListener.AcceptTCP()
		if err != nil {
			if ctx.Err() == nil {
				report.failure(nil, err)
				time.Sleep(100 * time.Millisecond)
			}
			continue
		}
		select {
		case slots <- struct{}{}:
			active.Add(1)
			go func() {
				defer active.Done()
				defer func() { <-slots }()
				if err := report.handle(client); err != nil {
					report.failure(client.RemoteAddr(), err)
				}
			}()
		default:
			client.Close()
			if *verbose {
				report.failure(client.RemoteAddr(), errors.New("connection limit reached"))
			}
		}
	}

	done := make(chan struct{})
	go func() {
		active.Wait()
		close(done)
	}()
	select {
	case <-done:
	case <-time.After(5 * time.Second):
		log.Print("shutdown grace period expired")
	}
}
