package main

import (
	"net/http"
	"path/filepath"
	"testing"
	"time"
)

func TestDownsampleAndHistoryAPI(t *testing.T) {
	var pts []histPoint
	base := time.Now().Add(-3*time.Hour).Unix() / 60 * 60
	for i := 0; i < 180; i++ {
		pts = append(pts, histPoint{T: base + int64(i)*60, CPU: float64(i % 100), Mem: 50, Rx: 1000, Tx: 10})
	}
	out := downsample(pts, base, base+180*60, 20)
	if len(out) == 0 || len(out) > 20 {
		t.Fatalf("got %d buckets", len(out))
	}
	if out[0].Mem != 50 || out[0].Rx != 1000 {
		t.Errorf("averages wrong: %+v", out[0])
	}
	if len(downsample(pts, 10, 5, 20)) != 0 {
		t.Error("empty range should give no points")
	}
}

func TestHistoryAccumulateSaveLoad(t *testing.T) {
	m := newMetrics()
	c, mem, rx, tx := 10.0, 40.0, 500.0, 50.0
	t0 := time.Unix(1_800_000_000, 0)
	m.addLong(t0, &c, &mem, &rx, &tx, 0, 0)
	c2 := 30.0
	m.addLong(t0.Add(3*time.Second), &c2, &mem, &rx, &tx, 0, 0)
	m.addLong(t0.Add(70*time.Second), &c, &mem, &rx, &tx, 0, 0) // next minute flushes the first
	if len(m.long) != 1 || m.long[0].CPU != 20 || m.long[0].Mem != 40 {
		t.Fatalf("flush wrong: %+v", m.long)
	}
	// Points older than a week are dropped on load; recent ones survive a restart.
	m.long = []histPoint{{T: time.Now().Add(-8 * 24 * time.Hour).Unix(), CPU: 1}, {T: time.Now().Add(-time.Hour).Unix(), CPU: 2}}
	path := filepath.Join(t.TempDir(), "h.json")
	if err := m.saveLong(path); err != nil {
		t.Fatal(err)
	}
	m2 := newMetrics()
	m2.loadLong(path)
	if len(m2.long) != 1 || m2.long[0].CPU != 2 {
		t.Errorf("load: %+v", m2.long)
	}
	m3 := newMetrics()
	m3.loadLong(filepath.Join(t.TempDir(), "missing.json")) // must not panic
}

func TestHistoryEndpointNeedsLogin(t *testing.T) {
	s, _ := testServer(t)
	w := do(s.routes(), "GET", "/api/metrics/history?range=24h", "", nil, nil)
	if w.Code != http.StatusUnauthorized {
		t.Errorf("want 401, got %d", w.Code)
	}
}
