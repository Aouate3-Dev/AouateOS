package main

import (
	"encoding/json"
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

var (
	smartMu    sync.Mutex
	smartCache map[string]string
	smartAt    time.Time
)

// smartHealth asks smartctl for each whole disk's overall verdict (cached
// for 10 minutes; spinning disks can take a moment to answer).
func (s *Server) smartHealth() map[string]string {
	smartMu.Lock()
	defer smartMu.Unlock()
	if smartCache != nil && time.Since(smartAt) < 10*time.Minute {
		return smartCache
	}
	res := map[string]string{}
	out, err := s.cmd(10*time.Second, "lsblk", "-dn", "-o", "PATH,TYPE")
	if err == nil {
		for _, l := range strings.Split(out, "\n") {
			f := strings.Fields(l)
			if len(f) != 2 || f[1] != "disk" || !strings.HasPrefix(f[0], "/dev/") {
				continue
			}
			o, _ := s.cmd(15*time.Second, "smartctl", "-H", f[0])
			switch {
			case strings.Contains(o, "PASSED") || strings.Contains(o, ": OK"):
				res[f[0]] = "PASSED"
			case strings.Contains(o, "FAILED"):
				res[f[0]] = "FAILED"
			default:
				res[f[0]] = "unknown"
			}
		}
	}
	smartCache, smartAt = res, time.Now()
	return res
}
