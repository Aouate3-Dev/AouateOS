package main

import (
	"strings"
	"testing"
	"time"
)

const sataOK = `{"device":{"protocol":"ATA"},"rotation_rate":7200,"smart_status":{"passed":true},"temperature":{"current":38},"power_on_time":{"hours":12000},
"ata_smart_attributes":{"table":[{"id":5,"raw":{"value":0}},{"id":197,"raw":{"value":0}},{"id":198,"raw":{"value":0}},{"id":199,"raw":{"value":0}}]}}`

func TestParseSmartHealthyAndSick(t *testing.T) {
	now := time.Unix(1700000000, 0)
	d := parseSmart(sataOK, now)
	if d.Level != "ok" || d.TempC != 38 || d.Hours != 12000 || d.Proto != "ATA" || len(d.Notes) != 0 {
		t.Fatalf("healthy drive: %+v", d)
	}
	sick := strings.Replace(sataOK, `{"id":197,"raw":{"value":0}}`, `{"id":197,"raw":{"value":8}}`, 1)
	d = parseSmart(sick, now)
	if d.Level != "warn" || len(d.Notes) != 1 || !strings.Contains(d.Notes[0], "8 sectors") {
		t.Fatalf("pending sectors: %+v", d)
	}
	many := strings.Replace(sataOK, `{"id":5,"raw":{"value":0}}`, `{"id":5,"raw":{"value":250}}`, 1)
	if d = parseSmart(many, now); d.Level != "bad" {
		t.Fatalf("many remapped sectors should be bad: %+v", d)
	}
	failed := strings.Replace(sataOK, `"passed":true`, `"passed":false`, 1)
	if d = parseSmart(failed, now); d.Level != "bad" || d.Passed == nil || *d.Passed {
		t.Fatalf("failed drive: %+v", d)
	}
	hot := strings.Replace(sataOK, `"current":38`, `"current":62`, 1)
	if d = parseSmart(hot, now); d.Level != "bad" {
		t.Fatalf("62 C on a hard drive: %+v", d)
	}
	warm := strings.Replace(sataOK, `"current":38`, `"current":52`, 1)
	if d = parseSmart(warm, now); d.Level != "warn" {
		t.Fatalf("52 C on a hard drive: %+v", d)
	}
	ssd := strings.Replace(strings.Replace(sataOK, `"rotation_rate":7200`, `"rotation_rate":0`, 1), `"current":38`, `"current":55`, 1)
	if d = parseSmart(ssd, now); d.Level != "ok" {
		t.Fatalf("55 C on an SSD is fine: %+v", d)
	}
}

func TestParseSmartSASAndNVMe(t *testing.T) {
	now := time.Unix(1700000000, 0)
	sas := `{"device":{"protocol":"SCSI"},"rotation_rate":7200,"smart_status":{"passed":true},"temperature":{"current":34},"power_on_time":{"hours":900},
"scsi_grown_defect_list":3,"scsi_error_counter_log":{"read":{"total_uncorrected_errors":0},"write":{"total_uncorrected_errors":0},"verify":{"total_uncorrected_errors":0}}}`
	d := parseSmart(sas, now)
	if d.Proto != "SCSI" || d.Level != "warn" || len(d.Notes) != 1 || !strings.Contains(d.Notes[0], "grown-defect") {
		t.Fatalf("SAS grown defects: %+v", d)
	}
	clean := strings.Replace(sas, `"scsi_grown_defect_list":3`, `"scsi_grown_defect_list":0`, 1)
	if d = parseSmart(clean, now); d.Level != "ok" {
		t.Fatalf("clean SAS: %+v", d)
	}
	unc := strings.Replace(clean, `"read":{"total_uncorrected_errors":0}`, `"read":{"total_uncorrected_errors":4}`, 1)
	if d = parseSmart(unc, now); d.Level != "warn" {
		t.Fatalf("uncorrected errors: %+v", d)
	}
	nvme := `{"device":{"protocol":"NVMe"},"rotation_rate":0,"smart_status":{"passed":true},"temperature":{"current":40},"power_on_time":{"hours":100},
"nvme_smart_health_information_log":{"critical_warning":0,"percentage_used":95,"available_spare":100,"available_spare_threshold":10,"media_errors":0}}`
	if d = parseSmart(nvme, now); d.Level != "warn" || !strings.Contains(d.Notes[0], "95%") {
		t.Fatalf("worn NVMe: %+v", d)
	}
	spare := strings.Replace(strings.Replace(nvme, `"percentage_used":95`, `"percentage_used":5`, 1), `"available_spare":100`, `"available_spare":8`, 1)
	if d = parseSmart(spare, now); d.Level != "bad" {
		t.Fatalf("low spare: %+v", d)
	}
}

func TestParseSmartGarbage(t *testing.T) {
	for _, js := range []string{"", "not json", "{}", `{"smartctl":{"exit_status":2}}`} {
		if d := parseSmart(js, time.Now()); d.Level != "unknown" || d.Proto != "" {
			t.Errorf("%q -> %+v", js, d)
		}
	}
}

func TestSmartAlertsOncePerProblem(t *testing.T) {
	now := time.Unix(1700000000, 0)
	sent := map[string]time.Time{}
	info := map[string]smartDrive{
		"/dev/sda": {Level: "ok"},
		"/dev/sdb": {Level: "warn", Notes: []string{"3 defects"}},
		"/dev/sdc": {Level: "bad", Notes: []string{"failing"}},
	}
	msgs := smartAlerts(info, sent, now)
	if len(msgs) != 2 {
		t.Fatalf("want 2 messages, got %v", msgs)
	}
	for _, m := range msgs {
		if strings.Contains(m.Title, "sdc") && m.Prio != "urgent" {
			t.Errorf("failing drive should be urgent: %+v", m)
		}
	}
	if m := smartAlerts(info, sent, now.Add(time.Hour)); len(m) != 0 {
		t.Errorf("repeated within a week: %v", m)
	}
	if m := smartAlerts(info, sent, now.Add(8*24*time.Hour)); len(m) != 2 {
		t.Errorf("not repeated after a week: %v", m)
	}
	// the problem goes away, then comes back: reported again
	info["/dev/sdb"] = smartDrive{Level: "ok"}
	smartAlerts(info, sent, now.Add(9*24*time.Hour))
	info["/dev/sdb"] = smartDrive{Level: "warn", Notes: []string{"3 defects"}}
	if m := smartAlerts(info, sent, now.Add(9*24*time.Hour+time.Minute)); len(m) != 1 {
		t.Errorf("returning problem: %v", m)
	}
}
