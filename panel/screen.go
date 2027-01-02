package main

import (
	"bufio"
	"fmt"
	"io"
	"log"
	"net"
	"net/http"
	"net/url"
	"os"
	"os/exec"
	"strings"
	"sync"
	"sync/atomic"
	"time"
)

// Remote screen (a KVM in the browser). When turned on, x11vnc (started by aouateos-screen.service)
// shares this machine's own display, login screen included, on a private Unix socket that only root
// can open: there is no network port. The panel is the only way in: it checks the signed-in user
// (and asks for the password again), then relays the browser's WebSocket to that socket for noVNC.

var (
	screenFlagPath = "/etc/aouateos/screen-enabled"
	screenSockPath = "/run/aouateos-screen/screen.sock"
	screenNoVNCDir = "/usr/share/novnc"
	screenMax      = int32(3)
	screenActive   atomic.Int32
)

func screenEnabled() bool {
	_, err := os.Stat(screenFlagPath)
	return err == nil
}

func (s *Server) handleScreenStatus(w http.ResponseWriter, r *http.Request, ss *session) {
	_, haveVNC := exec.LookPath("x11vnc")
	_, errNo := os.Stat(screenNoVNCDir)
	_, errSock := os.Stat(screenSockPath)
	active := false
	if out, _ := s.cmd(5*time.Second, "systemctl", "is-active", "aouateos-screen.service"); strings.TrimSpace(out) == "active" {
		active = true
	}
	writeJSON(w, 200, map[string]any{
		"enabled": screenEnabled(),
		"active":  active,
		"sharing": errSock == nil,
		"server":  haveVNC == nil || os.Getenv("AOUATEOS_TEST") != "",
		"viewer":  errNo == nil || os.Getenv("AOUATEOS_TEST") != "",
		"viewers": screenActive.Load(),
	})
}

func (s *Server) handleScreenSet(w http.ResponseWriter, r *http.Request, ss *session) {
	var in struct{ Enabled bool }
	if !readJSON(w, r, &in) {
		return
	}
	s.audit(ss, r, fmt.Sprintf("remote screen enabled=%v", in.Enabled))
	arg := "off"
	if in.Enabled {
		arg = "on"
	}
	if out, err := s.cmd(60*time.Second, "/usr/sbin/aouateos-screen", arg); err != nil {
		msg := strings.TrimSpace(out)
		if msg == "" {
			msg = err.Error()
		}
		fail(w, 500, msg)
		return
	}
	writeJSON(w, 200, map[string]bool{"ok": true})
}

// handleScreenWS relays the browser's WebSocket (binary frames, as noVNC sends them) to the screen
// socket. The socket only speaks raw VNC, so the panel does the WebSocket part.
func (s *Server) handleScreenWS(w http.ResponseWriter, r *http.Request, ss *session) {
	refuse := func(code int, why string) {
		log.Printf("remote screen refused (%d): %s user=%s ip=%s", code, why, ss.User, clientIP(r))
		fail(w, code, why)
	}
	if !strings.EqualFold(r.Header.Get("Upgrade"), "websocket") || r.Header.Get("Sec-WebSocket-Key") == "" || r.Header.Get("Sec-WebSocket-Version") != "13" {
		refuse(400, "this address is for the screen page")
		return
	}
	o, err := url.Parse(r.Header.Get("Origin"))
	if r.Header.Get("Origin") == "" || err != nil || o.Host != r.Host {
		refuse(403, "bad origin")
		return
	}
	if !screenEnabled() {
		refuse(403, "the remote screen is turned off")
		return
	}
	if screenActive.Add(1) > screenMax {
		screenActive.Add(-1)
		refuse(429, "too many people are viewing the screen")
		return
	}
	defer screenActive.Add(-1)
	log.Printf("remote screen: connection attempt user=%s ip=%s", ss.User, clientIP(r))
	backend, err := net.DialTimeout("unix", screenSockPath, 5*time.Second)
	if err != nil {
		refuse(502, "the screen isn't being shared yet ("+err.Error()+")")
		return
	}
	defer backend.Close()
	hj, ok := w.(http.Hijacker)
	if !ok {
		refuse(500, "screen not supported here")
		return
	}
	conn, buf, err := hj.Hijack()
	if err != nil {
		return
	}
	defer conn.Close()
	s.audit(ss, r, "remote screen opened")
	defer s.audit(ss, r, "remote screen closed")
	_ = conn.SetDeadline(time.Time{})
	proto := ""
	for _, p := range strings.Split(r.Header.Get("Sec-WebSocket-Protocol"), ",") {
		if strings.TrimSpace(p) == "binary" {
			proto = "Sec-WebSocket-Protocol: binary\r\n"
		}
	}
	fmt.Fprintf(conn, "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: %s\r\n%s\r\n", wsAccept(r.Header.Get("Sec-WebSocket-Key")), proto)

	var wmu sync.Mutex
	send := func(op byte, p []byte) error {
		wmu.Lock()
		defer wmu.Unlock()
		return wsWriteFrame(conn, op, p)
	}
	done := make(chan struct{}, 2)
	go func() { // screen -> browser
		b := make([]byte, 32<<10)
		for {
			n, err := backend.Read(b)
			if n > 0 && send(2, b[:n]) != nil {
				break
			}
			if err != nil {
				break
			}
		}
		done <- struct{}{}
	}()
	go func() { // browser -> screen
		relayClientFrames(buf.Reader, send, backend)
		done <- struct{}{}
	}()
	<-done
	_ = send(8, nil)
}

// relayClientFrames copies the payload of the browser's data frames to dst, answering pings and
// stopping at a close frame or any error.
func relayClientFrames(r *bufio.Reader, send func(op byte, p []byte) error, dst io.Writer) {
	var msg []byte
	for {
		op, fin, p, err := wsReadFrame(r)
		if err != nil {
			return
		}
		switch op {
		case 8:
			return
		case 9:
			_ = send(10, p)
			continue
		case 10:
			continue
		case 0:
			msg = append(msg, p...)
		case 1, 2:
			msg = p
		}
		if len(msg) > wsMaxFrame {
			return
		}
		if !fin {
			continue
		}
		if _, err := dst.Write(msg); err != nil {
			return
		}
		msg = nil
	}
}
