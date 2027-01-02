package main

import (
	"encoding/json"
	"fmt"
	"strings"
	"sync"
	"time"
)

type rawJSON string

func (r rawJSON) MarshalJSON() ([]byte, error) {
	if !json.Valid([]byte(r)) {
		return []byte("null"), nil
	}
	return []byte(r), nil
}

// smartDrive is what the Disks page shows for one whole drive: an overall level, the numbers worth
// looking at (temperature, hours) and a plain-language note for anything that is off. It is read with
// smartctl's "-n standby", so a sleeping drive is never woken just to be looked at.
type smartDrive struct {
	Level  string   `json:"level"` // ok, warn, bad, asleep, unknown
	Passed *bool    `json:"passed,omitempty"`
	TempC  int      `json:"tempC,omitempty"`
	Hours  int      `json:"hours,omitempty"`
	Proto  string   `json:"proto,omitempty"` // ATA, SCSI (SAS), NVMe
	Notes  []string `json:"notes,omitempty"`
	Asleep bool     `json:"asleep,omitempty"`
	At     int64    `json:"at,omitempty"`
}

var (
	smartMu    sync.Mutex
	smartCache map[string]smartDrive
	smartAt    time.Time
)

func worse(a, b string) string {
	rank := map[string]int{"": 0, "ok": 1, "unknown": 1, "warn": 2, "bad": 3}
	if rank[b] > rank[a] {
		return b
	}
	return a
}

// parseSmart turns `smartctl -a -j` output into a summary. Works for SATA (ATA), SAS/SCSI and NVMe.
func parseSmart(js string, now time.Time) smartDrive {
	var r struct {
		Device struct {
			Protocol string `json:"protocol"`
		} `json:"device"`
		RotationRate int `json:"rotation_rate"`
		SmartStatus  *struct {
			Passed bool `json:"passed"`
		} `json:"smart_status"`
		Temperature struct {
			Current int `json:"current"`
		} `json:"temperature"`
		PowerOnTime struct {
			Hours int `json:"hours"`
		} `json:"power_on_time"`
		ATA struct {
			Table []struct {
				ID  int `json:"id"`
				Raw struct {
					Value int64 `json:"value"`
				} `json:"raw"`
			} `json:"table"`
		} `json:"ata_smart_attributes"`
		GrownDefects *int64 `json:"scsi_grown_defect_list"`
		SCSIErrors   struct {
			Read struct {
				Total int64 `json:"total_uncorrected_errors"`
			} `json:"read"`
			Write struct {
				Total int64 `json:"total_uncorrected_errors"`
			} `json:"write"`
			Verify struct {
				Total int64 `json:"total_uncorrected_errors"`
			} `json:"verify"`
		} `json:"scsi_error_counter_log"`
		NVMe *struct {
			CriticalWarning int   `json:"critical_warning"`
			PercentageUsed  int   `json:"percentage_used"`
			AvailableSpare  int   `json:"available_spare"`
			SpareThreshold  int   `json:"available_spare_threshold"`
			MediaErrors     int64 `json:"media_errors"`
		} `json:"nvme_smart_health_information_log"`
	}
	d := smartDrive{Level: "unknown", At: now.Unix()}
	if json.Unmarshal([]byte(js), &r) != nil || r.Device.Protocol == "" {
		return d
	}
	d.Proto = r.Device.Protocol
	d.TempC, d.Hours = r.Temperature.Current, r.PowerOnTime.Hours
	level := "ok"
	note := func(l, msg string) { level = worse(level, l); d.Notes = append(d.Notes, msg) }
	if r.SmartStatus != nil {
		p := r.SmartStatus.Passed
		d.Passed = &p
		if !p {
			note("bad", "The drive's own health check says it is failing. Back up its data and replace it.")
		}
	} else {
		level = "unknown"
	}
	for _, a := range r.ATA.Table {
		v := a.Raw.Value
		switch {
		case a.ID == 197 && v > 0:
			note("warn", fmt.Sprintf("%d sectors are waiting to be re-read (a sign the surface is wearing).", v))
		case a.ID == 198 && v > 0:
			note("warn", fmt.Sprintf("%d sectors could not be read or fixed.", v))
		case a.ID == 5 && v > 0:
			l := "warn"
			if v >= 100 {
				l = "bad"
			}
			note(l, fmt.Sprintf("%d sectors have been remapped to spares.", v))
		case a.ID == 187 && v > 0:
			note("warn", fmt.Sprintf("%d reads could not be corrected.", v))
		case a.ID == 199 && v > 0:
			note("warn", fmt.Sprintf("%d transfer errors between the drive and the controller (check the cable or bay).", v))
		}
	}
	if r.GrownDefects != nil && *r.GrownDefects > 0 {
		note("warn", fmt.Sprintf("%d defects have been added to the drive's grown-defect list.", *r.GrownDefects))
	}
	if n := r.SCSIErrors.Read.Total + r.SCSIErrors.Write.Total + r.SCSIErrors.Verify.Total; n > 0 {
		note("warn", fmt.Sprintf("%d errors the drive could not correct (read, write or verify).", n))
	}
	if n := r.NVMe; n != nil {
		if n.CriticalWarning != 0 {
			note("bad", "The drive reports a critical warning.")
		}
		if n.PercentageUsed >= 90 {
			note("warn", fmt.Sprintf("%d%% of the drive's rated life is used.", n.PercentageUsed))
		}
		if n.SpareThreshold > 0 && n.AvailableSpare <= n.SpareThreshold {
			note("bad", "The spare area is nearly used up.")
		}
		if n.MediaErrors > 0 {
			note("warn", fmt.Sprintf("%d media errors.", n.MediaErrors))
		}
	}
	warnT, badT := 50, 60
	if r.RotationRate == 0 { // SSD / NVMe
		warnT, badT = 70, 80
	}
	switch {
	case d.TempC >= badT:
		note("bad", fmt.Sprintf("Running very hot (%d °C).", d.TempC))
	case d.TempC >= warnT:
		note("warn", fmt.Sprintf("Running hot (%d °C).", d.TempC))
	}
	d.Level = level
	return d
}

// smartAlerts returns messages for drives that have a problem now. sent remembers what was already
// reported (drive + note) so a note is sent once, then again after a week if it is still there.
func smartAlerts(info map[string]smartDrive, sent map[string]time.Time, now time.Time) []alertMsg {
	var out []alertMsg
	for dev, d := range info {
		if d.Level != "warn" && d.Level != "bad" {
			continue
		}
		for _, n := range d.Notes {
			key := dev + "|" + n
			if t, ok := sent[key]; ok && now.Sub(t) < 7*24*time.Hour {
				continue
			}
			sent[key] = now
			prio, title := "high", "Drive warning: "+dev
			if d.Level == "bad" {
				prio, title = "urgent", "Drive problem: "+dev
			}
			out = append(out, alertMsg{title, n, prio})
		}
	}
	for k := range sent { // forget notes that went away, so a return is reported again
		dev, note, _ := strings.Cut(k, "|")
		if d, ok := info[dev]; ok && d.Level != "asleep" {
			found := false
			for _, n := range d.Notes {
				found = found || n == note
			}
			if !found {
				delete(sent, k)
			}
		}
	}
	return out
}

// smartInfo reads every whole drive (cached for 10 minutes; a sleeping drive is left asleep and keeps
// its last known numbers).
func (s *Server) smartInfo() map[string]smartDrive {
	smartMu.Lock()
	defer smartMu.Unlock()
	if smartCache != nil && time.Since(smartAt) < 10*time.Minute {
		return smartCache
	}
	res := map[string]smartDrive{}
	out, err := s.cmd(10*time.Second, "lsblk", "-dn", "-o", "PATH,TYPE")
	if err == nil {
		for _, l := range strings.Split(out, "\n") {
			f := strings.Fields(l)
			if len(f) != 2 || f[1] != "disk" || !strings.HasPrefix(f[0], "/dev/") {
				continue
			}
			o, _ := s.cmd(25*time.Second, "smartctl", "-a", "-j", "-n", "standby", f[0])
			d := parseSmart(o, time.Now())
			if d.Proto == "" && (strings.Contains(strings.ToLower(o), "standby") || strings.Contains(strings.ToLower(o), "low power")) {
				prev := smartCache[f[0]] // keep the last known numbers and level
				prev.Asleep = true
				if prev.Proto == "" {
					prev.Level = "asleep"
				}
				d = prev
			}
			res[f[0]] = d
		}
	}
	smartCache, smartAt = res, time.Now()
	return res
}
