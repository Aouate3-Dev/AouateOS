package main

import (
	"bufio"
	"io"
	"net"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

func TestScreenWS(t *testing.T) {
	s, _ := testServer(t)
	dir, err := os.MkdirTemp("", "scr")
	if err != nil {
		t.Fatal(err)
	}
	defer os.RemoveAll(dir)
	screenFlagPath = filepath.Join(dir, "enabled")
	screenSockPath = filepath.Join(dir, "s.sock")
	old := screenMax
	screenMax = 1
	defer func() { screenMax = old }()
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
		req := "GET /api/screen/ws HTTP/1.1\r\nHost: " + host + "\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\nSec-WebSocket-Version: 13\r\nSec-WebSocket-Protocol: binary\r\n"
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
		t.Errorf("screen off should be 403, got %q", l)
	}
	if err := os.WriteFile(screenFlagPath, []byte("on\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	if _, _, l := open("http://"+host, cookie); !strings.Contains(l, "502") {
		t.Errorf("nothing sharing should be 502, got %q", l)
	}

	// A stand-in for x11vnc: says hello, then shouts back whatever it is sent.
	ln, err := net.Listen("unix", screenSockPath)
	if err != nil {
		t.Fatal(err)
	}
	defer ln.Close()
	go func() {
		for {
			cn, err := ln.Accept()
			if err != nil {
				return
			}
			go func() {
				defer cn.Close()
				_, _ = cn.Write([]byte("RFB 003.008\n"))
				b := make([]byte, 100)
				for {
					n, err := cn.Read(b)
					if n > 0 {
						_, _ = cn.Write([]byte(strings.ToUpper(string(b[:n]))))
					}
					if err != nil {
						return
					}
				}
			}()
		}
	}()

	conn, br, status := open("http://"+host, cookie)
	defer conn.Close()
	if !strings.Contains(status, "101") {
		t.Fatalf("handshake: %q", status)
	}
	var accept, proto bool
	for {
		l, err := br.ReadString('\n')
		if err != nil || l == "\r\n" {
			break
		}
		accept = accept || strings.Contains(l, "s3pPLMBiTxaQ9kYGzzhZRbK+xOo=")
		proto = proto || strings.Contains(l, "Sec-WebSocket-Protocol: binary")
	}
	if !accept || !proto {
		t.Errorf("handshake headers: accept=%v protocol=%v", accept, proto)
	}
	if _, _, l := open("http://"+host, cookie); !strings.Contains(l, "429") {
		t.Errorf("over the limit should be 429, got %q", l)
	}
	read := func(want string) string {
		var got strings.Builder
		for !strings.Contains(got.String(), want) {
			var h [2]byte
			if _, err := io.ReadFull(br, h[:]); err != nil {
				t.Fatalf("waiting for %q, got %q: %v", want, got.String(), err)
			}
			n := int(h[1] & 0x7f)
			buf := make([]byte, n)
			if _, err := io.ReadFull(br, buf); err != nil {
				t.Fatal(err)
			}
			got.Write(buf)
		}
		return got.String()
	}
	read("RFB 003.008")
	_, _ = conn.Write(maskedFrame(2, []byte("hi there")))
	read("HI THERE")
	conn.Close()
	deadline := time.Now().Add(5 * time.Second)
	for screenActive.Load() != 0 && time.Now().Before(deadline) {
		time.Sleep(50 * time.Millisecond)
	}
	if screenActive.Load() != 0 {
		t.Errorf("screen slot not released: %d", screenActive.Load())
	}
}

func TestScreenNeedsPasswordAgain(t *testing.T) {
	s, _ := testServer(t)
	s.elevation = true
	r := httptest.NewRequest("GET", "/api/screen/ws", nil)
	if !s.needsElevation(r) {
		t.Error("opening the screen should ask for the password again")
	}
}
