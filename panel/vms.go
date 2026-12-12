package main

import (
	"bytes"
	"encoding/xml"
	"errors"
	"io"
	"net"
	"net/http"
	"net/url"
	"os"
	"path"
	"path/filepath"
	"regexp"
	"sort"
	"strconv"
	"strings"
	"text/template"
	"time"
)

// Creating VMs, an ISO library and a browser console. VMs are plain libvirt
// domains, so virt-manager and virsh keep working on them too.

const (
	defaultISODir   = "/srv/isos"
	defaultImageDir = "/var/lib/libvirt/images"
	virshURI        = "qemu:///system"
)

var isoNameRe = regexp.MustCompile(`^[A-Za-z0-9][A-Za-z0-9._ -]{0,100}\.(iso|img)$`)

type vmSpec struct {
	Name     string
	OS       string // linux | windows
	CPUs     int
	MemoryMB int
	DiskGB   int
	ISO      string // file name in the ISO folder, or ""
	Network  string // bridge | nat
	Start    bool
}

// validate checks every field; the XML template only ever sees validated values.
func (v *vmSpec) validate() error {
	switch {
	case !nameRe.MatchString(v.Name):
		return errors.New("name: letters, digits, dot, dash and underscore only (64 characters at most)")
	case v.OS != "linux" && v.OS != "windows":
		return errors.New("operating system must be linux or windows")
	case v.CPUs < 1 || v.CPUs > 128:
		return errors.New("virtual CPUs must be between 1 and 128")
	case v.MemoryMB < 256 || v.MemoryMB > 1<<20:
		return errors.New("memory must be between 256 MB and 1 TB")
	case v.DiskGB < 1 || v.DiskGB > 16384:
		return errors.New("disk size must be between 1 and 16384 GB")
	case v.Network != "bridge" && v.Network != "nat":
		return errors.New("network must be bridge or nat")
	case v.ISO != "" && !isoNameRe.MatchString(v.ISO):
		return errors.New("bad install disc name")
	}
	return nil
}

var domainTmpl = template.Must(template.New("dom").Parse(`<domain type='kvm'>
  <name>{{.Name}}</name>
  <memory unit='MiB'>{{.MemoryMB}}</memory>
  <vcpu placement='static'>{{.CPUs}}</vcpu>
  <os firmware='efi'>
    <type arch='x86_64' machine='q35'>hvm</type>
{{- if .Windows}}
    <firmware>
      <feature enabled='yes' name='enrolled-keys'/>
      <feature enabled='yes' name='secure-boot'/>
    </firmware>
{{- end}}
    <boot dev='hd'/>
    <boot dev='cdrom'/>
  </os>
  <features>
    <acpi/>
    <apic/>
{{- if .Windows}}
    <hyperv mode='custom'>
      <relaxed state='on'/>
      <vapic state='on'/>
      <spinlocks state='on' retries='8191'/>
    </hyperv>
{{- end}}
    <vmport state='off'/>
    <smm state='on'/>
  </features>
  <cpu mode='host-passthrough' check='none'/>
  <clock offset='{{if .Windows}}localtime{{else}}utc{{end}}'>
    <timer name='rtc' tickpolicy='catchup'/>
    <timer name='pit' tickpolicy='delay'/>
    <timer name='hpet' present='no'/>
{{- if .Windows}}
    <timer name='hypervclock' present='yes'/>
{{- end}}
  </clock>
  <on_poweroff>destroy</on_poweroff>
  <on_reboot>restart</on_reboot>
  <on_crash>destroy</on_crash>
  <pm>
    <suspend-to-mem enabled='no'/>
    <suspend-to-disk enabled='no'/>
  </pm>
  <devices>
    <emulator>/usr/bin/qemu-system-x86_64</emulator>
    <disk type='file' device='disk'>
      <driver name='qemu' type='qcow2' discard='unmap'/>
      <source file='{{.DiskPath}}'/>
      <target dev='{{if .Windows}}sda{{else}}vda{{end}}' bus='{{if .Windows}}sata{{else}}virtio{{end}}'/>
    </disk>
{{- if .ISOPath}}
    <disk type='file' device='cdrom'>
      <driver name='qemu' type='raw'/>
      <source file='{{.ISOPath}}'/>
      <target dev='sdc' bus='sata'/>
      <readonly/>
    </disk>
{{- end}}
    <controller type='usb' model='qemu-xhci'/>
    <interface type='network'>
      <source network='{{if eq .Network "bridge"}}host-bridge{{else}}default{{end}}'/>
      <model type='{{if .Windows}}e1000e{{else}}virtio{{end}}'/>
    </interface>
    <input type='tablet' bus='usb'/>
    <graphics type='vnc' port='-1' autoport='yes' websocket='-1' listen='127.0.0.1'>
      <listen type='address' address='127.0.0.1'/>
    </graphics>
    <video>
      <model type='{{if .Windows}}vga{{else}}virtio{{end}}'/>
    </video>
    <channel type='unix'>
      <target type='virtio' name='org.qemu.guest_agent.0'/>
    </channel>
{{- if .Windows}}
    <tpm model='tpm-crb'>
      <backend type='emulator' version='2.0'/>
    </tpm>
{{- end}}
    <rng model='virtio'>
      <backend model='random'>/dev/urandom</backend>
    </rng>
    <memballoon model='virtio'/>
  </devices>
</domain>
`))

// domainXML renders the libvirt definition for a validated spec.
func domainXML(v vmSpec, imageDir, isoDir string) (string, error) {
	if err := v.validate(); err != nil {
		return "", err
	}
	data := struct {
		vmSpec
		Windows  bool
		DiskPath string
		ISOPath  string
	}{vmSpec: v, Windows: v.OS == "windows", DiskPath: filepath.Join(imageDir, v.Name+".qcow2")}
	if v.ISO != "" {
		data.ISOPath = filepath.Join(isoDir, v.ISO)
	}
	var b bytes.Buffer
	if err := domainTmpl.Execute(&b, data); err != nil {
		return "", err
	}
	return b.String(), nil
}

func (s *Server) virsh(timeout time.Duration, args ...string) (string, error) {
	return s.cmd(timeout, "virsh", append([]string{"-c", virshURI}, args...)...)
}

func (s *Server) handleVMCreate(w http.ResponseWriter, r *http.Request, ss *session) {
	var in struct {
		Name     string
		OS       string
		CPUs     int
		MemoryMB int
		DiskGB   int
		ISO      string
		Network  string
		Start    bool
	}
	if !readJSON(w, r, &in) {
		return
	}
	spec := vmSpec{Name: in.Name, OS: in.OS, CPUs: in.CPUs, MemoryMB: in.MemoryMB, DiskGB: in.DiskGB, ISO: in.ISO, Network: in.Network, Start: in.Start}
	if err := spec.validate(); err != nil {
		fail(w, 400, err.Error())
		return
	}
	if spec.ISO != "" {
		if st, err := os.Stat(filepath.Join(s.cfg.ISODir, spec.ISO)); err != nil || !st.Mode().IsRegular() {
			fail(w, 400, "that install disc isn't in the ISO folder")
			return
		}
	}
	if _, err := s.virsh(10*time.Second, "dominfo", spec.Name); err == nil {
		fail(w, 409, "a virtual machine with that name already exists")
		return
	}
	disk := filepath.Join(s.cfg.ImageDir, spec.Name+".qcow2")
	if _, err := os.Stat(disk); err == nil {
		fail(w, 409, "a disk named "+spec.Name+".qcow2 already exists")
		return
	}
	xmlDef, err := domainXML(spec, s.cfg.ImageDir, s.cfg.ISODir)
	if err != nil {
		fail(w, 400, err.Error())
		return
	}
	s.audit(ss, r, "vm create "+spec.Name)
	if _, err := s.cmd(60*time.Second, "qemu-img", "create", "-f", "qcow2", disk, strconv.Itoa(spec.DiskGB)+"G"); err != nil {
		fail(w, 500, "couldn't create the disk: "+err.Error())
		return
	}
	// virsh reads the definition from a file; keep it private to root.
	f, err := os.CreateTemp("", "aouateos-vm-*.xml")
	if err != nil {
		fail(w, 500, err.Error())
		return
	}
	defer os.Remove(f.Name())
	if _, err := f.WriteString(xmlDef); err != nil {
		f.Close()
		fail(w, 500, err.Error())
		return
	}
	f.Close()
	if _, err := s.virsh(30*time.Second, "define", f.Name()); err != nil {
		_ = os.Remove(disk)
		fail(w, 500, "libvirt refused the definition: "+err.Error())
		return
	}
	if spec.Start {
		if _, err := s.virsh(60*time.Second, "start", spec.Name); err != nil {
			writeJSON(w, 200, map[string]any{"ok": true, "warning": "Created, but it didn't start: " + err.Error()})
			return
		}
	}
	writeJSON(w, 200, map[string]any{"ok": true})
}

func (s *Server) handleVMDelete(w http.ResponseWriter, r *http.Request, ss *session) {
	var in struct {
		Name       string
		DeleteDisk bool
	}
	if !readJSON(w, r, &in) {
		return
	}
	if !nameRe.MatchString(in.Name) {
		fail(w, 400, "bad VM name")
		return
	}
	state, err := s.virsh(10*time.Second, "domstate", in.Name)
	if err != nil {
		fail(w, 404, "no such virtual machine")
		return
	}
	if !strings.Contains(state, "shut off") {
		fail(w, 409, "shut the VM down first")
		return
	}
	s.audit(ss, r, "vm delete "+in.Name)
	if _, err := s.virsh(30*time.Second, "undefine", in.Name, "--nvram", "--tpm", "--managed-save", "--snapshots-metadata"); err != nil {
		// Older libvirt may not know --tpm; retry the basics.
		if _, err2 := s.virsh(30*time.Second, "undefine", in.Name, "--nvram", "--managed-save", "--snapshots-metadata"); err2 != nil {
			fail(w, 500, err2.Error())
			return
		}
	}
	if in.DeleteDisk {
		// Only the disk this panel created for it, never an arbitrary path.
		_ = os.Remove(filepath.Join(s.cfg.ImageDir, in.Name+".qcow2"))
	}
	writeJSON(w, 200, map[string]bool{"ok": true})
}

// ---- ISO library ----

type isoFile struct {
	Name string `json:"name"`
	Size int64  `json:"size"`
}

func (s *Server) listISOs() []isoFile {
	res := []isoFile{}
	ents, err := os.ReadDir(s.cfg.ISODir)
	if err != nil {
		return res
	}
	for _, e := range ents {
		if !isoNameRe.MatchString(e.Name()) {
			continue
		}
		st, err := os.Stat(filepath.Join(s.cfg.ISODir, e.Name()))
		if err != nil || !st.Mode().IsRegular() {
			continue
		}
		res = append(res, isoFile{Name: e.Name(), Size: st.Size()})
	}
	sort.Slice(res, func(i, j int) bool { return strings.ToLower(res[i].Name) < strings.ToLower(res[j].Name) })
	return res
}

func (s *Server) handleISOs(w http.ResponseWriter, r *http.Request, ss *session) {
	writeJSON(w, 200, map[string]any{"dir": s.cfg.ISODir, "isos": s.listISOs()})
}

// isoNameFromURL picks a safe file name from the last part of a download URL.
func isoNameFromURL(raw string) (string, error) {
	u, err := url.Parse(raw)
	if err != nil || u.Scheme != "https" || u.Host == "" || u.User != nil {
		return "", errors.New("use a full https:// link")
	}
	name := path.Base(u.Path)
	if !isoNameRe.MatchString(name) {
		return "", errors.New("the link must end in a .iso or .img file name (letters, digits, dot, dash)")
	}
	return name, nil
}

func (s *Server) handleISOAction(w http.ResponseWriter, r *http.Request, ss *session) {
	var in struct{ Action, Name, URL string }
	if !readJSON(w, r, &in) {
		return
	}
	switch in.Action {
	case "delete":
		if !isoNameRe.MatchString(in.Name) {
			fail(w, 400, "bad file name")
			return
		}
		s.audit(ss, r, "iso delete "+in.Name)
		if err := os.Remove(filepath.Join(s.cfg.ISODir, in.Name)); err != nil {
			fail(w, 500, "couldn't delete it")
			return
		}
		writeJSON(w, 200, map[string]bool{"ok": true})
	case "download":
		name, err := isoNameFromURL(in.URL)
		if err != nil {
			fail(w, 400, err.Error())
			return
		}
		dest := filepath.Join(s.cfg.ISODir, name)
		if _, err := os.Stat(dest); err == nil {
			fail(w, 409, name+" is already in the ISO folder")
			return
		}
		if _, err := s.cmd(10*time.Second, "install", "-d", "-m", "2775", "-g", "libvirt", s.cfg.ISODir); err != nil {
			fail(w, 500, "couldn't prepare the ISO folder: "+err.Error())
			return
		}
		s.startJob(w, r, ss, "iso", "Download "+name, "curl", "-fL", "--remove-on-error", "--proto", "=https", "--proto-redir", "=https",
			"--retry", "3", "--connect-timeout", "20", "-o", dest, in.URL)
	default:
		fail(w, 400, "unknown action")
	}
}

// ---- browser console (noVNC) ----

// vncWebSocketPort asks libvirt for the VM's websocket port.
func (s *Server) vncWebSocketPort(name string) (int, error) {
	out, err := s.virsh(10*time.Second, "dumpxml", name)
	if err != nil {
		return 0, errors.New("no such virtual machine")
	}
	return parseVNCWebSocketPort(out)
}

func parseVNCWebSocketPort(domXML string) (int, error) {
	var dom struct {
		Devices struct {
			Graphics []struct {
				Type      string `xml:"type,attr"`
				WebSocket string `xml:"websocket,attr"`
			} `xml:"graphics"`
		} `xml:"devices"`
	}
	if err := xml.Unmarshal([]byte(domXML), &dom); err != nil {
		return 0, err
	}
	for _, g := range dom.Devices.Graphics {
		if g.Type != "vnc" {
			continue
		}
		p, err := strconv.Atoi(g.WebSocket)
		if err != nil || p <= 0 || p > 65535 {
			return 0, errors.New("the VM isn't running (start it to open the console)")
		}
		return p, nil
	}
	return 0, errors.New("this VM has no VNC console")
}

// handleVMConsole tunnels a signed-in browser's WebSocket to the VM's VNC
// websocket on localhost. QEMU speaks the WebSocket protocol itself, so the
// panel only checks who is asking, then relays bytes.
func (s *Server) handleVMConsole(w http.ResponseWriter, r *http.Request, ss *session) {
	name := r.PathValue("name")
	if !nameRe.MatchString(name) {
		fail(w, 400, "bad VM name")
		return
	}
	if !strings.EqualFold(r.Header.Get("Upgrade"), "websocket") {
		fail(w, 400, "this address is for the console page")
		return
	}
	// Browsers always send Origin on WebSocket handshakes. Require it to be
	// this site, so another website can't open your console.
	o, err := url.Parse(r.Header.Get("Origin"))
	if r.Header.Get("Origin") == "" || err != nil || o.Host != r.Host {
		fail(w, 403, "bad origin")
		return
	}
	port, err := s.vncPort(name)
	if err != nil {
		fail(w, 409, err.Error())
		return
	}
	backend, err := net.DialTimeout("tcp", net.JoinHostPort("127.0.0.1", strconv.Itoa(port)), 5*time.Second)
	if err != nil {
		fail(w, 502, "the VM's console isn't answering")
		return
	}
	hj, ok := w.(http.Hijacker)
	if !ok {
		backend.Close()
		fail(w, 500, "console not supported here")
		return
	}
	conn, buf, err := hj.Hijack()
	if err != nil {
		backend.Close()
		return
	}
	s.audit(ss, r, "vm console "+name)
	_ = conn.SetDeadline(time.Time{})
	// Forward the handshake without the panel's cookie.
	req := r.Clone(r.Context())
	req.URL = &url.URL{Path: "/"}
	req.RequestURI = ""
	req.Host = "127.0.0.1:" + strconv.Itoa(port)
	req.Header.Del("Cookie")
	req.Header.Del("Origin")
	if err := req.Write(backend); err != nil {
		conn.Close()
		backend.Close()
		return
	}
	done := make(chan struct{}, 2)
	go func() { _, _ = io.Copy(backend, buf); done <- struct{}{} }()
	go func() { _, _ = io.Copy(conn, backend); done <- struct{}{} }()
	<-done
	conn.Close()
	backend.Close()
}

// serveNoVNC serves the packaged noVNC web client (signed-in users only).
func (s *Server) serveNoVNC() http.Handler {
	fs := http.StripPrefix("/novnc/", http.FileServer(http.Dir("/usr/share/novnc")))
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		// noVNC's own pages need to open a WebSocket and load their modules
		// from this site; nothing else.
		w.Header().Set("Content-Security-Policy", "default-src 'self'; img-src 'self' data:; style-src 'self' 'unsafe-inline'; connect-src 'self'; frame-ancestors 'none'; base-uri 'none'")
		fs.ServeHTTP(w, r)
	})
}
