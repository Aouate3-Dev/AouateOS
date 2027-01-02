package main

import (
	"encoding/binary"
	"encoding/json"
	"errors"
	"net/http"
	"net/netip"
	"os"
	"regexp"
	"strconv"
	"strings"
	"time"
)

// The LAN is a bridge (br0) run by systemd-networkd or NetworkManager.
// /usr/sbin/aouateos-net knows which and changes it; this file shows the
// state and passes validated changes to it.

const netTool = "/usr/sbin/aouateos-net"

type netIface struct {
	Name   string   `json:"name"`
	Kind   string   `json:"kind"`
	State  string   `json:"state"`
	MAC    string   `json:"mac"`
	Master string   `json:"master,omitempty"`
	Addrs  []string `json:"addrs"`
}

func ifaceKind(name string) string {
	base := "/sys/class/net/" + name
	switch {
	case fileExists(base + "/bridge"):
		return "bridge"
	case fileExists(base + "/wireless"), fileExists(base + "/phy80211"):
		return "wifi"
	case fileExists(base + "/device"):
		return "ethernet"
	}
	return "virtual"
}

// parseIfaces reads `ip -j addr show`.
func parseIfaces(js string) []netIface {
	var raw []struct {
		Ifname    string `json:"ifname"`
		Operstate string `json:"operstate"`
		Address   string `json:"address"`
		Master    string `json:"master"`
		AddrInfo  []struct {
			Local     string `json:"local"`
			Prefixlen int    `json:"prefixlen"`
			Scope     string `json:"scope"`
		} `json:"addr_info"`
	}
	res := []netIface{}
	if json.Unmarshal([]byte(js), &raw) != nil {
		return res
	}
	for _, r := range raw {
		if r.Ifname == "lo" {
			continue
		}
		it := netIface{Name: r.Ifname, Kind: ifaceKind(r.Ifname), State: strings.ToLower(r.Operstate), MAC: r.Address, Master: r.Master, Addrs: []string{}}
		for _, a := range r.AddrInfo {
			if a.Scope == "global" {
				it.Addrs = append(it.Addrs, a.Local+"/"+strconv.Itoa(a.Prefixlen))
			}
		}
		res = append(res, it)
	}
	return res
}

// resolvers lists the DNS servers this server itself uses.
func resolvers() []string {
	res := []string{}
	for _, f := range []string{"/run/systemd/resolve/resolv.conf", "/etc/resolv.conf"} {
		b, err := os.ReadFile(f)
		if err != nil {
			continue
		}
		for _, l := range strings.Split(string(b), "\n") {
			fl := strings.Fields(l)
			if len(fl) == 2 && fl[0] == "nameserver" && !strings.HasPrefix(fl[1], "127.") && fl[1] != "::1" {
				res = append(res, fl[1])
			}
		}
		if len(res) > 0 {
			break
		}
	}
	return res
}

func (s *Server) handleNetwork(w http.ResponseWriter, r *http.Request, ss *session) {
	cfg := map[string]string{}
	if out, err := s.cmd(10*time.Second, netTool, "status"); err == nil {
		for _, l := range strings.Split(out, "\n") {
			if k, v, ok := strings.Cut(l, "="); ok {
				cfg[k] = strings.TrimSpace(v)
			}
		}
	}
	pending, _ := strconv.Atoi(cfg["pending"])
	if tp, _ := strconv.Atoi(cfg["team_pending"]); tp > pending {
		pending = tp
	}
	res := map[string]any{
		"backend":     cfg["backend"],
		"mode":        cfg["mode"],
		"address":     cfg["address"],
		"gateway":     cfg["gateway"],
		"dns":         strings.Fields(cfg["dns"]),
		"nmInstalled": cfg["nm_installed"] == "yes",
		"pending":     pending,
		"resolvers":   resolvers(),
		"ifaces":      []netIface{},
		"routeVia":    "",
		"team":        teamInfo(cfg),
	}
	if out, err := s.cmd(10*time.Second, "ip", "-j", "addr", "show"); err == nil {
		res["ifaces"] = parseIfaces(out)
	}
	if out, err := s.cmd(10*time.Second, "ip", "-j", "route", "show", "default"); err == nil {
		var rt []struct {
			Gateway string `json:"gateway"`
			Dev     string `json:"dev"`
		}
		if json.Unmarshal([]byte(out), &rt) == nil && len(rt) > 0 {
			res["routeVia"] = rt[0].Gateway
			res["routeDev"] = rt[0].Dev
		}
	}
	writeJSON(w, 200, res)
}

// checkStatic validates a fixed-address setting and returns the DNS list.
func checkStatic(addr, gw, dns string) ([]string, error) {
	p, err := netip.ParsePrefix(strings.TrimSpace(addr))
	if err != nil || !p.Addr().Is4() || p.Bits() < 8 || p.Bits() > 30 {
		return nil, errors.New("address must look like 192.168.1.20/24")
	}
	a := p.Addr()
	if a.IsLoopback() || a.IsMulticast() || a.IsUnspecified() || a.IsLinkLocalUnicast() {
		return nil, errors.New("that isn't a usable LAN address")
	}
	g, err := netip.ParseAddr(strings.TrimSpace(gw))
	if err != nil || !g.Is4() {
		return nil, errors.New("gateway must be an IPv4 address like 192.168.1.1")
	}
	if !p.Masked().Contains(g) {
		return nil, errors.New("the gateway is not inside the address's network")
	}
	if g == a {
		return nil, errors.New("the gateway can't be this server's own address")
	}
	// Network and broadcast addresses can't belong to a host.
	b4 := a.As4()
	u := binary.BigEndian.Uint32(b4[:])
	mask := ^uint32(0) << (32 - p.Bits())
	if u&^mask == 0 {
		return nil, errors.New("that is the network's own address; pick a host address")
	}
	if u&^mask == ^mask {
		return nil, errors.New("that is the network's broadcast address; pick a host address")
	}
	var list []string
	for _, f := range strings.FieldsFunc(dns, func(r rune) bool { return r == ' ' || r == ',' || r == '\t' }) {
		d, err := netip.ParseAddr(f)
		if err != nil || !d.Is4() {
			return nil, errors.New("DNS servers must be IPv4 addresses like 1.1.1.1")
		}
		list = append(list, d.String())
	}
	if len(list) < 1 || len(list) > 3 {
		return nil, errors.New("give 1 to 3 DNS servers")
	}
	return list, nil
}

const netTryAfter = 90

func (s *Server) handleNetworkSet(w http.ResponseWriter, r *http.Request, ss *session) {
	var in struct{ Mode, Address, Gateway, DNS string }
	if !readJSON(w, r, &in) {
		return
	}
	args := []string{"set", "--try", strconv.Itoa(netTryAfter)}
	switch in.Mode {
	case "dhcp":
		args = append(args, "dhcp")
	case "static":
		dns, err := checkStatic(in.Address, in.Gateway, in.DNS)
		if err != nil {
			fail(w, 400, err.Error())
			return
		}
		args = append(args, "static", strings.TrimSpace(in.Address), strings.TrimSpace(in.Gateway), strings.Join(dns, " "))
	default:
		fail(w, 400, "mode must be dhcp or static")
		return
	}
	s.audit(ss, r, "network set "+in.Mode+" "+in.Address)
	out, err := s.cmd(20*time.Second, netTool, args...)
	if err != nil {
		fail(w, 500, err.Error())
		return
	}
	writeJSON(w, 200, map[string]any{"message": strings.TrimSpace(out), "seconds": netTryAfter})
}

func (s *Server) handleNetworkConfirm(w http.ResponseWriter, r *http.Request, ss *session) {
	s.audit(ss, r, "network confirm")
	if _, err := s.cmd(15*time.Second, netTool, "confirm"); err != nil {
		fail(w, 500, err.Error())
		return
	}
	writeJSON(w, 200, map[string]bool{"ok": true})
}

func (s *Server) handleNetworkRevert(w http.ResponseWriter, r *http.Request, ss *session) {
	s.audit(ss, r, "network revert")
	if _, err := s.cmd(60*time.Second, netTool, "revert"); err != nil {
		fail(w, 500, err.Error())
		return
	}
	writeJSON(w, 200, map[string]bool{"ok": true})
}

func (s *Server) handleNetworkBackend(w http.ResponseWriter, r *http.Request, ss *session) {
	var in struct{ Backend string }
	if !readJSON(w, r, &in) {
		return
	}
	if in.Backend != "networkmanager" && in.Backend != "networkd" {
		fail(w, 400, "backend must be networkmanager or networkd")
		return
	}
	s.audit(ss, r, "network backend "+in.Backend)
	out, err := s.cmd(30*time.Second, netTool, "use", in.Backend, "--detach")
	if err != nil {
		fail(w, 500, err.Error())
		return
	}
	writeJSON(w, 200, map[string]string{"message": strings.TrimSpace(out)})
}

// ---- NIC teaming (a bond under br0) ----

var teamModes = map[string]string{
	"active-backup": "Failover (works with any switch)",
	"balance-alb":   "Failover + load balancing (works with any switch)",
	"802.3ad":       "LACP / link aggregation (the switch must be set up for it)",
}

var nicNameRe = regexp.MustCompile(`^[a-z0-9][a-z0-9_.-]{0,14}$`)

type teamPort struct {
	Name   string `json:"name"`
	Up     bool   `json:"up"`
	Speed  string `json:"speed,omitempty"`
	Active bool   `json:"active,omitempty"`
}

// parseBonding reads /proc/net/bonding/bond0.
func parseBonding(txt string) (mode string, ports []teamPort) {
	active := ""
	var cur *teamPort
	for _, l := range strings.Split(txt, "\n") {
		k, v, ok := strings.Cut(l, ":")
		if !ok {
			continue
		}
		k, v = strings.TrimSpace(k), strings.TrimSpace(v)
		switch k {
		case "Bonding Mode":
			mode = v
		case "Currently Active Slave":
			active = v
		case "Slave Interface":
			ports = append(ports, teamPort{Name: v})
			cur = &ports[len(ports)-1]
		case "MII Status":
			if cur != nil {
				cur.Up = v == "up"
			}
		case "Speed":
			if cur != nil && v != "Unknown" {
				cur.Speed = v
			}
		}
	}
	for i := range ports {
		ports[i].Active = ports[i].Name == active
	}
	return
}

func teamInfo(cfg map[string]string) map[string]any {
	t := map[string]any{"enabled": cfg["team"] == "yes", "modes": teamModes}
	if cfg["team"] == "yes" {
		t["mode"] = cfg["team_mode"]
		t["nics"] = strings.Split(cfg["team_nics"], ",")
		if b, err := os.ReadFile("/proc/net/bonding/bond0"); err == nil {
			live, ports := parseBonding(string(b))
			t["liveMode"], t["ports"] = live, ports
		}
	}
	return t
}

func (s *Server) handleNetworkTeam(w http.ResponseWriter, r *http.Request, ss *session) {
	var in struct {
		Action, Mode string
		NICs         []string
	}
	if !readJSON(w, r, &in) {
		return
	}
	args := []string{"team"}
	switch in.Action {
	case "remove":
		args = append(args, "remove", "--try", strconv.Itoa(netTryAfter))
	case "create":
		if _, ok := teamModes[in.Mode]; !ok {
			fail(w, 400, "choose a teaming mode")
			return
		}
		if len(in.NICs) < 2 || len(in.NICs) > 8 {
			fail(w, 400, "choose at least 2 network ports")
			return
		}
		seen := map[string]bool{}
		for _, n := range in.NICs {
			if !nicNameRe.MatchString(n) || seen[n] {
				fail(w, 400, "bad or repeated network port: "+n)
				return
			}
			seen[n] = true
		}
		args = append(args, "create", "--try", strconv.Itoa(netTryAfter), in.Mode)
		args = append(args, in.NICs...)
	default:
		fail(w, 400, "action must be create or remove")
		return
	}
	s.audit(ss, r, "network team "+in.Action+" "+in.Mode+" "+strings.Join(in.NICs, ","))
	out, err := s.cmd(20*time.Second, netTool, args...)
	if err != nil {
		fail(w, 500, err.Error())
		return
	}
	writeJSON(w, 200, map[string]any{"message": strings.TrimSpace(out), "seconds": netTryAfter})
}
