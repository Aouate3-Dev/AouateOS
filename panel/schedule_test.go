package main

import "testing"

func TestParseTasks(t *testing.T) {
	out := "task=0a1b2c3d|Nightly check|daily 03:30|on|Tue 2026-12-15 03:30:00 PST|success, Mon 2026-12-14 03:30:01 PST\n" +
		"task=zzzz|bad id|daily 03:30|on|x|y\n" +
		"task=11223344|Boot job|boot|off||never run\nnoise\n"
	ts := parseTasks(out)
	if len(ts) != 2 {
		t.Fatalf("want 2 valid tasks, got %v", ts)
	}
	if ts[0].Name != "Nightly check" || !ts[0].On || ts[0].Last != "success, Mon 2026-12-14 03:30:01 PST" {
		t.Fatalf("bad first task: %+v", ts[0])
	}
	if ts[1].On || ts[1].Next != "" {
		t.Fatalf("bad second task: %+v", ts[1])
	}
}
