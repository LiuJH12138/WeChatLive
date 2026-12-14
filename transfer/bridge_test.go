package main

import (
	"bytes"
	"context"
	"crypto/ecdh"
	"crypto/rand"
	"encoding/base64"
	"io"
	"net"
	"net/netip"
	"testing"
	"time"
)

func TestInputs(t *testing.T) {
	for _, s := range []string{"", "a.b", "127.0.0.1", "0.0.0.0", "1.1.1.1", "::1", "172.17.0.2/24", phone, "192.168.1.2:80"} {
		if _, err := validTarget(s); err == nil {
			t.Fatal("invalid destination accepted")
		}
	}
	if _, err := validTarget("172.17.0.2"); err != nil {
		t.Fatal(err)
	}
	for _, s := range []string{"", "hi", base64.StdEncoding.EncodeToString(make([]byte, 32))} {
		if _, err := publicKey(s); err == nil {
			t.Fatal("invalid key accepted")
		}
	}
}

// Two real WireGuard endpoints, connected only over the offline build sandbox's loopback.
// A synthetic service echoes bytes. No WeChat process, external DNS, LAN or host network.
func TestLocalTunnel(t *testing.T) {
	clientKey, err := ecdh.X25519().GenerateKey(rand.Reader)
	if err != nil {
		t.Fatal(err)
	}
	target := netip.MustParseAddr("172.17.123.45")
	clientIP := netip.MustParseAddr(phone)
	server, err := startTunnel(target, clientKey.PublicKey().Bytes(), clientIP, wirePort, "")
	if err != nil {
		t.Fatal(err)
	}
	defer server.dev.Close()
	pub, err := publicKey(server.pub)
	if err != nil {
		t.Fatal(err)
	}
	handset, err := startWithKey(clientKey, clientIP, pub, target, 0, "127.0.0.1:51820")
	if err != nil {
		t.Fatal(err)
	}
	defer handset.dev.Close()
	if server.paired() {
		t.Fatal("false handshake")
	}
	service, err := net.ListenTCP("tcp4", &net.TCPAddr{IP: net.IPv4(127, 0, 0, 1)})
	if err != nil {
		t.Fatal(err)
	}
	defer service.Close()
	go func() {
		conn, e := service.Accept()
		if e != nil {
			return
		}
		defer conn.Close()
		_, _ = io.Copy(conn, conn)
	}()
	l, err := server.stack.ListenTCPAddrPort(netip.AddrPortFrom(target, port))
	if err != nil {
		t.Fatal(err)
	}
	defer l.Close()
	c := new(counters)
	go serve(l, service.Addr().(*net.TCPAddr).AddrPort(), c)
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	conn, err := handset.stack.DialContext(ctx, "tcp4", netip.AddrPortFrom(target, port).String())
	if err != nil {
		t.Fatal(err)
	}
	defer conn.Close()
	_ = conn.SetDeadline(time.Now().Add(10 * time.Second))
	packet := bytes.Repeat([]byte("offline fixture!"), 65536)
	go func() { _, _ = conn.Write(packet) }()
	echo := make([]byte, len(packet))
	if _, err = io.ReadFull(conn, echo); err != nil || !bytes.Equal(echo, packet) {
		t.Fatal("echo mismatch", err)
	}
	if c.opened.Load() != 1 || !server.paired() {
		t.Fatal("unexpected connection state")
	}
	for _, bad := range []string{"172.17.123.45:8016", "172.17.123.46:8015"} {
		check, stop := context.WithTimeout(ctx, 400*time.Millisecond)
		other, e := handset.stack.DialContext(check, "tcp4", bad)
		stop()
		if e == nil {
			other.Close()
			t.Fatal("unexpected destination allowed")
		}
	}
	if c.opened.Load() != 1 {
		t.Fatal("unintended relay")
	}
	conn.Close()
	service.Close()
	denied, e := handset.stack.DialContext(ctx, "tcp4", netip.AddrPortFrom(target, port).String())
	if e != nil {
		t.Fatal(e)
	}
	defer denied.Close()
	denied.SetReadDeadline(time.Now().Add(time.Second))
	if n, _ := denied.Read(echo[:1]); n != 0 || c.failed.Load() != 1 {
		t.Fatal("failed connection not reported")
	}
}
