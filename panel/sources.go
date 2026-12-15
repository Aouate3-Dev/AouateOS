package main

import (
	"net/http"
	"regexp"
	"strings"
	"time"
)

const sourcesTool = "/usr/sbin/aouateos-sources"

var (
	sourcesMirrorRE = regexp.MustCompile(`^https?://[A-Za-z0-9][A-Za-z0-9.-]*(:[0-9]{1,5})?(/[A-Za-z0-9._~/+-]*)?$`)
	sourcesFileRE   = regexp.MustCompile(`^[A-Za-z0-9][A-Za-z0-9._-]*\.(sources|list)$`)
)

type sourceEntry struct {
	Name    string `json:"name"`
	Enabled bool   `json:"enabled"`
	URL     string `json:"url"`
}

// parseSources reads the key=value lines printed by aouateos-sources status.
func parseSources(out string) map[string]any {
	res := map[string]any{"format": "none", "components": []string{}, "mirror": "", "backports": "off", "sources": []sourceEntry{}}
	comps := []string{}
	srcs := []sourceEntry{}
	for _, l := range strings.Split(out, "\n") {
		k, v, ok := strings.Cut(l, "=")
		if !ok {
			continue
		}
		switch k {
		case "format", "mirror", "backports":
			res[k] = v
		case "components":
			comps = strings.Fields(v)
		case "source":
			f := strings.SplitN(v, "|", 3)
			if len(f) == 3 {
				srcs = append(srcs, sourceEntry{Name: f[0], Enabled: f[1] == "yes", URL: f[2]})
			}
		}
	}
	res["components"] = comps
	res["sources"] = srcs
	return res
}

func (s *Server) handleSources(w http.ResponseWriter, r *http.Request, ss *session) {
	out, err := s.cmd(20*time.Second, sourcesTool, "status")
	res := parseSources(out)
	if err != nil {
		res["error"] = err.Error()
	}
	writeJSON(w, 200, res)
}

// handleSourcesSet validates the request, then runs the tool as a job (it
// runs apt-get update to check the change, which can take a while).
func (s *Server) handleSourcesSet(w http.ResponseWriter, r *http.Request, ss *session) {
	var in struct{ Action, Name, Value string }
	if !readJSON(w, r, &in) {
		return
	}
	onOff := in.Value == "on" || in.Value == "off"
	switch in.Action {
	case "component":
		if (in.Name == "contrib" || in.Name == "non-free" || in.Name == "non-free-firmware") && onOff {
			s.startJob(w, r, ss, "sources", "Software sources: "+in.Name+" "+in.Value, sourcesTool, "component", in.Name, in.Value)
			return
		}
	case "mirror":
		if in.Value == "default" || sourcesMirrorRE.MatchString(in.Value) {
			s.startJob(w, r, ss, "sources", "Software sources: mirror", sourcesTool, "mirror", in.Value)
			return
		}
	case "backports":
		if onOff {
			s.startJob(w, r, ss, "sources", "Software sources: backports "+in.Value, sourcesTool, "backports", in.Value)
			return
		}
	case "source":
		if sourcesFileRE.MatchString(in.Name) && onOff {
			s.startJob(w, r, ss, "sources", "Software sources: "+in.Name+" "+in.Value, sourcesTool, "source", in.Name, in.Value)
			return
		}
	case "convert":
		s.startJob(w, r, ss, "sources", "Software sources: convert to the modern format", sourcesTool, "convert")
		return
	case "refresh":
		s.startJob(w, r, ss, "sources", "Refresh package lists", sourcesTool, "refresh")
		return
	}
	fail(w, 400, "unknown setting or value")
}
