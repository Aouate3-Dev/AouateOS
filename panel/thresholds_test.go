package main

import (
	"testing"
	"time"
)

func TestAlerterDebounceRepeatAndRearm(t *testing.T) {
	a := newAlerter()
	t0 := time.Unix(1_700_000_000, 0)
	disks := func(p float64) []diskUse { return []diskUse{{Mount: "/", Pct: p}} }
	n := func(p float64, at time.Duration) int { return len(a.evalAlerts(disks(p), nil, t0.Add(at))) }
	if n(95, 0) != 0 {
		t.Fatal("one reading over the limit must not alert")
	}
	if n(95, 5*time.Minute) != 1 {
		t.Fatal("second consecutive reading should alert")
	}
	if n(96, 10*time.Minute) != 0 || n(96, 23*time.Hour) != 0 {
		t.Fatal("must not repeat within a day")
	}
	if n(96, 25*time.Hour) != 1 {
		t.Fatal("should repeat after a day")
	}
	if n(87, 26*time.Hour) != 0 || n(95, 27*time.Hour) != 0 {
		t.Fatal("a dip that stays above the re-arm level must not reset the alert")
	}
	n(50, 28*time.Hour) // drops well below: re-arm
	if n(95, 29*time.Hour) != 0 || n(95, 30*time.Hour) != 1 {
		t.Fatal("after clearing, needs two fresh readings again")
	}
}

func TestAlerterTemperature(t *testing.T) {
	a := newAlerter()
	now := time.Unix(1_700_000_000, 0)
	temps := []temp{{Label: "CPU", C: 70}, {Label: "NVMe", C: 90}, {Label: "bogus", C: 900}}
	a.evalAlerts(nil, temps, now)
	m := a.evalAlerts(nil, temps, now.Add(5*time.Minute))
	if len(m) != 1 || m[0].Title != "System running hot" {
		t.Fatalf("got %+v", m)
	}
}

func TestHistoryKeepsWorstDiskAndTemp(t *testing.T) {
	m := newMetrics()
	t0 := time.Unix(1_700_000_040, 0)
	c, mem := 1.0, 2.0
	m.addLong(t0, &c, &mem, nil, nil, 50, 60)
	m.addLong(t0.Add(3*time.Second), &c, &mem, nil, nil, 0, 0)
	m.addLong(t0.Add(30*time.Second), &c, &mem, nil, nil, 52, 71)
	m.addLong(t0.Add(70*time.Second), &c, &mem, nil, nil, 0, 0)
	if len(m.long) != 1 || m.long[0].Disk != 52 || m.long[0].Temp != 71 {
		t.Fatalf("got %+v", m.long)
	}
}
