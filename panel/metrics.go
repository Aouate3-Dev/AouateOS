package main

import (
	"bufio"
	"encoding/json"
	"io"
	"log"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"syscall"
	"time"
)

func jsonDecoder(r io.Reader) *json.Decoder {
	d := json.NewDecoder(r)
	d.DisallowUnknownFields()
	return d
}

const histLen = 90 // samples kept (3 s apart: about 4.5 minutes)

type metrics struct {
	mu                sync.Mutex
	cpu, mem          []float64
	rx, tx            []float64
	prevIdle, prevTot uint64
	prevRx, prevTx    uint64
	prevAt            time.Time
	long              []histPoint
	acc               minuteAcc
	histFile          string
	n                 int
}

func newMetrics() *metrics { return &metrics{} }

func push(a []float64, v float64) []float64 {
	a = append(a, v)
	if len(a) > histLen {
		a = a[len(a)-histLen:]
	}
	return a
}

func (m *metrics) loop() {
	lastSave := time.Now()
	for {
		m.sample()
		if m.histFile != "" && time.Since(lastSave) > 5*time.Minute {
			lastSave = time.Now()
			if err := m.saveLong(m.histFile); err != nil {
				log.Printf("metrics history: %v", err)
			}
		}
		time.Sleep(3 * time.Second)
	}
}

func readCPU() (idle, total uint64) {
	b, err := os.ReadFile("/proc/stat")
	if err != nil {
		return
	}
	line := strings.SplitN(string(b), "\n", 2)[0]
	f := strings.Fields(line)
	for i, v := range f[1:] {
		n, _ := strconv.ParseUint(v, 10, 64)
		total += n
		if i == 3 || i == 4 { // idle, iowait
			idle += n
		}
	}
	return
}

func memInfo() (total, avail, swapTotal, swapFree uint64) {
	f, err := os.Open("/proc/meminfo")
	if err != nil {
		return
	}
	defer f.Close()
	sc := bufio.NewScanner(f)
	for sc.Scan() {
		p := strings.Fields(sc.Text())
		if len(p) < 2 {
			continue
		}
		n, _ := strconv.ParseUint(p[1], 10, 64)
		n *= 1024
		switch p[0] {
		case "MemTotal:":
			total = n
		case "MemAvailable:":
			avail = n
		case "SwapTotal:":
			swapTotal = n
		case "SwapFree:":
			swapFree = n
		}
	}
	return
}

func netBytes() (rx, tx uint64) {
	f, err := os.Open("/proc/net/dev")
	if err != nil {
		return
	}
	defer f.Close()
	sc := bufio.NewScanner(f)
	for sc.Scan() {
		line := sc.Text()
		i := strings.IndexByte(line, ':')
		if i < 0 {
			continue
		}
		name := strings.TrimSpace(line[:i])
		// Count the physical path once: skip loopback and virtual devices.
		if name == "lo" || strings.HasPrefix(name, "veth") || strings.HasPrefix(name, "vnet") ||
			strings.HasPrefix(name, "virbr") || strings.HasPrefix(name, "podman") || strings.HasPrefix(name, "tap") {
			continue
		}
		p := strings.Fields(line[i+1:])
		if len(p) < 9 {
			continue
		}
		r, _ := strconv.ParseUint(p[0], 10, 64)
		t, _ := strconv.ParseUint(p[8], 10, 64)
		// A bridge and its member NIC would count the same bytes twice.
		if strings.HasPrefix(name, "br") || strings.HasPrefix(name, "bond") {
			rx, tx = r, t
			return
		}
		rx += r
		tx += t
	}
	return
}

func (m *metrics) sample() {
	idle, tot := readCPU()
	rx, tx := netBytes()
	mt, ma, _, _ := memInfo()
	now := time.Now()

	m.mu.Lock()
	defer m.mu.Unlock()
	var cpuV, memV, rxV, txV *float64
	if m.prevTot != 0 && tot > m.prevTot {
		busy := round1((1 - float64(idle-m.prevIdle)/float64(tot-m.prevTot)) * 100)
		m.cpu = push(m.cpu, busy)
		cpuV = &busy
	}
	if mt > 0 {
		used := round1(float64(mt-ma) / float64(mt) * 100)
		m.mem = push(m.mem, used)
		memV = &used
	}
	if !m.prevAt.IsZero() {
		dt := now.Sub(m.prevAt).Seconds()
		if dt > 0 && rx >= m.prevRx && tx >= m.prevTx {
			r, t := float64(rx-m.prevRx)/dt, float64(tx-m.prevTx)/dt
			m.rx = push(m.rx, r)
			m.tx = push(m.tx, t)
			rxV, txV = &r, &t
		}
	}
	var disk, temp float64
	if m.n%10 == 0 { // every ~30 s; reading mounts and sensors every 3 s isn't worth it
		disk, temp = worstDisk(), hottest()
	}
	m.n++
	m.addLong(now, cpuV, memV, rxV, txV, disk, temp)
	m.prevIdle, m.prevTot, m.prevRx, m.prevTx, m.prevAt = idle, tot, rx, tx, now
}

func round1(f float64) float64 { return float64(int(f*10+0.5)) / 10 }

type diskUse struct {
	Mount string  `json:"mount"`
	Dev   string  `json:"dev"`
	FS    string  `json:"fs"`
	Total uint64  `json:"total"`
	Used  uint64  `json:"used"`
	Pct   float64 `json:"pct"`
}

var realFS = map[string]bool{"ext4": true, "ext3": true, "xfs": true, "btrfs": true, "zfs": true, "f2fs": true,
	"vfat": true, "exfat": true, "ntfs": true, "ntfs3": true, "fuseblk": true}

func diskUsage() []diskUse {
	f, err := os.Open("/proc/self/mounts")
	if err != nil {
		return nil
	}
	defer f.Close()
	var out []diskUse
	seen := map[string]bool{}
	sc := bufio.NewScanner(f)
	for sc.Scan() {
		p := strings.Fields(sc.Text())
		if len(p) < 3 || !realFS[p[2]] || seen[p[0]] {
			continue
		}
		if strings.HasPrefix(p[1], "/var/lib/containers") || strings.HasPrefix(p[1], "/run/") {
			continue
		}
		var st syscall.Statfs_t
		if syscall.Statfs(p[1], &st) != nil || st.Blocks == 0 {
			continue
		}
		seen[p[0]] = true
		total := st.Blocks * uint64(st.Bsize)
		used := (st.Blocks - st.Bfree) * uint64(st.Bsize)
		out = append(out, diskUse{Mount: p[1], Dev: p[0], FS: p[2], Total: total, Used: used,
			Pct: round1(float64(used) / float64(total) * 100)})
	}
	return out
}

type temp struct {
	Label string  `json:"label"`
	C     float64 `json:"c"`
}

func temperatures() []temp {
	out := []temp{}
	hw, _ := filepath.Glob("/sys/class/hwmon/hwmon*/temp*_input")
	for _, f := range hw {
		b, err := os.ReadFile(f)
		if err != nil {
			continue
		}
		v, err := strconv.ParseFloat(strings.TrimSpace(string(b)), 64)
		if err != nil || v <= 0 {
			continue
		}
		dir := filepath.Dir(f)
		name, _ := os.ReadFile(filepath.Join(dir, "name"))
		label, _ := os.ReadFile(strings.TrimSuffix(f, "_input") + "_label")
		l := strings.TrimSpace(string(name))
		if x := strings.TrimSpace(string(label)); x != "" {
			l += " " + x
		}
		out = append(out, temp{Label: l, C: round1(v / 1000)})
	}
	if len(out) == 0 {
		tz, _ := filepath.Glob("/sys/class/thermal/thermal_zone*/temp")
		for _, f := range tz {
			b, err := os.ReadFile(f)
			if err != nil {
				continue
			}
			v, _ := strconv.ParseFloat(strings.TrimSpace(string(b)), 64)
			t, _ := os.ReadFile(filepath.Join(filepath.Dir(f), "type"))
			out = append(out, temp{Label: strings.TrimSpace(string(t)), C: round1(v / 1000)})
		}
	}
	if len(out) > 8 {
		out = out[:8]
	}
	return out
}

func readTrim(p string) string {
	b, _ := os.ReadFile(p)
	return strings.TrimSpace(string(b))
}

func osPretty() string {
	b, err := os.ReadFile("/etc/os-release")
	if err != nil {
		return ""
	}
	for _, l := range strings.Split(string(b), "\n") {
		if strings.HasPrefix(l, "PRETTY_NAME=") {
			return strings.Trim(strings.TrimPrefix(l, "PRETTY_NAME="), `"`)
		}
	}
	return ""
}

func cpuModel() (string, int) {
	b, err := os.ReadFile("/proc/cpuinfo")
	if err != nil {
		return "", 0
	}
	model, n := "", 0
	for _, l := range strings.Split(string(b), "\n") {
		if strings.HasPrefix(l, "model name") && model == "" {
			if i := strings.Index(l, ":"); i >= 0 {
				model = strings.TrimSpace(l[i+1:])
			}
		}
		if strings.HasPrefix(l, "processor") {
			n++
		}
	}
	return model, n
}

// orEmpty keeps JSON arrays as [] rather than null.
func orEmpty[T any](v []T) []T {
	if v == nil {
		return []T{}
	}
	return v
}

// worstDisk is the fullest real filesystem, in percent.
func worstDisk() float64 {
	w := 0.0
	for _, d := range diskUsage() {
		if d.Pct > w {
			w = d.Pct
		}
	}
	return w
}

// hottest is the highest temperature reported by any sensor, in °C.
func hottest() float64 {
	w := 0.0
	for _, t := range temperatures() {
		if t.C > w && t.C < 150 {
			w = t.C
		}
	}
	return round1(w)
}
