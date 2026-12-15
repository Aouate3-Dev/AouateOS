package main

import (
	"bufio"
	"crypto/sha1"
	"encoding/base64"
	"encoding/binary"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"os"
	"os/exec"
	"strings"
	"sync"
	"sync/atomic"
	"syscall"
	"time"
	"unsafe"
)

// Web terminal. Off by default. When on, a signed-in panel user can open a
// terminal that starts the system's own login prompt, so the Linux account's
// password is still needed: the panel session alone never gives a shell.

var (
	termFlagPath = "/etc/aouateos/terminal-enabled"
	termCommand  = []string{"/bin/login"}
	termMax      = int32(3)
	termActive   atomic.Int32
)

// containerShellCommand opens a shell inside a running container: bash when the
// image has it, plain sh otherwise.
func containerShellCommand(name string) []string {
	return []string{"podman", "exec", "-it", "-e", "TERM=xterm-256color", name,
		"sh", "-c", "command -v bash >/dev/null 2>&1 && exec bash || exec sh"}
}

const wsGUID = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"

func wsAccept(key string) string {
	h := sha1.Sum([]byte(key + wsGUID))
	return base64.StdEncoding.EncodeToString(h[:])
}

const wsMaxFrame = 1 << 20

// wsReadFrame reads one client frame (clients must mask).
func wsReadFrame(r *bufio.Reader) (op byte, fin bool, payload []byte, err error) {
	var h [2]byte
	if _, err = io.ReadFull(r, h[:]); err != nil {
		return
	}
	fin = h[0]&0x80 != 0
	op = h[0] & 0x0f
	if h[1]&0x80 == 0 {
		return 0, false, nil, errors.New("unmasked client frame")
	}
	n := uint64(h[1] & 0x7f)
	switch n {
	case 126:
		var b [2]byte
		if _, err = io.ReadFull(r, b[:]); err != nil {
			return
		}
		n = uint64(binary.BigEndian.Uint16(b[:]))
	case 127:
		var b [8]byte
		if _, err = io.ReadFull(r, b[:]); err != nil {
			return
		}
		n = binary.BigEndian.Uint64(b[:])
	}
	if n > wsMaxFrame {
		return 0, false, nil, errors.New("frame too large")
	}
	var mask [4]byte
	if _, err = io.ReadFull(r, mask[:]); err != nil {
		return
	}
	payload = make([]byte, n)
	if _, err = io.ReadFull(r, payload); err != nil {
		return
	}
	for i := range payload {
		payload[i] ^= mask[i%4]
	}
	return
}

// wsWriteFrame writes one unmasked server frame.
func wsWriteFrame(w io.Writer, op byte, payload []byte) error {
	hdr := []byte{0x80 | op}
	switch n := len(payload); {
	case n < 126:
		hdr = append(hdr, byte(n))
	case n <= 0xffff:
		hdr = append(hdr, 126, byte(n>>8), byte(n))
	default:
		hdr = append(hdr, 127)
		hdr = binary.BigEndian.AppendUint64(hdr, uint64(n))
	}
	_, err := w.Write(append(hdr, payload...))
	return err
}

func ioctl(fd uintptr, req uintptr, arg unsafe.Pointer) error {
	if _, _, e := syscall.Syscall(syscall.SYS_IOCTL, fd, req, uintptr(arg)); e != 0 {
		return e
	}
	return nil
}

func openPTY() (master, slave *os.File, err error) {
	master, err = os.OpenFile("/dev/ptmx", os.O_RDWR, 0)
	if err != nil {
		return nil, nil, err
	}
	var unlock int32
	var n uint32
	if err = ioctl(master.Fd(), syscall.TIOCSPTLCK, unsafe.Pointer(&unlock)); err == nil {
		err = ioctl(master.Fd(), syscall.TIOCGPTN, unsafe.Pointer(&n))
	}
	if err != nil {
		master.Close()
		return nil, nil, err
	}
	slave, err = os.OpenFile(fmt.Sprintf("/dev/pts/%d", n), os.O_RDWR|syscall.O_NOCTTY, 0)
	if err != nil {
		master.Close()
		return nil, nil, err
	}
	return master, slave, nil
}

func setWinsize(f *os.File, cols, rows uint16) {
	ws := struct{ Row, Col, X, Y uint16 }{rows, cols, 0, 0}
	_ = ioctl(f.Fd(), syscall.TIOCSWINSZ, unsafe.Pointer(&ws))
}

func terminalEnabled() bool {
	_, err := os.Stat(termFlagPath)
	return err == nil
}

func (s *Server) handleTerminalStatus(w http.ResponseWriter, r *http.Request, ss *session) {
	_, err := os.Stat("/usr/share/javascript/xterm")
	writeJSON(w, 200, map[string]any{"enabled": terminalEnabled(), "sessions": termActive.Load(), "library": err == nil || os.Getenv("AOUATEOS_TEST") != ""})
}

func (s *Server) handleTerminalSet(w http.ResponseWriter, r *http.Request, ss *session) {
	var in struct{ Enabled bool }
	if !readJSON(w, r, &in) {
		return
	}
	s.audit(ss, r, fmt.Sprintf("web terminal enabled=%v", in.Enabled))
	if in.Enabled {
		if err := os.MkdirAll("/etc/aouateos", 0o755); err != nil {
			fail(w, 500, err.Error())
			return
		}
		if err := os.WriteFile(termFlagPath, []byte("on\n"), 0o644); err != nil {
			fail(w, 500, err.Error())
			return
		}
	} else if err := os.Remove(termFlagPath); err != nil && !os.IsNotExist(err) {
		fail(w, 500, err.Error())
		return
	}
	writeJSON(w, 200, map[string]bool{"ok": true})
}

// handleTerminalWS upgrades to a WebSocket and bridges it to a login on a new pty.
// Binary frames are terminal bytes; a text frame {"cols":N,"rows":M} resizes.
func (s *Server) handleTerminalWS(w http.ResponseWriter, r *http.Request, ss *session) {
	if !strings.EqualFold(r.Header.Get("Upgrade"), "websocket") || r.Header.Get("Sec-WebSocket-Key") == "" || r.Header.Get("Sec-WebSocket-Version") != "13" {
		fail(w, 400, "this address is for the terminal page")
		return
	}
	// Browsers always send Origin on WebSocket handshakes; require this site.
	o, err := url.Parse(r.Header.Get("Origin"))
	if r.Header.Get("Origin") == "" || err != nil || o.Host != r.Host {
		fail(w, 403, "bad origin")
		return
	}
	if !terminalEnabled() {
		fail(w, 403, "the web terminal is turned off")
		return
	}
	// ?container=NAME opens a shell inside that container instead of the host login.
	// It needs the same switch as the host terminal and is written to the audit log.
	argv, what := termCommand, "web terminal"
	if c := r.URL.Query().Get("container"); c != "" {
		if !nameRe.MatchString(c) {
			fail(w, 400, "bad container name")
			return
		}
		if _, err := s.cmd(10*time.Second, "podman", "container", "exists", c); err != nil {
			fail(w, 404, "there is no container with that name")
			return
		}
		argv, what = containerShellCommand(c), "container shell "+c
	}
	if termActive.Add(1) > termMax {
		termActive.Add(-1)
		fail(w, 429, "too many open terminals")
		return
	}
	defer termActive.Add(-1)
	master, slave, err := openPTY()
	if err != nil {
		fail(w, 500, "couldn't open a terminal: "+err.Error())
		return
	}
	defer master.Close()
	cmd := exec.Command(argv[0], argv[1:]...)
	cmd.Stdin, cmd.Stdout, cmd.Stderr = slave, slave, slave
	cmd.Env = []string{"TERM=xterm-256color", "LANG=C.UTF-8", "PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"}
	cmd.SysProcAttr = &syscall.SysProcAttr{Setsid: true, Setctty: true, Ctty: 0}
	if err := cmd.Start(); err != nil {
		slave.Close()
		fail(w, 500, "couldn't start the login prompt: "+err.Error())
		return
	}
	slave.Close()
	hj, ok := w.(http.Hijacker)
	if !ok {
		_ = cmd.Process.Kill()
		_ = cmd.Wait()
		fail(w, 500, "terminal not supported here")
		return
	}
	conn, buf, err := hj.Hijack()
	if err != nil {
		_ = cmd.Process.Kill()
		_ = cmd.Wait()
		return
	}
	defer conn.Close()
	s.audit(ss, r, what+" opened")
	_ = conn.SetDeadline(time.Time{})
	fmt.Fprintf(conn, "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: %s\r\n\r\n", wsAccept(r.Header.Get("Sec-WebSocket-Key")))

	var wmu sync.Mutex
	send := func(op byte, p []byte) error {
		wmu.Lock()
		defer wmu.Unlock()
		return wsWriteFrame(conn, op, p)
	}
	exited := make(chan struct{})
	go func() { // pty -> browser
		defer close(exited)
		b := make([]byte, 16<<10)
		for {
			n, err := master.Read(b)
			if n > 0 {
				if send(2, b[:n]) != nil {
					return
				}
			}
			if err != nil {
				return
			}
		}
	}()
	go func() { // browser -> pty
		var msg []byte
		var msgOp byte
		for {
			op, fin, p, err := wsReadFrame(buf.Reader)
			if err != nil {
				break
			}
			switch op {
			case 8:
				_ = send(8, nil)
				goto done
			case 9:
				_ = send(10, p)
				continue
			case 10:
				continue
			case 1, 2:
				msgOp, msg = op, p
			case 0:
				msg = append(msg, p...)
				if len(msg) > wsMaxFrame {
					goto done
				}
			}
			if !fin {
				continue
			}
			if msgOp == 2 {
				if _, err := master.Write(msg); err != nil {
					goto done
				}
			} else {
				var rs struct{ Cols, Rows uint16 }
				if json.Unmarshal(msg, &rs) == nil && rs.Cols > 0 && rs.Rows > 0 && rs.Cols < 1000 && rs.Rows < 1000 {
					setWinsize(master, rs.Cols, rs.Rows)
				}
			}
		}
	done:
		_ = syscall.Kill(-cmd.Process.Pid, syscall.SIGHUP)
		_ = conn.Close()
	}()
	<-exited
	_ = send(8, nil)
	_ = syscall.Kill(-cmd.Process.Pid, syscall.SIGHUP)
	waited := make(chan struct{})
	go func() { _ = cmd.Wait(); close(waited) }()
	select {
	case <-waited:
	case <-time.After(3 * time.Second):
		_ = syscall.Kill(-cmd.Process.Pid, syscall.SIGKILL)
		<-waited
	}
}
