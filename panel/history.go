package main

import (
	"encoding/json"
	"net/http"
	"os"
	"path/filepath"
	"time"
)

// Long-term history: one averaged point per minute, kept for a week and
// saved to disk every few minutes so a restart doesn't blank the charts.
const (
	histKeep     = 7 * 24 * 60
	histMaxShown = 240
)

type histPoint struct {
	T   int64   `json:"t"` // unix seconds, start of the minute
	CPU float64 `json:"cpu"`
	Mem float64 `json:"mem"`
	Rx  float64 `json:"rx"`
	Tx  float64 `json:"tx"`
	// Disk is the fullest real filesystem (percent); Temp is the hottest sensor (°C).
	// Both are 0 when unknown, and older saved history simply lacks them.
	Disk float64 `json:"disk,omitempty"`
	Temp float64 `json:"temp,omitempty"`
}

// minuteAcc averages the 3-second samples that fall in one minute.
type minuteAcc struct {
	min              int64
	cpu, mem, rx, tx float64
	nCPU, nMem, nNet int
	disk, temp       float64 // worst value seen this minute
}

func (m *metrics) addLong(now time.Time, cpu, mem, rx, tx *float64, disk, temp float64) {
	min := now.Unix() / 60 * 60
	if m.acc.min != 0 && m.acc.min != min {
		m.flushAcc()
	}
	m.acc.min = min
	if disk > m.acc.disk {
		m.acc.disk = disk
	}
	if temp > m.acc.temp {
		m.acc.temp = temp
	}
	if cpu != nil {
		m.acc.cpu += *cpu
		m.acc.nCPU++
	}
	if mem != nil {
		m.acc.mem += *mem
		m.acc.nMem++
	}
	if rx != nil && tx != nil {
		m.acc.rx += *rx
		m.acc.tx += *tx
		m.acc.nNet++
	}
}

func (m *metrics) flushAcc() {
	a := m.acc
	m.acc = minuteAcc{}
	if a.min == 0 || (a.nCPU == 0 && a.nMem == 0 && a.nNet == 0 && a.disk == 0 && a.temp == 0) {
		return
	}
	p := histPoint{T: a.min, Disk: a.disk, Temp: a.temp}
	if a.nCPU > 0 {
		p.CPU = round1(a.cpu / float64(a.nCPU))
	}
	if a.nMem > 0 {
		p.Mem = round1(a.mem / float64(a.nMem))
	}
	if a.nNet > 0 {
		p.Rx, p.Tx = a.rx/float64(a.nNet), a.tx/float64(a.nNet)
	}
	m.long = append(m.long, p)
	if len(m.long) > histKeep {
		m.long = m.long[len(m.long)-histKeep:]
	}
}

func (m *metrics) loadLong(path string) {
	b, err := os.ReadFile(path)
	if err != nil {
		return
	}
	var pts []histPoint
	if json.Unmarshal(b, &pts) != nil {
		return
	}
	cut := time.Now().Add(-7 * 24 * time.Hour).Unix()
	m.mu.Lock()
	defer m.mu.Unlock()
	for _, p := range pts {
		if p.T >= cut {
			m.long = append(m.long, p)
		}
	}
	if len(m.long) > histKeep {
		m.long = m.long[len(m.long)-histKeep:]
	}
}

func (m *metrics) saveLong(path string) error {
	m.mu.Lock()
	b, err := json.Marshal(m.long)
	m.mu.Unlock()
	if err != nil {
		return err
	}
	tmp := path + ".tmp"
	if err := os.WriteFile(tmp, b, 0o600); err != nil {
		return err
	}
	return os.Rename(tmp, path)
}

var histRanges = map[string]time.Duration{
	"1h": time.Hour, "6h": 6 * time.Hour, "24h": 24 * time.Hour, "7d": 7 * 24 * time.Hour,
}

// downsample averages points into at most max buckets of equal time width.
func downsample(pts []histPoint, from, to int64, max int) []histPoint {
	span := to - from
	if span <= 0 || max <= 0 {
		return []histPoint{}
	}
	width := (span + int64(max) - 1) / int64(max)
	if width < 60 {
		width = 60
	}
	type acc struct {
		histPoint
		n int
	}
	buckets := map[int64]*acc{}
	var order []int64
	for _, p := range pts {
		if p.T < from || p.T > to {
			continue
		}
		k := from + (p.T-from)/width*width
		b := buckets[k]
		if b == nil {
			b = &acc{}
			b.T = k
			buckets[k] = b
			order = append(order, k)
		}
		b.CPU += p.CPU
		b.Mem += p.Mem
		b.Rx += p.Rx
		b.Tx += p.Tx
		if p.Disk > b.Disk {
			b.Disk = p.Disk
		}
		if p.Temp > b.Temp {
			b.Temp = p.Temp
		}
		b.n++
	}
	out := make([]histPoint, 0, len(order))
	for _, k := range order {
		b := buckets[k]
		n := float64(b.n)
		out = append(out, histPoint{T: k, CPU: round1(b.CPU / n), Mem: round1(b.Mem / n), Rx: b.Rx / n, Tx: b.Tx / n, Disk: b.Disk, Temp: b.Temp})
	}
	return out
}

func (s *Server) handleHistory(w http.ResponseWriter, r *http.Request, ss *session) {
	rng := r.URL.Query().Get("range")
	d, ok := histRanges[rng]
	if !ok {
		rng, d = "1h", time.Hour
	}
	s.metrics.mu.Lock()
	pts := append([]histPoint{}, s.metrics.long...)
	s.metrics.mu.Unlock()
	now := time.Now().Unix()
	writeJSON(w, 200, map[string]any{"range": rng, "from": now - int64(d.Seconds()), "to": now,
		"points": downsample(pts, now-int64(d.Seconds()), now, histMaxShown)})
}

func historyFile(state string) string { return filepath.Join(state, "metrics-history.json") }
