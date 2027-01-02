// aouateos-panel: the AouateOS web admin panel. One static binary, standard
// library only. HTTPS on the LAN (the firewall preset restricts who can
// reach it), logins checked against the system's own accounts, and every
// action runs a fixed command with validated arguments (no shell).
package main

import (
	"context"
	"crypto/tls"
	"embed"
	"encoding/json"
	"flag"
	"fmt"
	"io/fs"
	"log"
	"net"
	"net/http"
	"os"
	"os/signal"
	"path/filepath"
	"strings"
	"syscall"
	"time"
)

//go:embed web
var webFS embed.FS

type Config struct {
	Listen       string
	HTTPRedirect string
	State        string
	AdminGroups  []string
	SharesFile   string
	ISODir       string // install discs for new VMs
	ImageDir     string // VM disks
	Public       string // public share-link listener
	NoElevation  bool   // old behaviour: a signed-in session can change things without re-entering the password
}

type Server struct {
	cfg        Config
	run        func(ctx context.Context, stdin, name string, args ...string) (string, error)
	checkPW    func(user, pw string) bool
	admin      func(user string) bool
	sess       *sessions
	limiter    *limiter
	jobs       *jobStore
	metrics    *metrics
	vmstats    vmStats
	web        fs.FS
	version    string
	vncPort    func(vm string) (int, error)
	caRoot     string
	panelCA    string // the panel's own CA certificate (public), served at /ca.crt
	links      *linkStore
	totp       *totpStore
	pubLimiter *limiter
	cbDir      string // tests: replaces /srv/computer-backups
	cbAvahi    string // tests: replaces the avahi service file
	elevation  bool   // changes need the password again (see elevate.go)
	brandDir   string // tests: replaces /etc/aouateos/brand.d
}

func newServer(cfg Config) *Server {
	sub, _ := fs.Sub(webFS, "web")
	s := &Server{
		cfg:       cfg,
		run:       execRun,
		checkPW:   unixCheckPassword,
		sess:      newSessions(8 * time.Hour),
		elevation: !cfg.NoElevation,
		brandDir:  brandDir,
		limiter:   newLimiter(5, 5*time.Minute),
		jobs:      newJobStore(),
		metrics:   newMetrics(),
		web:       sub,
	}
	s.admin = s.isAdmin
	s.links = newLinkStore(linksFile)
	s.totp = newTOTPStore(totpFile)
	s.pubLimiter = newLimiter(10, 10*time.Minute)
	s.vncPort = s.vncWebSocketPort
	s.caRoot = "/var/lib/caddy/.local/share/caddy/pki/authorities/local/root.crt"
	if s.cfg.ISODir == "" {
		s.cfg.ISODir = defaultISODir
	}
	if s.cfg.ImageDir == "" {
		s.cfg.ImageDir = defaultImageDir
	}
	if b, err := os.ReadFile("/usr/share/aouateos/version"); err == nil {
		s.version = strings.TrimSpace(string(b))
	}
	return s
}

func (s *Server) routes() http.Handler {
	mux := http.NewServeMux()
	static := http.FileServer(http.FS(s.web))
	mux.Handle("/", static)

	mux.HandleFunc("GET /ca.crt", s.handleCA)
	mux.HandleFunc("POST /api/login", s.handleLogin)
	mux.HandleFunc("POST /api/logout", s.auth(s.handleLogout))
	mux.HandleFunc("POST /api/elevate", s.auth(s.handleElevate))
	mux.HandleFunc("POST /api/elevate/drop", s.auth(s.handleElevateDrop))
	mux.HandleFunc("GET /api/session", s.handleSession)
	mux.HandleFunc("GET /api/brand", s.handleBrand)
	mux.HandleFunc("GET /brand/logo.svg", s.handleBrandLogo)

	mux.HandleFunc("GET /api/overview", s.auth(s.handleOverview))
	mux.HandleFunc("GET /api/metrics/history", s.auth(s.handleHistory))
	mux.HandleFunc("GET /api/storage", s.auth(s.handleStorage))
	mux.HandleFunc("GET /api/shares", s.auth(s.handleShares))
	mux.HandleFunc("POST /api/shares", s.auth(s.handleShareAdd))
	mux.HandleFunc("POST /api/shares/delete", s.auth(s.handleShareDelete))
	mux.HandleFunc("POST /api/samba/user", s.auth(s.handleSambaUser))
	mux.HandleFunc("POST /api/samba/user/delete", s.auth(s.handleSambaUserDelete))
	mux.HandleFunc("GET /api/services", s.auth(s.handleServices))
	mux.HandleFunc("POST /api/services", s.auth(s.handleServiceAction))
	mux.HandleFunc("GET /api/firewall", s.auth(s.handleFirewall))
	mux.HandleFunc("POST /api/firewall", s.auth(s.handleFirewallSet))
	mux.HandleFunc("GET /api/vms", s.auth(s.handleVMs))
	mux.HandleFunc("POST /api/vms", s.auth(s.handleVMAction))
	mux.HandleFunc("POST /api/vms/create", s.auth(s.handleVMCreate))
	mux.HandleFunc("POST /api/vms/delete", s.auth(s.handleVMDelete))
	mux.HandleFunc("GET /api/vms/snapshots", s.auth(s.handleVMSnapshots))
	mux.HandleFunc("POST /api/vms/snapshots", s.auth(s.handleVMSnapshotAction))
	mux.HandleFunc("POST /api/vms/clone", s.auth(s.handleVMClone))
	mux.HandleFunc("POST /api/vms/edit", s.auth(s.handleVMEdit))
	mux.HandleFunc("POST /api/vms/disk", s.auth(s.handleVMDiskGrow))
	mux.HandleFunc("GET /api/vms/usb", s.auth(s.handleVMUSB))
	mux.HandleFunc("POST /api/vms/usb", s.auth(s.handleVMUSBAction))
	mux.HandleFunc("GET /api/vms/pci", s.auth(s.handleVMPCI))
	mux.HandleFunc("POST /api/vms/pci", s.auth(s.handleVMPCIAction))
	mux.HandleFunc("GET /api/vms/stats", s.auth(s.handleVMStats))
	mux.HandleFunc("GET /api/vms/isos", s.auth(s.handleISOs))
	mux.HandleFunc("POST /api/vms/isos", s.auth(s.handleISOAction))
	mux.HandleFunc("GET /api/vms/console/{name}", s.auth(s.handleVMConsole))
	novnc := s.serveNoVNC()
	mux.HandleFunc("GET /novnc/", s.auth(func(w http.ResponseWriter, r *http.Request, ss *session) { novnc.ServeHTTP(w, r) }))
	mux.HandleFunc("GET /api/containers", s.auth(s.handleContainers))
	mux.HandleFunc("POST /api/containers", s.auth(s.handleContainerAction))
	mux.HandleFunc("GET /api/apps", s.auth(s.handleApps))
	mux.HandleFunc("POST /api/apps", s.auth(s.handleAppAction))
	mux.HandleFunc("GET /api/tools", s.auth(s.handleTools))
	mux.HandleFunc("POST /api/tools", s.auth(s.handleToolInstall))
	mux.HandleFunc("GET /api/streaming", s.auth(s.handleStreaming))
	mux.HandleFunc("POST /api/apps/vpn", s.auth(s.handleVPNConfig))
	mux.HandleFunc("GET /api/2fa", s.auth(s.handle2FAStatus))
	mux.HandleFunc("POST /api/2fa/setup", s.auth(s.handle2FASetup))
	mux.HandleFunc("POST /api/2fa/enable", s.auth(s.handle2FAEnable))
	mux.HandleFunc("POST /api/2fa/disable", s.auth(s.handle2FADisable))
	mux.HandleFunc("GET /api/health", s.auth(s.handleHealth))
	mux.HandleFunc("GET /api/tailscale", s.auth(s.handleTailscale))
	mux.HandleFunc("POST /api/tailscale", s.auth(s.handleTailscaleAction))
	mux.HandleFunc("GET /api/notify", s.auth(s.handleNotify))
	mux.HandleFunc("POST /api/notify", s.auth(s.handleNotifySet))
	mux.HandleFunc("GET /api/wifi", s.auth(s.handleWifi))
	mux.HandleFunc("POST /api/wifi/scan", s.auth(s.handleWifiScan))
	mux.HandleFunc("POST /api/wifi/connect", s.auth(s.handleWifiConnect))
	mux.HandleFunc("POST /api/wifi/forget", s.auth(s.handleWifiForget))
	mux.HandleFunc("GET /api/settings", s.auth(s.handleSettings))
	mux.HandleFunc("POST /api/settings", s.auth(s.handleSettingsSet))
	mux.HandleFunc("POST /api/settings/firmware", s.auth(s.handleFirmware))
	mux.HandleFunc("GET /api/cbackups", s.auth(s.handleCBackups))
	mux.HandleFunc("POST /api/cbackups/add", s.auth(s.handleCBackupAdd))
	mux.HandleFunc("POST /api/cbackups/remove", s.auth(s.handleCBackupRemove))
	mux.HandleFunc("GET /api/fm", s.auth(s.handleFM))
	mux.HandleFunc("GET /api/fm/download", s.auth(s.handleFMDownload))
	mux.HandleFunc("POST /api/fm/op", s.auth(s.handleFMOp))
	mux.HandleFunc("POST /api/fm/upload", s.authLimit(fmMaxUpload, s.handleFMUpload))
	mux.HandleFunc("GET /api/terminal", s.auth(s.handleTerminalStatus))
	mux.HandleFunc("POST /api/terminal", s.auth(s.handleTerminalSet))
	mux.HandleFunc("GET /api/terminal/ws", s.auth(s.handleTerminalWS))
	mux.HandleFunc("GET /api/screen", s.auth(s.handleScreenStatus))
	mux.HandleFunc("POST /api/screen", s.auth(s.handleScreenSet))
	mux.HandleFunc("GET /api/screen/ws", s.auth(s.handleScreenWS))
	xterm := http.StripPrefix("/xterm/", http.FileServer(http.Dir("/usr/share/javascript/xterm")))
	mux.HandleFunc("GET /xterm/", s.auth(func(w http.ResponseWriter, r *http.Request, ss *session) { xterm.ServeHTTP(w, r) }))
	mux.HandleFunc("GET /api/schedule", s.auth(s.handleSchedule))
	mux.HandleFunc("POST /api/schedule", s.auth(s.handleScheduleAction))
	mux.HandleFunc("GET /api/wol", s.auth(s.handleWOL))
	mux.HandleFunc("POST /api/wol", s.auth(s.handleWOLAction))
	mux.HandleFunc("GET /api/ups", s.auth(s.handleUPS))
	mux.HandleFunc("POST /api/ups", s.auth(s.handleUPSAction))
	mux.HandleFunc("GET /api/wg", s.auth(s.handleWG))
	mux.HandleFunc("POST /api/wg", s.auth(s.handleWGAction))
	mux.HandleFunc("POST /api/storage/encrypt", s.auth(s.handleDiskEncrypt))
	mux.HandleFunc("POST /api/storage/mount", s.auth(s.handleStorageMount))
	mux.HandleFunc("POST /api/storage/unmount", s.auth(s.handleStorageUnmount))
	mux.HandleFunc("POST /api/storage/format", s.auth(s.handleStorageFormat))
	mux.HandleFunc("POST /api/storage/rescan", s.auth(s.handleStorageRescan))
	mux.HandleFunc("POST /api/storage/sleep", s.auth(s.handleSpindown))
	mux.HandleFunc("GET /api/storage/smart", s.auth(s.handleStorageSmart))
	mux.HandleFunc("GET /api/files", s.auth(s.handleFiles))
	mux.HandleFunc("GET /api/links", s.auth(s.handleLinks))
	mux.HandleFunc("POST /api/links", s.auth(s.handleLinkCreate))
	mux.HandleFunc("POST /api/links/delete", s.auth(s.handleLinkDelete))
	mux.HandleFunc("POST /api/links/public", s.auth(s.handlePublicSetup))
	mux.HandleFunc("GET /api/proxy", s.auth(s.handleProxy))
	mux.HandleFunc("POST /api/proxy", s.auth(s.handleProxyAction))
	mux.HandleFunc("GET /api/proxy/ca", s.auth(s.handleProxyCA))
	mux.HandleFunc("GET /api/snapshots", s.auth(s.handleSnapshots))
	mux.HandleFunc("POST /api/snapshots", s.auth(s.handleSnapshotAction))
	mux.HandleFunc("GET /api/network", s.auth(s.handleNetwork))
	mux.HandleFunc("POST /api/network", s.auth(s.handleNetworkSet))
	mux.HandleFunc("POST /api/network/confirm", s.auth(s.handleNetworkConfirm))
	mux.HandleFunc("POST /api/network/revert", s.auth(s.handleNetworkRevert))
	mux.HandleFunc("POST /api/network/backend", s.auth(s.handleNetworkBackend))
	mux.HandleFunc("POST /api/network/team", s.auth(s.handleNetworkTeam))
	mux.HandleFunc("POST /api/config/export", s.auth(s.handleConfigExport))
	mux.HandleFunc("POST /api/support", s.auth(s.handleSupport))
	mux.HandleFunc("GET /api/secreport", s.auth(s.handleSecReport))
	mux.HandleFunc("POST /api/secreport", s.auth(s.handleSecReportRun))
	mux.HandleFunc("POST /api/config/import", s.auth(s.handleConfigImport))
	mux.HandleFunc("GET /api/sources", s.auth(s.handleSources))
	mux.HandleFunc("POST /api/sources", s.auth(s.handleSourcesSet))
	mux.HandleFunc("GET /api/perf", s.auth(s.handlePerf))
	mux.HandleFunc("POST /api/perf", s.auth(s.handlePerfSet))
	mux.HandleFunc("GET /api/kernel", s.auth(s.handleKernel))
	mux.HandleFunc("POST /api/kernel", s.auth(s.handleKernelSet))
	mux.HandleFunc("GET /api/updates", s.auth(s.handleUpdates))
	mux.HandleFunc("POST /api/updates", s.auth(s.handleUpdatesAction))
	mux.HandleFunc("GET /api/backup", s.auth(s.handleBackup))
	mux.HandleFunc("POST /api/backup", s.auth(s.handleBackupAction))
	mux.HandleFunc("GET /api/logs", s.auth(s.handleLogs))
	mux.HandleFunc("GET /api/jobs/{id}", s.auth(s.handleJob))
	mux.HandleFunc("POST /api/power", s.auth(s.handlePower))

	return secure(mux)
}

// secure adds the response headers every page gets.
func secure(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		h := w.Header()
		h.Set("Content-Security-Policy", "default-src 'self'; img-src 'self' data:; style-src 'self' 'unsafe-inline'; frame-ancestors 'none'; base-uri 'none'; form-action 'self'")
		h.Set("X-Content-Type-Options", "nosniff")
		h.Set("X-Frame-Options", "DENY")
		h.Set("Referrer-Policy", "no-referrer")
		h.Set("Strict-Transport-Security", "max-age=31536000")
		h.Set("Cache-Control", "no-store")
		next.ServeHTTP(w, r)
	})
}

func writeJSON(w http.ResponseWriter, code int, v any) {
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(code)
	_ = json.NewEncoder(w).Encode(v)
}

func fail(w http.ResponseWriter, code int, msg string) {
	writeJSON(w, code, map[string]string{"error": msg})
}

func main() {
	cfg := Config{AdminGroups: []string{"sudo", "admins"}, SharesFile: "/etc/samba/aouateos-shares.conf"}
	flag.StringVar(&cfg.Listen, "listen", ":443", "HTTPS listen address")
	flag.StringVar(&cfg.HTTPRedirect, "http", ":80", "HTTP address that redirects to HTTPS (empty to disable)")
	flag.StringVar(&cfg.State, "state", "/var/lib/aouateos/panel", "directory for the TLS certificate")
	flag.StringVar(&cfg.Public, "public", "127.0.0.1:8088", "localhost address for the public share-link server (empty to disable)")
	flag.BoolVar(&cfg.NoElevation, "no-elevation", false, "let a signed-in session change things without asking for the password again (not recommended)")
	flag.BoolVar(&trustProxy, "trust-proxy", false, "believe X-Forwarded-For from a proxy on this machine")
	flag.Parse()

	if err := os.MkdirAll(cfg.State, 0o700); err != nil {
		log.Fatal(err)
	}
	cert, err := loadOrCreateCert(filepath.Join(cfg.State, "cert.pem"), filepath.Join(cfg.State, "key.pem"))
	if err != nil {
		log.Fatalf("tls: %v", err)
	}

	s := newServer(cfg)
	s.panelCA = cert.caCrt
	s.metrics.loadLong(historyFile(cfg.State))
	go s.alertLoop()
	s.metrics.histFile = historyFile(cfg.State)
	go s.metrics.loop()
	go s.vmStatLoop()
	if cfg.Public != "" {
		go func() {
			ps := &http.Server{Addr: cfg.Public, Handler: s.publicRoutes(), ReadHeaderTimeout: 10 * time.Second, ReadTimeout: 30 * time.Second, IdleTimeout: 60 * time.Second, MaxHeaderBytes: 16 << 10}
			log.Printf("public share links on http://%s (reach it through a tunnel)", cfg.Public)
			if err := ps.ListenAndServe(); err != nil {
				log.Printf("public listener: %v", err)
			}
		}()
		go func() {
			for {
				s.links.purge(time.Now())
				time.Sleep(6 * time.Hour)
			}
		}()
	}

	srv := &http.Server{
		Addr:              cfg.Listen,
		Handler:           s.routes(),
		ReadHeaderTimeout: 10 * time.Second,
		ReadTimeout:       60 * time.Second,
		WriteTimeout:      120 * time.Second,
		IdleTimeout:       120 * time.Second,
		TLSConfig: &tls.Config{
			MinVersion:     tls.VersionTLS12,
			GetCertificate: func(*tls.ClientHelloInfo) (*tls.Certificate, error) { return cert.get() },
		},
	}
	if cfg.HTTPRedirect != "" {
		go func() {
			red := &http.Server{
				Addr:              cfg.HTTPRedirect,
				ReadHeaderTimeout: 5 * time.Second,
				Handler: http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
					if r.URL.Path == "/ca.crt" { // readable before the browser trusts this panel
						s.handleCA(w, r)
						return
					}
					host := r.Host
					if h, _, err := net.SplitHostPort(host); err == nil {
						host = h
					}
					http.Redirect(w, r, "https://"+host+r.URL.RequestURI(), http.StatusMovedPermanently)
				}),
			}
			if err := red.ListenAndServe(); err != nil {
				log.Printf("http redirect: %v", err)
			}
		}()
	}

	done := make(chan os.Signal, 1)
	signal.Notify(done, syscall.SIGINT, syscall.SIGTERM)
	go func() {
		<-done
		ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
		defer cancel()
		_ = srv.Shutdown(ctx)
	}()

	log.Printf("aouateos-panel %s listening on %s", s.version, cfg.Listen)
	if err := srv.ListenAndServeTLS("", ""); err != nil && err != http.ErrServerClosed {
		log.Fatal(err)
	}
	fmt.Fprintln(os.Stderr, "stopped")
}
