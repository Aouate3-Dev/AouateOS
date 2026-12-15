package main

import (
	"bufio"
	"bytes"
	"context"
	"errors"
	"net"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

func TestWSAcceptVector(t *testing.T) {
	// The example from RFC 6455 section 1.3.
	if got := wsAccept("dGhlIHNhbXBsZSBub25jZQ=="); got != "s3pPLMBiTxaQ9kYGzzhZRbK+xOo=" {
		t.Fatalf("bad accept key: %s", got)
	}
}

func maskedFrame(op byte, payload []byte) []byte {
	mask := []byte{1, 2, 3, 4}
	hdr := []byte{0x80 | op}
	switch n := len(payload); {
	case n < 126:
		hdr = append(hdr, 0x80|byte(n))
	default:
		hdr = append(hdr, 0x80|126, byte(n>>8), byte(n))
	}
	hdr = append(hdr, mask...)
	out := make([]byte, len(payload))
	for i, b := range payload {
		out[i] = b ^ mask[i%4]
	}
	return append(hdr, out...)
}

func TestWSFrames(t *testing.T) {
	for _, n := range []int{0, 5, 125, 126, 700} {
		p := bytes.Repeat([]byte("x"), n)
		op, fin, got, err := wsReadFrame(bufio.NewReader(bytes.NewReader(maskedFrame(2, p))))
		if err != nil || op != 2 || !fin || !bytes.Equal(got, p) {
			t.Fatalf("len %d: op=%d fin=%v err=%v", n, op, fin, err)
		}
		var b bytes.Buffer
		if err := wsWriteFrame(&b, 2, p); err != nil {
			t.Fatal(err)
		}
		if b.Bytes()[0] != 0x82 {
			t.Fatalf("server frame header %x", b.Bytes()[0])
		}
	}
	// An unmasked client frame is refused.
	if _, _, _, err := wsReadFrame(bufio.NewReader(bytes.NewReader([]byte{0x82, 0x01, 'x'}))); err == nil {
		t.Error("unmasked frame should be rejected")
	}
	// An absurdly large length is refused without allocating it.
	huge := []byte{0x82, 0x80 | 127, 0, 0, 0, 0, 0x7f, 0xff, 0xff, 0xff, 1, 2, 3, 4}
	if _, _, _, err := wsReadFrame(bufio.NewReader(bytes.NewReader(huge))); err == nil {
		t.Error("huge frame should be rejected")
	}
}

func TestTerminalWS(t *testing.T) {
	s, _ := testServer(t)
	termFlagPath = filepath.Join(t.TempDir(), "enabled")
	termCommand = []string{"/bin/sh", "-c", "echo ready; read x; echo got:$x"}
	old := termMax
	termMax = 1
	defer func() { termMax = old }()
	srv := httptest.NewServer(s.routes())
	defer srv.Close()
	host := strings.TrimPrefix(srv.URL, "http://")
	c, _ := login(t, s.routes())
	cookie := cookieName + "=" + c.Value

	open := func(origin, ck string) (net.Conn, *bufio.Reader, string) {
		conn, err := net.Dial("tcp", host)
		if err != nil {
			t.Fatal(err)
		}
		_ = conn.SetDeadline(time.Now().Add(8 * time.Second))
		req := "GET /api/terminal/ws HTTP/1.1\r\nHost: " + host + "\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\nSec-WebSocket-Version: 13\r\n"
		if origin != "" {
			req += "Origin: " + origin + "\r\n"
		}
		if ck != "" {
			req += "Cookie: " + ck + "\r\n"
		}
		_, _ = conn.Write([]byte(req + "\r\n"))
		br := bufio.NewReader(conn)
		line, _ := br.ReadString('\n')
		return conn, br, line
	}

	if _, _, l := open("http://"+host, ""); !strings.Contains(l, "401") {
		t.Errorf("no session should be 401, got %q", l)
	}
	if _, _, l := open("http://evil.example", cookie); !strings.Contains(l, "403") {
		t.Errorf("foreign origin should be 403, got %q", l)
	}
	if _, _, l := open("http://"+host, cookie); !strings.Contains(l, "403") {
		t.Errorf("terminal off should be 403, got %q", l)
	}
	if err := os.WriteFile(termFlagPath, []byte("on\n"), 0o644); err != nil {
		t.Fatal(err)
	}

	conn, br, status := open("http://"+host, cookie)
	defer conn.Close()
	if !strings.Contains(status, "101") {
		t.Fatalf("handshake: %q", status)
	}
	var sawAccept bool
	for {
		l, err := br.ReadString('\n')
		if err != nil || l == "\r\n" {
			break
		}
		if strings.Contains(l, "s3pPLMBiTxaQ9kYGzzhZRbK+xOo=") {
			sawAccept = true
		}
	}
	if !sawAccept {
		t.Error("handshake lacks the accept key")
	}
	// A second terminal is refused while the first is open (limit 1).
	if _, _, l := open("http://"+host, cookie); !strings.Contains(l, "429") {
		t.Errorf("over the limit should be 429, got %q", l)
	}
	readUntil := func(want string) string {
		var got strings.Builder
		for !strings.Contains(got.String(), want) {
			op, _, p, err := func() (byte, bool, []byte, error) {
				// server frames are unmasked: parse by hand
				var h [2]byte
				if _, err := br.Read(h[:1]); err != nil {
					return 0, false, nil, err
				}
				if _, err := br.Read(h[1:]); err != nil {
					return 0, false, nil, err
				}
				n := int(h[1] & 0x7f)
				if n == 126 {
					a, _ := br.ReadByte()
					b, _ := br.ReadByte()
					n = int(a)<<8 | int(b)
				}
				buf := make([]byte, n)
				for i := 0; i < n; i++ {
					b, err := br.ReadByte()
					if err != nil {
						return 0, false, nil, err
					}
					buf[i] = b
				}
				return h[0] & 0x0f, true, buf, nil
			}()
			if err != nil {
				t.Fatalf("waiting for %q, got %q: %v", want, got.String(), err)
			}
			if op == 8 {
				break
			}
			got.Write(p)
		}
		return got.String()
	}
	readUntil("ready")
	_, _ = conn.Write(maskedFrame(1, []byte(`{"cols":100,"rows":30}`)))
	_, _ = conn.Write(maskedFrame(2, []byte("hello\n")))
	if out := readUntil("got:hello"); !strings.Contains(out, "got:hello") {
		t.Fatalf("typed text didn't come back: %q", out)
	}
	conn.Close()
	// The slot is released once the session ends.
	deadline := time.Now().Add(5 * time.Second)
	for termActive.Load() != 0 && time.Now().Before(deadline) {
		time.Sleep(50 * time.Millisecond)
	}
	if termActive.Load() != 0 {
		t.Errorf("terminal slot not released: %d", termActive.Load())
	}
}

func TestContainerShellCommand(t *testing.T) {
	c := containerShellCommand("pihole")
	if c[0] != "podman" || c[1] != "exec" || c[2] != "-it" {
		t.Fatalf("unexpected command %v", c)
	}
	found := false
	for _, a := range c {
		if a == "pihole" {
			found = true
		}
		if strings.ContainsAny(a, ";|&") && a != c[len(c)-1] {
			t.Errorf("shell metacharacter in %q", a)
		}
	}
	if !found {
		t.Error("container name missing")
	}
}

func TestContainerTerminalChecks(t *testing.T) {
	s, _ := testServer(t)
	termFlagPath = filepath.Join(t.TempDir(), "enabled")
	if err := os.WriteFile(termFlagPath, []byte("on\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	var asked []string
	s.run = func(_ context.Context, _, name string, args ...string) (string, error) {
		asked = append(asked, name+" "+strings.Join(args, " "))
		if len(args) > 2 && args[2] == "ghost" {
			return "", errors.New("no such container")
		}
		return "", nil
	}
	h := s.routes()
	c, _ := login(t, h)
	try := func(q string) int {
		req := httptest.NewRequest("GET", "/api/terminal/ws?container="+q, nil)
		req.Host = "panel.test"
		req.Header.Set("Origin", "http://panel.test")
		req.Header.Set("Upgrade", "websocket")
		req.Header.Set("Connection", "Upgrade")
		req.Header.Set("Sec-WebSocket-Key", "dGhlIHNhbXBsZSBub25jZQ==")
		req.Header.Set("Sec-WebSocket-Version", "13")
		req.AddCookie(c)
		rec := httptest.NewRecorder()
		h.ServeHTTP(rec, req)
		return rec.Code
	}
	if code := try("a%2Fb"); code != 400 {
		t.Errorf("bad name should be 400, got %d", code)
	}
	if code := try("ghost"); code != 404 {
		t.Errorf("missing container should be 404, got %d", code)
	}
}
