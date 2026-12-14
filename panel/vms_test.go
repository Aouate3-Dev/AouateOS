package main

import (
	"bufio"
	"context"
	"encoding/xml"
	"errors"
	"io"
	"net"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

func TestVMSpecValidation(t *testing.T) {
	ok := vmSpec{Name: "web-1", OS: "linux", CPUs: 2, MemoryMB: 2048, DiskGB: 20, Network: "bridge"}
	if err := ok.validate(); err != nil {
		t.Fatalf("good spec refused: %v", err)
	}
	bad := map[string]func(*vmSpec){
		"name injection": func(v *vmSpec) { v.Name = "a'/><x" },
		"name dash":      func(v *vmSpec) { v.Name = "-x" },
		"os":             func(v *vmSpec) { v.OS = "bsd" },
		"cpus zero":      func(v *vmSpec) { v.CPUs = 0 },
		"cpus huge":      func(v *vmSpec) { v.CPUs = 4096 },
		"memory tiny":    func(v *vmSpec) { v.MemoryMB = 10 },
		"disk zero":      func(v *vmSpec) { v.DiskGB = 0 },
		"network":        func(v *vmSpec) { v.Network = "host" },
		"iso path":       func(v *vmSpec) { v.ISO = "../../etc/passwd.iso" },
		"iso ext":        func(v *vmSpec) { v.ISO = "notes.txt" },
	}
	for name, mut := range bad {
		v := ok
		mut(&v)
		if err := v.validate(); err == nil {
			t.Errorf("%s: should be refused", name)
		}
	}
}

func TestDomainXML(t *testing.T) {
	lin, err := domainXML(vmSpec{Name: "deb", OS: "linux", CPUs: 2, MemoryMB: 2048, DiskGB: 20, ISO: "debian-13.iso", Network: "bridge"}, "/img", "/isos")
	if err != nil {
		t.Fatal(err)
	}
	win, err := domainXML(vmSpec{Name: "win11", OS: "windows", CPUs: 4, MemoryMB: 8192, DiskGB: 80, Network: "nat"}, "/img", "/isos")
	if err != nil {
		t.Fatal(err)
	}
	for name, x := range map[string]string{"linux": lin, "windows": win} {
		var v struct {
			Name string `xml:"name"`
		}
		if err := xml.Unmarshal([]byte(x), &v); err != nil || v.Name == "" {
			t.Errorf("%s XML isn't well-formed: %v", name, err)
		}
		if !strings.Contains(x, "websocket='-1'") || !strings.Contains(x, "listen='127.0.0.1'") {
			t.Errorf("%s: console must be a localhost websocket", name)
		}
	}
	wantLin := []string{"<source file='/img/deb.qcow2'/>", "bus='virtio'", "<source file='/isos/debian-13.iso'/>", "network='host-bridge'", "model type='virtio'"}
	for _, w := range wantLin {
		if !strings.Contains(lin, w) {
			t.Errorf("linux XML missing %q", w)
		}
	}
	for _, no := range []string{"secure-boot", "<tpm", "hyperv"} {
		if strings.Contains(lin, no) {
			t.Errorf("linux XML shouldn't have %q", no)
		}
	}
	wantWin := []string{"secure-boot", "<tpm model='tpm-crb'>", "bus='sata'", "network='default'", "e1000e", "offset='localtime'"}
	for _, w := range wantWin {
		if !strings.Contains(win, w) {
			t.Errorf("windows XML missing %q", w)
		}
	}
	if strings.Contains(win, "device='cdrom'") {
		t.Error("no ISO chosen, so no cdrom")
	}
}

func TestISOHelpers(t *testing.T) {
	for url, want := range map[string]string{
		"https://example.org/pub/debian-13.0.0-amd64-netinst.iso": "debian-13.0.0-amd64-netinst.iso",
		"https://example.org/a/b/ubuntu.img?x=1":                  "ubuntu.img",
	} {
		if got, err := isoNameFromURL(url); err != nil || got != want {
			t.Errorf("%s: got %q, %v", url, got, err)
		}
	}
	for _, url := range []string{"http://example.org/x.iso", "https://user:pw@example.org/x.iso", "https://example.org/x.sh", "https://example.org/", "ftp://example.org/x.iso", "https://example.org/.hidden.iso", "javascript:alert(1)"} {
		if _, err := isoNameFromURL(url); err == nil {
			t.Errorf("%s should be refused", url)
		}
	}
}

func TestParseVNCPort(t *testing.T) {
	run := `<domain><devices><graphics type='vnc' port='5900' autoport='yes' websocket='5700' listen='127.0.0.1'/></devices></domain>`
	if p, err := parseVNCWebSocketPort(run); err != nil || p != 5700 {
		t.Errorf("running VM: %d %v", p, err)
	}
	off := `<domain><devices><graphics type='vnc' port='-1' autoport='yes' websocket='-1'/></devices></domain>`
	if _, err := parseVNCWebSocketPort(off); err == nil {
		t.Error("a stopped VM has no console port")
	}
	if _, err := parseVNCWebSocketPort(`<domain><devices><graphics type='spice' port='5901'/></devices></domain>`); err == nil {
		t.Error("spice-only VM should have no VNC console")
	}
}

func TestVMCreateAPI(t *testing.T) {
	s, calls := testServer(t)
	s.cfg.ISODir, s.cfg.ImageDir = t.TempDir(), t.TempDir()
	if err := os.WriteFile(filepath.Join(s.cfg.ISODir, "debian.iso"), []byte("x"), 0o644); err != nil {
		t.Fatal(err)
	}
	base := s.run
	s.run = func(ctx context.Context, stdin, name string, args ...string) (string, error) {
		if name == "virsh" && len(args) > 2 && args[2] == "dominfo" {
			return "", errors.New("Domain not found")
		}
		return base(ctx, stdin, name, args...)
	}
	h := s.routes()
	c, tok := login(t, h)
	hdr := map[string]string{"X-CSRF-Token": tok, "Origin": "https://panel.test"}
	good := `{"name":"web","os":"linux","cpus":2,"memoryMB":2048,"diskGB":20,"iso":"debian.iso","network":"bridge","start":true}`
	if w := do(h, "POST", "/api/vms/create", good, hdr, c); w.Code != 200 {
		t.Fatalf("create: %d %s", w.Code, w.Body)
	}
	joined := strings.Join(*calls, "\n")
	for _, want := range []string{"qemu-img create -f qcow2 " + filepath.Join(s.cfg.ImageDir, "web.qcow2") + " 20G", "virsh -c qemu:///system define ", "virsh -c qemu:///system start web"} {
		if !strings.Contains(joined, want) {
			t.Errorf("expected call %q in:\n%s", want, joined)
		}
	}
	for name, body := range map[string]string{
		"missing iso": `{"name":"b","os":"linux","cpus":1,"memoryMB":512,"diskGB":5,"iso":"nope.iso","network":"nat"}`,
		"bad name":    `{"name":"x;rm","os":"linux","cpus":1,"memoryMB":512,"diskGB":5,"network":"nat"}`,
		"too big":     `{"name":"b","os":"linux","cpus":1,"memoryMB":512,"diskGB":999999,"network":"nat"}`,
	} {
		if w := do(h, "POST", "/api/vms/create", body, hdr, c); w.Code != 400 {
			t.Errorf("%s: want 400, got %d %s", name, w.Code, w.Body)
		}
	}
	if w := do(h, "GET", "/api/vms/isos", "", nil, c); w.Code != 200 || !strings.Contains(w.Body.String(), "debian.iso") {
		t.Errorf("iso list: %d %s", w.Code, w.Body)
	}
	if w := do(h, "POST", "/api/vms/isos", `{"action":"download","url":"http://x.example/a.iso"}`, hdr, c); w.Code != 400 {
		t.Errorf("http download should be refused: %d", w.Code)
	}
	if w := do(h, "POST", "/api/vms/isos", `{"action":"delete","name":"../x.iso"}`, hdr, c); w.Code != 400 {
		t.Errorf("iso traversal: %d", w.Code)
	}
}

func TestVMConsoleTunnel(t *testing.T) {
	// A pretend QEMU websocket: records the handshake, answers 101, echoes bytes.
	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer ln.Close()
	port := ln.Addr().(*net.TCPAddr).Port
	got := make(chan string, 1)
	go func() {
		c, err := ln.Accept()
		if err != nil {
			return
		}
		defer c.Close()
		br := bufio.NewReader(c)
		var req strings.Builder
		for {
			l, err := br.ReadString('\n')
			if err != nil {
				return
			}
			if l == "\r\n" {
				break
			}
			req.WriteString(l)
		}
		got <- req.String()
		_, _ = c.Write([]byte("HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n\r\n"))
		_, _ = io.Copy(c, br)
	}()

	s, _ := testServer(t)
	s.vncPort = func(name string) (int, error) {
		if name != "web" {
			return 0, errors.New("no such virtual machine")
		}
		return port, nil
	}
	srv := httptest.NewServer(s.routes())
	defer srv.Close()
	host := strings.TrimPrefix(srv.URL, "http://")
	c, _ := login(t, s.routes())

	handshake := func(path, origin, cookie string) string {
		conn, err := net.Dial("tcp", host)
		if err != nil {
			t.Fatal(err)
		}
		defer conn.Close()
		_ = conn.SetDeadline(time.Now().Add(5 * time.Second))
		req := "GET " + path + " HTTP/1.1\r\nHost: " + host + "\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\nSec-WebSocket-Version: 13\r\n"
		if origin != "" {
			req += "Origin: " + origin + "\r\n"
		}
		if cookie != "" {
			req += "Cookie: " + cookie + "\r\n"
		}
		_, _ = conn.Write([]byte(req + "\r\n"))
		line, _ := bufio.NewReader(conn).ReadString('\n')
		return line
	}
	cookie := cookieName + "=" + c.Value
	if l := handshake("/api/vms/console/web", "http://"+host, ""); !strings.Contains(l, "401") {
		t.Errorf("no session should be 401, got %q", l)
	}
	if l := handshake("/api/vms/console/web", "http://evil.example", cookie); !strings.Contains(l, "403") {
		t.Errorf("foreign origin should be 403, got %q", l)
	}
	if l := handshake("/api/vms/console/web", "", cookie); !strings.Contains(l, "403") {
		t.Errorf("missing origin should be 403, got %q", l)
	}
	if l := handshake("/api/vms/console/other", "http://"+host, cookie); !strings.Contains(l, "409") {
		t.Errorf("unknown VM should be 409, got %q", l)
	}
	if l := handshake("/api/vms/console/a;b", "http://"+host, cookie); strings.Contains(l, "101") {
		t.Errorf("bad VM name must not tunnel, got %q", l)
	}

	// The real thing: handshake through, then bytes both ways.
	conn, err := net.Dial("tcp", host)
	if err != nil {
		t.Fatal(err)
	}
	defer conn.Close()
	_ = conn.SetDeadline(time.Now().Add(5 * time.Second))
	_, _ = conn.Write([]byte("GET /api/vms/console/web HTTP/1.1\r\nHost: " + host + "\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\nSec-WebSocket-Version: 13\r\nOrigin: http://" + host + "\r\nCookie: " + cookie + "\r\n\r\n"))
	br := bufio.NewReader(conn)
	status, _ := br.ReadString('\n')
	if !strings.Contains(status, "101") {
		t.Fatalf("handshake: %q", status)
	}
	for {
		l, err := br.ReadString('\n')
		if err != nil || l == "\r\n" {
			break
		}
	}
	_, _ = conn.Write([]byte("hello"))
	buf := make([]byte, 5)
	if _, err := io.ReadFull(br, buf); err != nil || string(buf) != "hello" {
		t.Fatalf("echo through the tunnel: %q %v", buf, err)
	}
	select {
	case hs := <-got:
		if !strings.HasPrefix(hs, "GET / HTTP/1.1") {
			t.Errorf("backend should get GET /, got %q", hs)
		}
		if strings.Contains(strings.ToLower(hs), "cookie") || strings.Contains(strings.ToLower(hs), "origin") {
			t.Errorf("session cookie or origin leaked to the VM console: %q", hs)
		}
		if !strings.Contains(hs, "Upgrade: websocket") {
			t.Errorf("upgrade header lost: %q", hs)
		}
	case <-time.After(2 * time.Second):
		t.Error("backend never saw the handshake")
	}
}

func TestProxyAPI(t *testing.T) {
	s, calls := testServer(t)
	h := s.routes()
	c, tok := login(t, h)
	hdr := map[string]string{"X-CSRF-Token": tok, "Origin": "https://panel.test"}
	*calls = nil
	for name, body := range map[string]string{
		"upper":       `{"action":"add","name":"Plex","target":"127.0.0.1:32400"}`,
		"reserved":    `{"action":"add","name":"panel","target":"127.0.0.1:32400"}`,
		"inject name": `{"action":"add","name":"a b","target":"127.0.0.1:1"}`,
		"inject tgt":  `{"action":"add","name":"x","target":"127.0.0.1:80 {\nrespond 1}"}`,
		"no port":     `{"action":"add","name":"x","target":"host"}`,
		"path in tgt": `{"action":"add","name":"x","target":"host:80/evil"}`,
		"remove bad":  `{"action":"remove","name":"../x"}`,
		"unknown":     `{"action":"explode"}`,
		"pub bad dom": `{"action":"public","domain":"x.com;rm -rf","email":"a@b.com"}`,
		"pub no dom":  `{"action":"public","domain":"nodots","email":"a@b.com"}`,
		"pub bad em":  `{"action":"public","domain":"home.example.com","email":"nope"}`,
	} {
		if w := do(h, "POST", "/api/proxy", body, hdr, c); w.Code != 400 {
			t.Errorf("%s: want 400, got %d", name, w.Code)
		}
	}
	if len(*calls) != 0 {
		t.Errorf("rejected request ran a command: %v", *calls)
	}
	if w := do(h, "POST", "/api/proxy", `{"action":"add","name":"plex","target":"https://nas.lan:8443"}`, hdr, c); w.Code != 200 {
		t.Errorf("good add: %d %s", w.Code, w.Body)
	}
	if got := strings.Join(*calls, "\n"); !strings.Contains(got, "aouateos-proxy add plex https://nas.lan:8443") {
		t.Errorf("expected add call, got %s", got)
	}
	*calls = nil
	if w := do(h, "POST", "/api/proxy", `{"action":"public","domain":"home.example.com","email":"me@example.com"}`, hdr, c); w.Code != 200 {
		t.Errorf("good public: %d %s", w.Code, w.Body)
	}
	if got := strings.Join(*calls, "\n"); !strings.Contains(got, "aouateos-proxy public home.example.com me@example.com") {
		t.Errorf("expected public call, got %s", got)
	}
	rs := parseProxyRoutes("plex|127.0.0.1:32400|https://plex.box.lan/\nbad name|x|y\n")
	if len(rs) != 1 || rs[0].Name != "plex" {
		t.Errorf("parse: %+v", rs)
	}
	if w := do(h, "GET", "/api/proxy/ca", "", nil, c); w.Code != 404 {
		t.Errorf("missing CA should be 404, got %d", w.Code)
	}
}
