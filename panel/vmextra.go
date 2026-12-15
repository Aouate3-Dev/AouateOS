package main

import (
	"encoding/json"
	"fmt"
	"net/http"
	"os"
	"path/filepath"
	"regexp"
	"sort"
	"strconv"
	"strings"
	"sync"
	"time"
)

// Proxmox-style extras for VMs: snapshots, clones, resizing, USB and PCI
// passthrough, and live CPU / memory graphs. All of it drives libvirt, so
// virt-manager and virsh see the same changes.

var (
	usbIDRe   = regexp.MustCompile(`^[0-9a-f]{4}:[0-9a-f]{4}$`)
	pciAddrRe = regexp.MustCompile(`^[0-9a-f]{4}:[0-9a-f]{2}:[0-9a-f]{2}\.[0-7]$`)

	pciRoot   = "/sys/bus/pci/devices"
	iommuRoot = "/sys/kernel/iommu_groups"
)

// vmShutOff reports whether the VM exists and is powered off.
func (s *Server) vmState(name string) (string, bool) {
	out, err := s.virsh(10*time.Second, "domstate", name)
	if err != nil {
		return "", false
	}
	return strings.TrimSpace(out), true
}

func vmNameFrom(w http.ResponseWriter, name string) bool {
	if !nameRe.MatchString(name) {
		fail(w, 400, "bad VM name")
		return false
	}
	return true
}

// ---- snapshots ----

func (s *Server) handleVMSnapshots(w http.ResponseWriter, r *http.Request, ss *session) {
	name := r.URL.Query().Get("name")
	if !vmNameFrom(w, name) {
		return
	}
	out, err := s.virsh(15*time.Second, "snapshot-list", name, "--name")
	if err != nil {
		fail(w, 404, "no such virtual machine")
		return
	}
	snaps := []string{}
	for _, l := range strings.Split(out, "\n") {
		if l = strings.TrimSpace(l); l != "" {
			snaps = append(snaps, l)
		}
	}
	current := ""
	if c, err := s.virsh(10*time.Second, "snapshot-current", name, "--name"); err == nil {
		current = strings.TrimSpace(c)
	}
	writeJSON(w, 200, map[string]any{"snapshots": snaps, "current": current})
}

func (s *Server) handleVMSnapshotAction(w http.ResponseWriter, r *http.Request, ss *session) {
	var in struct{ Name, Action, Snapshot string }
	if !readJSON(w, r, &in) {
		return
	}
	if !vmNameFrom(w, in.Name) {
		return
	}
	if !nameRe.MatchString(in.Snapshot) {
		fail(w, 400, "snapshot name: letters, digits, dot, dash and underscore only")
		return
	}
	if _, ok := s.vmState(in.Name); !ok {
		fail(w, 404, "no such virtual machine")
		return
	}
	var args []string
	switch in.Action {
	case "create":
		args = []string{"snapshot-create-as", in.Name, in.Snapshot, "--atomic"}
	case "revert":
		args = []string{"snapshot-revert", in.Name, in.Snapshot}
	case "delete":
		args = []string{"snapshot-delete", in.Name, in.Snapshot}
	default:
		fail(w, 400, "bad action")
		return
	}
	s.audit(ss, r, "vm snapshot "+in.Action+" "+in.Name+" "+in.Snapshot)
	if out, err := s.virsh(10*time.Minute, args...); err != nil {
		msg := strings.TrimSpace(out)
		if msg == "" {
			msg = err.Error()
		}
		fail(w, 500, msg)
		return
	}
	writeJSON(w, 200, map[string]bool{"ok": true})
}

// ---- clone ----

func (s *Server) handleVMClone(w http.ResponseWriter, r *http.Request, ss *session) {
	var in struct{ Name, NewName string }
	if !readJSON(w, r, &in) {
		return
	}
	if !vmNameFrom(w, in.Name) {
		return
	}
	if !nameRe.MatchString(in.NewName) {
		fail(w, 400, "new name: letters, digits, dot, dash and underscore only")
		return
	}
	state, ok := s.vmState(in.Name)
	if !ok {
		fail(w, 404, "no such virtual machine")
		return
	}
	if !strings.Contains(state, "shut off") {
		fail(w, 409, "shut the VM down first so the copy is consistent")
		return
	}
	if _, exists := s.vmState(in.NewName); exists {
		fail(w, 409, "a VM with that name already exists")
		return
	}
	dst := filepath.Join(s.cfg.ImageDir, in.NewName+".qcow2")
	if _, err := os.Stat(dst); err == nil {
		fail(w, 409, "a disk with that name already exists")
		return
	}
	s.startJob(w, r, ss, "vmclone", "Clone "+in.Name+" to "+in.NewName, "virt-clone",
		"--connect", virshURI, "--original", in.Name, "--name", in.NewName, "--file", dst)
}

// ---- change CPU / memory, grow the disk ----

func (s *Server) handleVMEdit(w http.ResponseWriter, r *http.Request, ss *session) {
	var in struct {
		Name     string
		CPUs     int
		MemoryMB int
	}
	if !readJSON(w, r, &in) {
		return
	}
	if !vmNameFrom(w, in.Name) {
		return
	}
	if in.CPUs < 1 || in.CPUs > 128 {
		fail(w, 400, "virtual CPUs must be between 1 and 128")
		return
	}
	if in.MemoryMB < 256 || in.MemoryMB > 1<<20 {
		fail(w, 400, "memory must be between 256 MB and 1 TB")
		return
	}
	if _, ok := s.vmState(in.Name); !ok {
		fail(w, 404, "no such virtual machine")
		return
	}
	s.audit(ss, r, fmt.Sprintf("vm edit %s cpus=%d mem=%dMB", in.Name, in.CPUs, in.MemoryMB))
	kib := strconv.Itoa(in.MemoryMB * 1024)
	cpus := strconv.Itoa(in.CPUs)
	// Raising needs the ceiling first, lowering needs the current value first;
	// trying one order and then the other covers both without reading the XML.
	both := func(maxArgs, curArgs []string) error {
		if _, err := s.virsh(20*time.Second, maxArgs...); err == nil {
			_, err = s.virsh(20*time.Second, curArgs...)
			return err
		}
		if _, err := s.virsh(20*time.Second, curArgs...); err != nil {
			return err
		}
		_, err := s.virsh(20*time.Second, maxArgs...)
		return err
	}
	if err := both([]string{"setvcpus", in.Name, cpus, "--config", "--maximum"}, []string{"setvcpus", in.Name, cpus, "--config"}); err != nil {
		fail(w, 500, "couldn't change the CPU count: "+err.Error())
		return
	}
	if err := both([]string{"setmaxmem", in.Name, kib, "--config"}, []string{"setmem", in.Name, kib, "--config"}); err != nil {
		fail(w, 500, "couldn't change the memory: "+err.Error())
		return
	}
	writeJSON(w, 200, map[string]any{"ok": true, "restart": true})
}

func (s *Server) handleVMDiskGrow(w http.ResponseWriter, r *http.Request, ss *session) {
	var in struct {
		Name   string
		SizeGB int
	}
	if !readJSON(w, r, &in) {
		return
	}
	if !vmNameFrom(w, in.Name) {
		return
	}
	if in.SizeGB < 1 || in.SizeGB > 16384 {
		fail(w, 400, "disk size must be between 1 and 16384 GB")
		return
	}
	state, ok := s.vmState(in.Name)
	if !ok {
		fail(w, 404, "no such virtual machine")
		return
	}
	if !strings.Contains(state, "shut off") {
		fail(w, 409, "shut the VM down first")
		return
	}
	// Only the disk this panel created, never an arbitrary path.
	disk := filepath.Join(s.cfg.ImageDir, in.Name+".qcow2")
	if _, err := os.Stat(disk); err != nil {
		fail(w, 404, "this VM's disk isn't one the panel created, so it can't be resized here")
		return
	}
	out, err := s.cmd(30*time.Second, "qemu-img", "info", "--output=json", disk)
	if err != nil {
		fail(w, 500, "couldn't read the disk: "+err.Error())
		return
	}
	var info struct {
		VirtualSize int64 `json:"virtual-size"`
	}
	if err := json.Unmarshal([]byte(out), &info); err != nil || info.VirtualSize <= 0 {
		fail(w, 500, "couldn't read the disk size")
		return
	}
	want := int64(in.SizeGB) << 30
	if want <= info.VirtualSize {
		fail(w, 400, fmt.Sprintf("a disk can only grow: it is %d GB now", info.VirtualSize>>30))
		return
	}
	s.audit(ss, r, fmt.Sprintf("vm disk grow %s to %dG", in.Name, in.SizeGB))
	if _, err := s.cmd(5*time.Minute, "qemu-img", "resize", disk, strconv.Itoa(in.SizeGB)+"G"); err != nil {
		fail(w, 500, err.Error())
		return
	}
	writeJSON(w, 200, map[string]bool{"ok": true})
}

// ---- USB passthrough ----

type usbDevice struct {
	ID   string `json:"id"`
	Name string `json:"name"`
}

var lsusbRe = regexp.MustCompile(`^Bus \d+ Device \d+: ID ([0-9a-f]{4}:[0-9a-f]{4})\s*(.*)$`)

func parseLsusb(out string) []usbDevice {
	res := []usbDevice{}
	for _, l := range strings.Split(out, "\n") {
		m := lsusbRe.FindStringSubmatch(strings.TrimSpace(l))
		if m == nil || strings.HasPrefix(m[2], "Linux Foundation") {
			continue // the host's own root hubs
		}
		res = append(res, usbDevice{ID: m[1], Name: strings.TrimSpace(m[2])})
	}
	return res
}

var hostdevUSBRe = regexp.MustCompile(`(?s)<hostdev[^>]*type=['"]usb['"].*?<vendor id=['"]0x([0-9a-f]{4})['"]\s*/>\s*<product id=['"]0x([0-9a-f]{4})['"]\s*/>`)

var hostdevPCIRe = regexp.MustCompile(`(?s)<hostdev[^>]*type=['"]pci['"].*?<address domain=['"]0x([0-9a-f]{4})['"] bus=['"]0x([0-9a-f]{2})['"] slot=['"]0x([0-9a-f]{2})['"] function=['"]0x([0-7])['"]`)

func (s *Server) handleVMUSB(w http.ResponseWriter, r *http.Request, ss *session) {
	name := r.URL.Query().Get("name")
	if !vmNameFrom(w, name) {
		return
	}
	devs := []usbDevice{}
	if out, err := s.cmd(10*time.Second, "lsusb"); err == nil {
		devs = parseLsusb(out)
	}
	attached := []string{}
	xml, err := s.virsh(15*time.Second, "dumpxml", "--inactive", name)
	if err != nil {
		fail(w, 404, "no such virtual machine")
		return
	}
	for _, m := range hostdevUSBRe.FindAllStringSubmatch(xml, -1) {
		attached = append(attached, m[1]+":"+m[2])
	}
	writeJSON(w, 200, map[string]any{"devices": devs, "attached": attached})
}

func (s *Server) handleVMUSBAction(w http.ResponseWriter, r *http.Request, ss *session) {
	var in struct{ Name, Action, ID string }
	if !readJSON(w, r, &in) {
		return
	}
	if !vmNameFrom(w, in.Name) {
		return
	}
	if !usbIDRe.MatchString(in.ID) {
		fail(w, 400, "bad USB id")
		return
	}
	if in.Action != "attach" && in.Action != "detach" {
		fail(w, 400, "bad action")
		return
	}
	if _, ok := s.vmState(in.Name); !ok {
		fail(w, 404, "no such virtual machine")
		return
	}
	v := strings.Split(in.ID, ":")
	xml := fmt.Sprintf("<hostdev mode='subsystem' type='usb' managed='yes'><source><vendor id='0x%s'/><product id='0x%s'/></source></hostdev>", v[0], v[1])
	if err := s.hostdevApply(in.Action, in.Name, xml); err != nil {
		fail(w, 500, err.Error())
		return
	}
	s.audit(ss, r, "vm usb "+in.Action+" "+in.Name+" "+in.ID)
	writeJSON(w, 200, map[string]bool{"ok": true})
}

// hostdevApply attaches or detaches a device from a temporary XML file, both
// in the saved definition and (if running) live.
func (s *Server) hostdevApply(action, vm, xml string) error {
	f, err := os.CreateTemp("", "aouateos-hostdev-*.xml")
	if err != nil {
		return err
	}
	defer os.Remove(f.Name())
	if _, err := f.WriteString(xml); err != nil {
		f.Close()
		return err
	}
	f.Close()
	verb := action + "-device"
	if out, err := s.virsh(30*time.Second, verb, vm, f.Name(), "--persistent"); err != nil {
		if m := strings.TrimSpace(out); m != "" {
			return fmt.Errorf("%s", m)
		}
		return err
	}
	return nil
}

// ---- PCI passthrough ----

type pciDevice struct {
	Addr  string `json:"addr"`
	Name  string `json:"name"`
	Class string `json:"class"`
	Group int    `json:"group"`
	Boot  bool   `json:"boot"` // the graphics card the host is using; never offered
}

func iommuOn() bool {
	ents, err := os.ReadDir(iommuRoot)
	return err == nil && len(ents) > 0
}

var lspciQuoteRe = regexp.MustCompile(`"([^"]*)"`)

// parseLspci reads `lspci -mm -nn -D` into address → "Class: Vendor Device".
func parseLspci(out string) map[string][2]string {
	res := map[string][2]string{}
	for _, l := range strings.Split(out, "\n") {
		f := strings.Fields(l)
		if len(f) < 2 {
			continue
		}
		q := lspciQuoteRe.FindAllStringSubmatch(l, -1)
		if len(q) < 3 {
			continue
		}
		clean := func(x string) string {
			if i := strings.LastIndex(x, " ["); i > 0 {
				return x[:i]
			}
			return x
		}
		res[f[0]] = [2]string{clean(q[0][1]), clean(q[1][1]) + " " + clean(q[2][1])}
	}
	return res
}

func (s *Server) listPCI() []pciDevice {
	names := map[string][2]string{}
	if out, err := s.cmd(10*time.Second, "lspci", "-mm", "-nn", "-D"); err == nil {
		names = parseLspci(out)
	}
	ents, _ := os.ReadDir(pciRoot)
	res := []pciDevice{}
	for _, e := range ents {
		addr := e.Name()
		if !pciAddrRe.MatchString(addr) {
			continue
		}
		g := -1
		if t, err := os.Readlink(filepath.Join(pciRoot, addr, "iommu_group")); err == nil {
			if n, err := strconv.Atoi(filepath.Base(t)); err == nil {
				g = n
			}
		}
		if g < 0 {
			continue // no IOMMU group, so it can't be handed to a VM
		}
		// Bridges are the plumbing, not something to give away.
		if strings.HasPrefix(readTrim(filepath.Join(pciRoot, addr, "class")), "0x0604") || strings.HasPrefix(readTrim(filepath.Join(pciRoot, addr, "class")), "0x0600") {
			continue
		}
		n := names[addr]
		res = append(res, pciDevice{Addr: addr, Name: n[1], Class: n[0], Group: g, Boot: readTrim(filepath.Join(pciRoot, addr, "boot_vga")) == "1"})
	}
	sort.Slice(res, func(i, j int) bool { return res[i].Addr < res[j].Addr })
	return res
}

func (s *Server) handleVMPCI(w http.ResponseWriter, r *http.Request, ss *session) {
	name := r.URL.Query().Get("name")
	if name != "" && !vmNameFrom(w, name) {
		return
	}
	attached := []string{}
	if name != "" {
		xml, err := s.virsh(15*time.Second, "dumpxml", "--inactive", name)
		if err != nil {
			fail(w, 404, "no such virtual machine")
			return
		}
		for _, m := range hostdevPCIRe.FindAllStringSubmatch(xml, -1) {
			attached = append(attached, fmt.Sprintf("%s:%s:%s.%s", m[1], m[2], m[3], m[4]))
		}
	}
	writeJSON(w, 200, map[string]any{"iommu": iommuOn(), "devices": s.listPCI(), "attached": attached})
}

func (s *Server) handleVMPCIAction(w http.ResponseWriter, r *http.Request, ss *session) {
	var in struct{ Name, Action, Addr string }
	if !readJSON(w, r, &in) {
		return
	}
	if !vmNameFrom(w, in.Name) {
		return
	}
	if !pciAddrRe.MatchString(in.Addr) {
		fail(w, 400, "bad PCI address")
		return
	}
	if in.Action != "attach" && in.Action != "detach" {
		fail(w, 400, "bad action")
		return
	}
	state, ok := s.vmState(in.Name)
	if !ok {
		fail(w, 404, "no such virtual machine")
		return
	}
	if !strings.Contains(state, "shut off") {
		fail(w, 409, "shut the VM down first")
		return
	}
	if in.Action == "attach" {
		if !iommuOn() {
			fail(w, 409, "the IOMMU is off. Turn on VT-d / AMD-Vi in the BIOS and add intel_iommu=on (or amd_iommu=on) to the kernel line")
			return
		}
		found := false
		for _, d := range s.listPCI() {
			if d.Addr == in.Addr {
				found = true
				if d.Boot {
					fail(w, 409, "that is the graphics card the computer is using right now; giving it away would blank the screen")
					return
				}
			}
		}
		if !found {
			fail(w, 404, "no such PCI device")
			return
		}
	}
	p := strings.FieldsFunc(in.Addr, func(r rune) bool { return r == ':' || r == '.' })
	xml := fmt.Sprintf("<hostdev mode='subsystem' type='pci' managed='yes'><source><address domain='0x%s' bus='0x%s' slot='0x%s' function='0x%s'/></source></hostdev>", p[0], p[1], p[2], p[3])
	if err := s.hostdevApply(in.Action, in.Name, xml); err != nil {
		fail(w, 500, err.Error())
		return
	}
	s.audit(ss, r, "vm pci "+in.Action+" "+in.Name+" "+in.Addr)
	writeJSON(w, 200, map[string]bool{"ok": true})
}

// ---- live CPU and memory graphs ----

const vmStatKeep = 360 // 10-second samples: one hour

type vmSeries struct {
	CPU     []float64 `json:"cpu"`    // percent of the VM's own vCPUs
	Mem     []float64 `json:"mem"`    // MB the guest is using
	MemMax  float64   `json:"memMax"` // MB assigned
	lastCPU float64
	lastAt  time.Time
}

type vmStats struct {
	mu sync.Mutex
	vm map[string]*vmSeries
}

func pushSample(a []float64, v float64) []float64 {
	a = append(a, v)
	if len(a) > vmStatKeep {
		a = a[len(a)-vmStatKeep:]
	}
	return a
}

// ingest reads one `virsh domstats` report taken at time at.
func (v *vmStats) ingest(at time.Time, out string) {
	v.mu.Lock()
	defer v.mu.Unlock()
	if v.vm == nil {
		v.vm = map[string]*vmSeries{}
	}
	seen := map[string]bool{}
	var cur string
	vals := map[string]float64{}
	flush := func() {
		if cur == "" {
			return
		}
		seen[cur] = true
		sr := v.vm[cur]
		if sr == nil {
			sr = &vmSeries{}
			v.vm[cur] = sr
		}
		cpuNS, ok := vals["cpu.time"]
		vcpus := vals["vcpu.current"]
		if vcpus < 1 {
			vcpus = 1
		}
		if ok {
			if !sr.lastAt.IsZero() && cpuNS >= sr.lastCPU {
				dt := at.Sub(sr.lastAt).Seconds()
				if dt > 0 {
					p := (cpuNS - sr.lastCPU) / 1e9 / dt / vcpus * 100
					if p > 100 {
						p = 100
					}
					sr.CPU = pushSample(sr.CPU, round1(p))
				}
			}
			sr.lastCPU, sr.lastAt = cpuNS, at
		}
		cur_, hasCur := vals["balloon.current"]
		if used, has := vals["balloon.rss"]; has {
			sr.Mem = pushSample(sr.Mem, round1(used/1024))
		} else if hasCur {
			sr.Mem = pushSample(sr.Mem, round1(cur_/1024))
		}
		if m, has := vals["balloon.maximum"]; has {
			sr.MemMax = round1(m / 1024)
		} else if hasCur {
			sr.MemMax = round1(cur_ / 1024)
		}
		vals = map[string]float64{}
	}
	for _, l := range strings.Split(out, "\n") {
		l = strings.TrimSpace(l)
		if strings.HasPrefix(l, "Domain: '") {
			flush()
			cur = strings.TrimSuffix(strings.TrimPrefix(l, "Domain: '"), "'")
			continue
		}
		if k, val, ok := strings.Cut(l, "="); ok {
			if f, err := strconv.ParseFloat(val, 64); err == nil {
				vals[k] = f
			}
		}
	}
	flush()
	for name := range v.vm { // VMs that stopped or went away
		if !seen[name] {
			delete(v.vm, name)
		}
	}
}

func (v *vmStats) snapshot() map[string]vmSeries {
	v.mu.Lock()
	defer v.mu.Unlock()
	res := map[string]vmSeries{}
	for k, s := range v.vm {
		res[k] = vmSeries{CPU: append([]float64{}, s.CPU...), Mem: append([]float64{}, s.Mem...), MemMax: s.MemMax}
	}
	return res
}

func (s *Server) vmStatLoop() {
	t := time.NewTicker(10 * time.Second)
	defer t.Stop()
	for now := range t.C {
		out, err := s.virsh(8*time.Second, "domstats", "--state", "--cpu-total", "--balloon", "--vcpu")
		if err != nil {
			continue
		}
		s.vmstats.ingest(now, out)
	}
}

func (s *Server) handleVMStats(w http.ResponseWriter, r *http.Request, ss *session) {
	writeJSON(w, 200, map[string]any{"vms": s.vmstats.snapshot(), "interval": 10})
}
