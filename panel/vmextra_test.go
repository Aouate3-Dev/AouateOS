package main

import (
	"context"
	"errors"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

func vmExtraSetup(t *testing.T) (*Server, *[]string, map[string]string, func(method, path, body string) int, func(path string) (int, string)) {
	t.Helper()
	s, calls := testServer(t)
	s.cfg.ImageDir = t.TempDir()
	replies := map[string]string{}
	base := s.run
	s.run = func(ctx context.Context, stdin, name string, args ...string) (string, error) {
		_, _ = base(ctx, stdin, name, args...)
		line := name + " " + strings.Join(args, " ")
		for k, v := range replies {
			if strings.Contains(line, k) {
				if strings.HasPrefix(v, "ERR:") {
					return strings.TrimPrefix(v, "ERR:"), errors.New("exit 1")
				}
				return v, nil
			}
		}
		if strings.Contains(line, "domstate ghost") {
			return "", errors.New("Domain not found")
		}
		if strings.Contains(line, "domstate") {
			return "shut off\n", nil
		}
		return "", nil
	}
	h := s.routes()
	c, tok := login(t, h)
	hdr := map[string]string{"X-CSRF-Token": tok, "Origin": "https://panel.test"}
	post := func(method, path, body string) int { return do(h, method, path, body, hdr, c).Code }
	get := func(path string) (int, string) { w := do(h, "GET", path, "", nil, c); return w.Code, w.Body.String() }
	return s, calls, replies, post, get
}

func TestVMSnapshots(t *testing.T) {
	_, calls, replies, post, get := vmExtraSetup(t)
	replies["snapshot-list web"] = "before-upgrade\nclean\n"
	replies["snapshot-current web"] = "clean\n"
	code, body := get("/api/vms/snapshots?name=web")
	if code != 200 || !strings.Contains(body, "before-upgrade") || !strings.Contains(body, `"current":"clean"`) {
		t.Fatalf("list: %d %s", code, body)
	}
	if c := post("POST", "/api/vms/snapshots", `{"name":"web","action":"create","snapshot":"s1"}`); c != 200 {
		t.Errorf("create: %d", c)
	}
	post("POST", "/api/vms/snapshots", `{"name":"web","action":"revert","snapshot":"s1"}`)
	post("POST", "/api/vms/snapshots", `{"name":"web","action":"delete","snapshot":"s1"}`)
	j := snap(calls)
	for _, want := range []string{"snapshot-create-as web s1 --atomic", "snapshot-revert web s1", "snapshot-delete web s1"} {
		if !strings.Contains(j, want) {
			t.Errorf("missing %q", want)
		}
	}
	for name, body := range map[string]string{
		"bad snapshot": `{"name":"web","action":"create","snapshot":"a b;c"}`,
		"bad vm":       `{"name":"w;x","action":"create","snapshot":"s"}`,
		"bad action":   `{"name":"web","action":"nuke","snapshot":"s"}`,
	} {
		if c := post("POST", "/api/vms/snapshots", body); c != 400 {
			t.Errorf("%s: want 400 got %d", name, c)
		}
	}
	if c := post("POST", "/api/vms/snapshots", `{"name":"ghost","action":"create","snapshot":"s"}`); c != 404 {
		t.Errorf("ghost: %d", c)
	}
	replies["snapshot-revert web bad"] = "ERR:error: snapshot not found"
	if c := post("POST", "/api/vms/snapshots", `{"name":"web","action":"revert","snapshot":"bad"}`); c != 500 {
		t.Errorf("virsh failure should surface: %d", c)
	}
}

func TestVMClone(t *testing.T) {
	s, calls, replies, post, _ := vmExtraSetup(t)
	if c := post("POST", "/api/vms/clone", `{"name":"web","newName":"web2"}`); c == 200 {
		// "web2" would exist per the default stub (domstate answers for any name)
		t.Fatalf("clone onto an existing VM name should be refused")
	}
	replies["domstate web2"] = "ERR:Domain not found"
	if c := post("POST", "/api/vms/clone", `{"name":"web","newName":"web2"}`); c != 200 {
		t.Fatalf("clone: %d", c)
	}
	want := "virt-clone --connect qemu:///system --original web --name web2 --file " + filepath.Join(s.cfg.ImageDir, "web2.qcow2")
	for i := 0; i < 100 && !strings.Contains(snap(calls), want); i++ {
		time.Sleep(20 * time.Millisecond) // the job starts in the background
	}
	if !strings.Contains(snap(calls), want) {
		t.Errorf("expected %q in\n%s", want, snap(calls))
	}
	delete(replies, "domstate web2")
	replies["domstate web"] = "running\n"
	replies["domstate web3"] = "ERR:Domain not found"
	if c := post("POST", "/api/vms/clone", `{"name":"web","newName":"web3"}`); c != 409 {
		t.Errorf("running VM clone should be 409, got %d", c)
	}
	if c := post("POST", "/api/vms/clone", `{"name":"web","newName":"../x"}`); c != 400 {
		t.Errorf("bad new name: %d", c)
	}
}

func TestVMEditAndGrow(t *testing.T) {
	s, calls, replies, post, _ := vmExtraSetup(t)
	if c := post("POST", "/api/vms/edit", `{"name":"web","cpus":4,"memoryMB":8192}`); c != 200 {
		t.Fatalf("edit: %d", c)
	}
	j := snap(calls)
	for _, want := range []string{"setvcpus web 4 --config --maximum", "setvcpus web 4 --config", "setmaxmem web 8388608 --config", "setmem web 8388608 --config"} {
		if !strings.Contains(j, want) {
			t.Errorf("missing %q in\n%s", want, j)
		}
	}
	for name, b := range map[string]string{
		"cpus": `{"name":"web","cpus":0,"memoryMB":1024}`, "mem": `{"name":"web","cpus":1,"memoryMB":10}`, "name": `{"name":"a;b","cpus":1,"memoryMB":1024}`,
	} {
		if c := post("POST", "/api/vms/edit", b); c != 400 {
			t.Errorf("%s: %d", name, c)
		}
	}
	// grow
	disk := filepath.Join(s.cfg.ImageDir, "web.qcow2")
	if c := post("POST", "/api/vms/disk", `{"name":"web","sizeGB":50}`); c != 404 {
		t.Errorf("no panel disk should be 404, got %d", c)
	}
	if err := os.WriteFile(disk, []byte("x"), 0o644); err != nil {
		t.Fatal(err)
	}
	replies["qemu-img info"] = `{"virtual-size": 21474836480}`
	if c := post("POST", "/api/vms/disk", `{"name":"web","sizeGB":10}`); c != 400 {
		t.Errorf("shrinking must be refused, got %d", c)
	}
	if c := post("POST", "/api/vms/disk", `{"name":"web","sizeGB":50}`); c != 200 {
		t.Fatalf("grow: %d", c)
	}
	if !strings.Contains(snap(calls), "qemu-img resize "+disk+" 50G") {
		t.Errorf("resize not called:\n%s", snap(calls))
	}
	replies["domstate web"] = "running\n"
	if c := post("POST", "/api/vms/disk", `{"name":"web","sizeGB":60}`); c != 409 {
		t.Errorf("running VM: %d", c)
	}
}

func TestVMUSB(t *testing.T) {
	_, calls, replies, post, get := vmExtraSetup(t)
	replies["lsusb"] = "Bus 001 Device 001: ID 1d6b:0002 Linux Foundation 2.0 root hub\nBus 001 Device 004: ID 138a:0097 Validity Sensors, Inc. VFS7552\nBus 002 Device 002: ID 046d:c52b Logitech, Inc. Unifying Receiver\n"
	replies["dumpxml"] = "<domain><devices><hostdev mode='subsystem' type='usb' managed='yes'><source><vendor id='0x046d'/><product id='0xc52b'/></source></hostdev></devices></domain>"
	code, body := get("/api/vms/usb?name=web")
	if code != 200 || strings.Contains(body, "1d6b") || !strings.Contains(body, "138a:0097") || !strings.Contains(body, `"attached":["046d:c52b"]`) {
		t.Fatalf("usb list: %d %s", code, body)
	}
	if c := post("POST", "/api/vms/usb", `{"name":"web","action":"attach","id":"138a:0097"}`); c != 200 {
		t.Errorf("attach: %d", c)
	}
	if !strings.Contains(snap(calls), "attach-device web ") || !strings.Contains(snap(calls), "--persistent") {
		t.Errorf("attach-device not called:\n%s", snap(calls))
	}
	post("POST", "/api/vms/usb", `{"name":"web","action":"detach","id":"046d:c52b"}`)
	if !strings.Contains(snap(calls), "detach-device web ") {
		t.Error("detach-device not called")
	}
	for _, b := range []string{`{"name":"web","action":"attach","id":"zz"}`, `{"name":"web","action":"attach","id":"138a:0097;x"}`, `{"name":"web","action":"x","id":"138a:0097"}`} {
		if c := post("POST", "/api/vms/usb", b); c != 400 {
			t.Errorf("%s: %d", b, c)
		}
	}
}

func TestVMPCI(t *testing.T) {
	s, calls, replies, post, get := vmExtraSetup(t)
	_ = s
	root, grp := t.TempDir(), t.TempDir()
	pciRoot, iommuRoot = root, grp
	t.Cleanup(func() { pciRoot, iommuRoot = "/sys/bus/pci/devices", "/sys/kernel/iommu_groups" })
	mk := func(addr, class, boot string, group int) {
		d := filepath.Join(root, addr)
		_ = os.MkdirAll(d, 0o755)
		_ = os.WriteFile(filepath.Join(d, "class"), []byte(class+"\n"), 0o644)
		_ = os.WriteFile(filepath.Join(d, "boot_vga"), []byte(boot+"\n"), 0o644)
		gd := filepath.Join(grp, strconvI(group))
		_ = os.MkdirAll(gd, 0o755)
		_ = os.Symlink(gd, filepath.Join(d, "iommu_group"))
	}
	mk("0000:00:02.0", "0x030000", "1", 0)
	mk("0000:01:00.0", "0x030000", "0", 1)
	mk("0000:00:1c.0", "0x060400", "0", 2) // a bridge: hidden
	replies["lspci"] = "0000:00:02.0 \"VGA compatible controller [0300]\" \"Intel Corporation [8086]\" \"UHD Graphics [3e92]\"\n0000:01:00.0 \"VGA compatible controller [0300]\" \"NVIDIA Corporation [10de]\" \"GP104 [1b81]\"\n"
	replies["dumpxml"] = "<domain/>"
	code, body := get("/api/vms/pci?name=web")
	if code != 200 || strings.Contains(body, "00:1c.0") || !strings.Contains(body, "GP104") || !strings.Contains(body, `"iommu":true`) {
		t.Fatalf("pci list: %d %s", code, body)
	}
	if c := post("POST", "/api/vms/pci", `{"name":"web","action":"attach","addr":"0000:00:02.0"}`); c != 409 {
		t.Errorf("the host's own graphics must be refused, got %d", c)
	}
	if c := post("POST", "/api/vms/pci", `{"name":"web","action":"attach","addr":"0000:01:00.0"}`); c != 200 {
		t.Errorf("attach: %d", c)
	}
	if !strings.Contains(snap(calls), "attach-device web ") {
		t.Error("attach-device not called")
	}
	if c := post("POST", "/api/vms/pci", `{"name":"web","action":"attach","addr":"0000:09:00.0"}`); c != 404 {
		t.Errorf("unknown device: %d", c)
	}
	if c := post("POST", "/api/vms/pci", `{"name":"web","action":"attach","addr":"bad"}`); c != 400 {
		t.Errorf("bad addr: %d", c)
	}
	// IOMMU off
	_ = os.RemoveAll(grp)
	if c := post("POST", "/api/vms/pci", `{"name":"web","action":"attach","addr":"0000:01:00.0"}`); c != 409 {
		t.Errorf("iommu off should be 409, got %d", c)
	}
}

func strconvI(i int) string { return string(rune('0' + i)) }

func TestVMStats(t *testing.T) {
	var v vmStats
	t0 := time.Unix(1000, 0)
	rep := func(cpu int64) string {
		return "Domain: 'web'\n  state.state=1\n  cpu.time=" + itoa64(cpu) + "\n  balloon.current=2097152\n  balloon.maximum=4194304\n  balloon.rss=1048576\n  vcpu.current=2\n  vcpu.0.state=1\nDomain: 'db'\n  cpu.time=5\n"
	}
	v.ingest(t0, rep(0))
	v.ingest(t0.Add(10*time.Second), rep(10_000_000_000)) // 10 s of CPU in 10 s on 2 vCPUs = 50%
	got := v.snapshot()["web"]
	if len(got.CPU) != 1 || got.CPU[0] != 50 {
		t.Errorf("cpu = %v", got.CPU)
	}
	if len(got.Mem) != 2 || got.Mem[1] != 1024 || got.MemMax != 4096 {
		t.Errorf("mem = %v max=%v", got.Mem, got.MemMax)
	}
	// A VM that disappears loses its history.
	v.ingest(t0.Add(20*time.Second), "Domain: 'db'\n  cpu.time=9\n")
	if _, ok := v.snapshot()["web"]; ok {
		t.Error("stopped VM should be dropped")
	}
	for i := 0; i < vmStatKeep+50; i++ {
		v.ingest(t0.Add(time.Duration(30+i)*time.Second), "Domain: 'db'\n  cpu.time="+itoa64(int64(i)*1_000_000_000)+"\n")
	}
	if n := len(v.snapshot()["db"].CPU); n != vmStatKeep {
		t.Errorf("history should cap at %d, got %d", vmStatKeep, n)
	}
}

func itoa64(i int64) string { return strings.TrimSpace(strings.Join([]string{strconvI64(i)}, "")) }
func strconvI64(i int64) string {
	if i == 0 {
		return "0"
	}
	var b []byte
	for i > 0 {
		b = append([]byte{byte('0' + i%10)}, b...)
		i /= 10
	}
	return string(b)
}
