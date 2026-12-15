// A single-peer, single-destination relay. The encrypted tunnel terminates in
// a userspace network stack, not a macOS route or a privileged TUN device.
package main

import (
	"bufio"
	"crypto/ecdh"
	"crypto/rand"
	"encoding/base64"
	"encoding/hex"
	"errors"
	"fmt"
	"io"
	"net"
	"net/netip"
	"os"
	"strings"
	"sync/atomic"
	"time"

	"golang.zx2c4.com/wireguard/conn"
	"golang.zx2c4.com/wireguard/device"
	"golang.zx2c4.com/wireguard/tun/netstack"
)

const port = 8015
const phone = "10.213.46.2"
const mtu = 1280
const wirePort = 51820

var idleTimeout = 5 * time.Minute
var closeTimeout = 10 * time.Second

func validTarget(s string) (netip.Addr, error) {
	addr, err := netip.ParseAddr(s)
	if err != nil || !addr.Is4() || !addr.IsPrivate() || addr.String() == phone {
		return netip.Addr{}, errors.New("invalid target")
	}
	return addr, nil
}

func publicKey(s string) ([]byte, error) {
	key, err := base64.StdEncoding.DecodeString(s)
	if err != nil || len(key) != 32 {
		return nil, errors.New("invalid public key")
	}
	pk, err := ecdh.X25519().NewPublicKey(key)
	if err != nil {
		return nil, err
	}
	tmp, err := ecdh.X25519().GenerateKey(rand.Reader)
	if err != nil {
		return nil, err
	}
	if _, err = tmp.ECDH(pk); err != nil {
		return nil, err
	}
	return key, nil
}

type tunnel struct {
	dev   *device.Device
	stack *netstack.Net
	pub   string
}

func startTunnel(local netip.Addr, peer []byte, allowed netip.Addr, listen int, endpoint string) (*tunnel, error) {
	secret, err := ecdh.X25519().GenerateKey(rand.Reader)
	if err != nil {
		return nil, err
	}
	return startWithKey(secret, local, peer, allowed, listen, endpoint)
}

func startWithKey(secret *ecdh.PrivateKey, local netip.Addr, peer []byte, allowed netip.Addr, listen int, endpoint string) (*tunnel, error) {
	virtual, stack, err := netstack.CreateNetTUN([]netip.Addr{local}, nil, mtu)
	if err != nil {
		return nil, err
	}
	dev := device.NewDevice(virtual, conn.NewDefaultBind(), device.NewLogger(device.LogLevelSilent, ""))
	cfg := fmt.Sprintf("private_key=%s\nlisten_port=%d\npublic_key=%s\nallowed_ip=%s/32\n",
		hex.EncodeToString(secret.Bytes()), listen, hex.EncodeToString(peer), allowed)
	if endpoint != "" {
		cfg += "endpoint=" + endpoint + "\n"
	}
	if err = dev.IpcSet(cfg); err != nil {
		dev.Close()
		return nil, err
	}
	if err = dev.Up(); err != nil {
		dev.Close()
		return nil, err
	}
	return &tunnel{dev, stack, base64.StdEncoding.EncodeToString(secret.PublicKey().Bytes())}, nil
}

type counters struct {
	opened, failed, active, bytes atomic.Int64
}

func (c *counters) pipe(client net.Conn, dst netip.AddrPort) {
	defer client.Close()
	server, err := net.DialTimeout("tcp4", dst.String(), 3*time.Second)
	if err != nil {
		c.failed.Add(1)
		return
	}
	defer server.Close()
	if tc, ok := server.(*net.TCPConn); ok {
		_ = tc.SetKeepAlive(true)
		_ = tc.SetKeepAlivePeriod(30 * time.Second)
	}
	c.opened.Add(1)
	c.active.Add(1)
	defer c.active.Add(-1)
	var lastActivity atomic.Int64
	var closing atomic.Bool
	lastActivity.Store(time.Now().UnixNano())
	done := make(chan struct{}, 2)
	copyStream := func(out, in net.Conn) {
		defer func() { done <- struct{}{} }()
		buf := make([]byte, 64*1024)
		for {
			step := idleTimeout / 2
			if step > 5*time.Second {
				step = 5 * time.Second
			}
			if step < 20*time.Millisecond {
				step = 20 * time.Millisecond
			}
			if !closing.Load() {
				_ = in.SetReadDeadline(time.Now().Add(step))
			}
			n, err := in.Read(buf)
			if n > 0 {
				now := time.Now()
				lastActivity.Store(now.UnixNano())
				if !closing.Load() {
					_ = out.SetWriteDeadline(now.Add(idleTimeout))
				}
				sent, e := out.Write(buf[:n])
				c.bytes.Add(int64(sent))
				if sent > 0 {
					lastActivity.Store(time.Now().UnixNano())
				}
				if e != nil || sent != n {
					break
				}
			}
			if err != nil {
				if ne, ok := err.(net.Error); ok && ne.Timeout() && !closing.Load() {
					if time.Since(time.Unix(0, lastActivity.Load())) < idleTimeout {
						continue
					}
				}
				break
			}
		}
		if h, ok := out.(interface{ CloseWrite() error }); ok {
			_ = h.CloseWrite()
		}
	}
	go copyStream(server, client)
	go copyStream(client, server)
	<-done
	closing.Store(true)
	limit := time.Now().Add(closeTimeout)
	_ = client.SetDeadline(limit)
	_ = server.SetDeadline(limit)
	select {
	case <-done:
	case <-time.After(closeTimeout):
	}
}

func serve(listener net.Listener, dst netip.AddrPort, c *counters) {
	slots := make(chan struct{}, 8)
	for {
		client, err := listener.Accept()
		if err != nil {
			return
		}
		addr, ok := client.RemoteAddr().(*net.TCPAddr)
		if !ok || addr.IP.String() != phone {
			client.Close()
			continue
		}
		select {
		case slots <- struct{}{}:
			go func() { defer func() { <-slots }(); c.pipe(client, dst) }()
		default:
			client.Close()
		}
	}
}

// Never log or persist the device configuration. Only return whether a peer
// has completed at least one authenticated handshake in this session.
func (t *tunnel) paired() bool {
	dump, err := t.dev.IpcGet()
	if err != nil {
		return false
	}
	for _, field := range strings.Split(dump, "\n") {
		if stamp, ok := strings.CutPrefix(field, "last_handshake_time_sec="); ok {
			return stamp != "" && stamp != "0"
		}
	}
	return false
}

func run() error {
	if len(os.Args) != 2 {
		return errors.New("target required")
	}
	ip, err := validTarget(os.Args[1])
	if err != nil {
		return err
	}
	ctrl := bufio.NewReaderSize(os.Stdin, 256)
	line, err := ctrl.ReadSlice('\n')
	if err != nil {
		return err
	}
	peer, err := publicKey(strings.TrimRight(string(line), "\r\n"))
	if err != nil {
		return err
	}
	tunnel, err := startTunnel(ip, peer, netip.MustParseAddr(phone), wirePort, "")
	if err != nil {
		return err
	}
	defer tunnel.dev.Close()
	addr := netip.AddrPortFrom(ip, port)
	listener, err := tunnel.stack.ListenTCPAddrPort(addr)
	if err != nil {
		return err
	}
	defer listener.Close()
	var c counters
	go serve(listener, addr, &c)
	fmt.Println("READY", tunnel.pub)
	stop := make(chan struct{})
	go func() { _, _ = ctrl.ReadByte(); close(stop) }()
	ticker := time.NewTicker(time.Second)
	defer ticker.Stop()
	limit := time.NewTimer(60 * time.Minute)
	defer limit.Stop()
	for {
		select {
		case <-stop:
			return nil
		case <-limit.C:
			return nil
		case <-ticker.C:
			fmt.Println("COUNTS", c.opened.Load(), c.active.Load(), c.failed.Load(), c.bytes.Load(), tunnel.paired())
		}
	}
}

func main() {
	if err := run(); err != nil && !errors.Is(err, io.EOF) {
		fmt.Fprintln(os.Stderr, "Relay unavailable")
		os.Exit(1)
	}
}
