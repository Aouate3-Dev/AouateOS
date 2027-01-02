package main

import (
	"fmt"
	"time"
)

// Threshold alerts: a phone/journal message when a disk stays nearly full or the
// machine stays hot. Each condition must hold for a few checks in a row before
// anything is sent, is then repeated at most once a day, and re-arms once the
// value has dropped well below the limit.
const (
	alertDiskPct     = 90.0
	alertTempC       = 85.0
	alertCheckEvery  = 5 * time.Minute
	alertNeedChecks  = 2 // consecutive checks over the limit (~10 minutes)
	alertRepeatAfter = 24 * time.Hour
)

type alertState struct {
	over  int
	sent  bool
	lastT time.Time
}

type alerter struct{ st map[string]*alertState }

func newAlerter() *alerter { return &alerter{st: map[string]*alertState{}} }

// check reports whether to send a message for key now. value/limit say whether it is
// over; clear is the value below which the key re-arms.
func (a *alerter) check(key string, value, limit, clear float64, now time.Time) bool {
	s := a.st[key]
	if s == nil {
		s = &alertState{}
		a.st[key] = s
	}
	switch {
	case value >= limit:
		s.over++
		if s.over >= alertNeedChecks && (!s.sent || now.Sub(s.lastT) >= alertRepeatAfter) {
			s.sent, s.lastT = true, now
			return true
		}
	case value < clear:
		*s = alertState{}
	}
	return false
}

type alertMsg struct{ Title, Body, Prio string }

// evalAlerts looks at current disks and temperature and returns messages to send.
func (a *alerter) evalAlerts(disks []diskUse, temps []temp, now time.Time) []alertMsg {
	var out []alertMsg
	for _, d := range disks {
		if a.check("disk:"+d.Mount, d.Pct, alertDiskPct, alertDiskPct-5, now) {
			out = append(out, alertMsg{"Disk almost full", fmt.Sprintf("%s is %.0f%% full.", d.Mount, d.Pct), "high"})
		}
	}
	hot, label := 0.0, ""
	for _, t := range temps {
		if t.C > hot && t.C < 150 {
			hot, label = t.C, t.Label
		}
	}
	if a.check("temp", hot, alertTempC, alertTempC-10, now) {
		out = append(out, alertMsg{"System running hot", fmt.Sprintf("%s has been at %.0f °C for a while.", label, hot), "high"})
	}
	return out
}

func (s *Server) alertLoop() {
	a := newAlerter()
	smartSent := map[string]time.Time{}
	time.Sleep(time.Minute)
	for {
		msgs := a.evalAlerts(diskUsage(), temperatures(), time.Now())
		msgs = append(msgs, smartAlerts(s.smartInfo(), smartSent, time.Now())...)
		for _, m := range msgs {
			_, _ = s.cmd(15*time.Second, notifyTool, "-p", m.Prio, m.Title, m.Body)
		}
		time.Sleep(alertCheckEvery)
	}
}
