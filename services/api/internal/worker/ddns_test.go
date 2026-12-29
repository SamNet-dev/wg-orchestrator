package worker

import (
	"database/sql"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"path/filepath"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/SamNet-dev/wg-orchestrator/services/api/internal/config"
	"github.com/SamNet-dev/wg-orchestrator/services/api/internal/wgconf"
	_ "modernc.org/sqlite"
)

// world is a DB plus fake IP services and a fake provider that records requests.
type world struct {
	*sql.DB
	mu       sync.Mutex // late IP lookups still run when a test goes on
	ips      []string   // answers of the six IPv4 services
	requests []string
	answer   func(r *http.Request, body string) string
}

func setup(t *testing.T) *world {
	t.Helper()
	dir := t.TempDir()
	t.Setenv("MASTER_KEY_PATH", filepath.Join(dir, "master.key"))
	t.Setenv("WG_CONFIG_PATH", filepath.Join(dir, "wg0.conf"))
	config.Load()
	db, err := sql.Open("sqlite", filepath.Join(dir, "t.db")+"?_pragma=busy_timeout(10000)")
	if err != nil {
		t.Fatal(err)
	}
	if _, err := db.Exec(`CREATE TABLE system_config (key TEXT PRIMARY KEY, value TEXT);
		CREATE TABLE feature_flags (key TEXT PRIMARY KEY, enabled BOOLEAN DEFAULT 0, config TEXT);
		CREATE TABLE audit_logs (user_id INTEGER, action TEXT, target TEXT, details TEXT);
		INSERT INTO system_config VALUES ('wan_ip', '8.8.4.4')`); err != nil {
		t.Fatal(err)
	}
	w := &world{DB: db, answer: func(*http.Request, string) string { return "OK" }}
	w.sameIP("8.8.4.4")
	srv := httptest.NewServer(http.HandlerFunc(func(rw http.ResponseWriter, r *http.Request) {
		var n int
		if _, err := fmt.Sscanf(r.URL.Path, "/ip/%d", &n); err == nil {
			w.mu.Lock()
			defer w.mu.Unlock()
			io.WriteString(rw, w.ips[n]+"\n")
			return
		}
		b, _ := io.ReadAll(r.Body)
		w.requests = append(w.requests, r.Method+" "+r.URL.String()+" "+r.Header.Get("Authorization")+" "+string(b))
		io.WriteString(rw, w.answer(r, string(b)))
	}))
	old4, old6, oldDuck, oldCF := ipv4Services, ipv6Services, duckURL, cloudflareAPI
	ipv4Services, ipv6Services, duckURL, cloudflareAPI = nil, nil, srv.URL+"/duck", srv.URL+"/cf"
	for i := range 6 {
		ipv4Services = append(ipv4Services, fmt.Sprintf("%s/ip/%d", srv.URL, i))
	}
	setResult(nil)
	t.Cleanup(func() {
		ipv4Services, ipv6Services, duckURL, cloudflareAPI = old4, old6, oldDuck, oldCF
		srv.Close()
		db.Close()
	})
	return w
}

func (w *world) sameIP(ip string) {
	w.mu.Lock()
	defer w.mu.Unlock()
	w.ips = []string{ip, ip, ip, ip, ip, ip}
}

func (w *world) save(t *testing.T, c DDNSConfig) DDNSConfig {
	t.Helper()
	if err := SaveDDNS(w.DB, c); err != nil {
		t.Fatal(err)
	}
	c, err := LoadDDNS(w.DB)
	if err != nil {
		t.Fatal(err)
	}
	return c
}

var duck = DDNSConfig{Enabled: true, Provider: "duckdns", Domain: "Home.duckdns.org", Token: "s3cret"}

// wan_ip is saved on install: the first configure must still publish.
func TestFirstConfigurePublishes(t *testing.T) {
	w := setup(t)
	c := w.save(t, duck)
	if err := updateDDNS(w.DB, c, false); err != nil {
		t.Fatal(err)
	}
	if len(w.requests) != 1 || !strings.Contains(w.requests[0], "domains=home&ip=8.8.4.4&token=s3cret") {
		t.Fatalf("requests: %q", w.requests)
	}
	if h := wgconf.GetConfig(w.DB, "endpoint_hostname"); h != "home.duckdns.org" {
		t.Errorf("endpoint_hostname = %q", h)
	}
	s, err := GetDDNSStatus(w.DB)
	if err != nil || s.CurrentIP != "8.8.4.4" || s.LastUpdate == nil || s.LastError != "" {
		t.Errorf("status %+v, %v", s, err)
	}
	updateDDNS(w.DB, c, false)
	if len(w.requests) != 1 {
		t.Error("published again without a change")
	}
	w.sameIP("9.9.9.9")
	updateDDNS(w.DB, c, false)
	if len(w.requests) != 2 || wgconf.GetConfig(w.DB, "wan_ip") != "9.9.9.9" {
		t.Error("a new address was not published")
	}
	c.Enabled = false
	w.save(t, c)
	if wgconf.GetConfig(w.DB, "endpoint_hostname") != "" {
		t.Error("clients still use a name that is no longer updated")
	}
}

func TestUserEndpointStays(t *testing.T) {
	w := setup(t)
	wgconf.SetConfig(w.DB, "endpoint_hostname", "vpn.example.com")
	c := w.save(t, duck)
	updateDDNS(w.DB, c, false)
	c.Enabled = false
	w.save(t, c)
	if h := wgconf.GetConfig(w.DB, "endpoint_hostname"); h != "vpn.example.com" {
		t.Errorf("endpoint_hostname = %q", h)
	}
}

func TestOnlyAgreedPublicAddresses(t *testing.T) {
	for _, ips := range [][]string{
		{"192.168.1.5", "192.168.1.5", "192.168.1.5", "192.168.1.5", "192.168.1.5", "192.168.1.5"},
		{"100.64.0.1", "100.64.0.1", "100.64.0.1", "<html>", "", "8.8.4.4"},
		{"8.8.4.4", "8.8.4.4", "9.9.9.9", "9.9.9.9", "1.1.1.1", "1.1.1.1"},
	} {
		w := setup(t)
		w.ips = ips
		if ip := agreedIP(ipv4Services, false); ip != "" {
			t.Errorf("%v gave %s", ips, ip)
		}
	}
}

func TestErrorsDoNotLeakTheToken(t *testing.T) {
	w := setup(t)
	c := w.save(t, duck)
	var raw string
	w.QueryRow("SELECT config FROM feature_flags WHERE key='ddns'").Scan(&raw)
	if strings.Contains(raw, "s3cret") {
		t.Error("token saved in plain text")
	}
	w.answer = func(*http.Request, string) string { return "KO" }
	if err := updateDDNS(w.DB, c, false); err == nil || strings.Contains(err.Error(), "s3cret") {
		t.Errorf("refused: %v", err)
	}
	duckURL = "http://127.0.0.1:1/update"
	err := ForceUpdate(w.DB)
	var e *wgconf.Error
	if !errors.As(err, &e) || e.Status != 502 || strings.Contains(err.Error(), "s3cret") {
		t.Errorf("unreachable: %v", err)
	}
	if s, _ := GetDDNSStatus(w.DB); s.Fails != 2 || s.LastError == "" || s.LastUpdate != nil || strings.Contains(s.LastError, "s3cret") {
		t.Errorf("status %+v", s)
	}
}

func TestSaveRules(t *testing.T) {
	w := setup(t)
	for _, bad := range []DDNSConfig{
		{Enabled: true}, {Enabled: true, Provider: "noip", Domain: "a.b", Token: "t"}, {Enabled: true, Provider: "duckdns", Domain: "x"},
		{Enabled: true, Provider: "cloudflare", Token: "t"}, {Enabled: true, Provider: "duckdns", Domain: "x&token=y", Token: "t"},
		{Enabled: true, Provider: "webhook", WebhookURL: "file:///etc/passwd"},
	} {
		var e *wgconf.Error
		if err := SaveDDNS(w.DB, bad); !errors.As(err, &e) || e.Status != 400 {
			t.Errorf("%+v: %v", bad, err)
		}
	}
	w.save(t, duck)
	if c := w.save(t, DDNSConfig{Enabled: true, Provider: "duckdns", Domain: "new"}); c.Token != "s3cret" || c.Domain != "new" {
		t.Errorf("blank token did not keep the saved one: %+v", c)
	}
	if err := SaveDDNS(w.DB, DDNSConfig{Enabled: true, Provider: "cloudflare", Domain: "a.example.com"}); err == nil {
		t.Error("the DuckDNS token was reused for Cloudflare")
	}
	// The CLI writes plain text.
	w.Exec(`UPDATE feature_flags SET config='{"provider":"duckdns","domain":"cli","token":"plain"}'`)
	if c, err := LoadDDNS(w.DB); err != nil || c.Token != "plain" || !c.Enabled {
		t.Errorf("CLI settings: %+v, %v", c, err)
	}
}

func TestCloudflare(t *testing.T) {
	w := setup(t)
	record := `[]`
	w.answer = func(r *http.Request, body string) string {
		switch {
		case r.URL.Path == "/cf/zones" && r.URL.Query().Get("name") == "example.co.uk":
			return `{"success":true,"result":[{"id":"Z"}]}`
		case r.URL.Path == "/cf/zones":
			return `{"success":true,"result":[]}`
		case r.Method == "GET":
			return `{"success":true,"result":` + record + `}`
		}
		var rec map[string]any
		json.Unmarshal([]byte(body), &rec)
		if rec["type"] != "A" || rec["name"] != "vpn.example.co.uk" || rec["proxied"] != false {
			return `{"success":false,"errors":[{"message":"bad record"}]}`
		}
		return `{"success":true,"result":{}}`
	}
	c := w.save(t, DDNSConfig{Enabled: true, Provider: "cloudflare", Domain: "vpn.example.co.uk", Token: "cf"})
	last := func() string { return w.requests[len(w.requests)-1] }
	if err := updateDDNS(w.DB, c, false); err != nil || !strings.HasPrefix(last(), "POST /cf/zones/Z/dns_records Bearer cf ") {
		t.Fatalf("create: %v, %s", err, last())
	}
	record = `[{"id":"R"}]`
	w.sameIP("9.9.9.9")
	if err := updateDDNS(w.DB, c, false); err != nil || !strings.HasPrefix(last(), "PATCH /cf/zones/Z/dns_records/R ") || !strings.Contains(last(), "9.9.9.9") {
		t.Fatalf("update: %v, %s", err, last())
	}
	w.answer = func(*http.Request, string) string {
		return `{"success":false,"errors":[{"message":"Invalid API Token"}]}`
	}
	if err := updateDDNS(w.DB, c, true); err == nil || !strings.Contains(err.Error(), "Invalid API Token") {
		t.Errorf("refusal reported as %v", err)
	}
}

func TestWebhookCannotReachTheLAN(t *testing.T) {
	w := setup(t)
	hit := false
	srv := httptest.NewServer(http.HandlerFunc(func(http.ResponseWriter, *http.Request) { hit = true }))
	defer srv.Close()
	c := w.save(t, DDNSConfig{Enabled: true, Provider: "webhook", WebhookURL: srv.URL + "/secret-path"})
	err := updateDDNS(w.DB, c, false)
	if err == nil || hit || strings.Contains(err.Error(), "secret-path") {
		t.Errorf("hit=%v err=%v", hit, err)
	}
}

func TestOldWebUISettingsAreTakenOver(t *testing.T) {
	w := setup(t)
	wgconf.SetConfig(w.DB, "ddns_config", `{"provider":"duckdns","domain":"old","token":"tok"}`)
	wgconf.SetConfig(w.DB, "ddns_enabled", "true")
	importOldDDNS(w.DB)
	c, err := LoadDDNS(w.DB)
	if err != nil || !c.Enabled || c.Domain != "old" || c.Token != "tok" || wgconf.GetConfig(w.DB, "ddns_config") != "" {
		t.Errorf("%+v, %v", c, err)
	}
}

func TestBackoff(t *testing.T) {
	for fails, want := range map[int]time.Duration{1: 5 * time.Minute, 2: 10 * time.Minute, 5: time.Hour, 5000: time.Hour} {
		if got := backoff(5*time.Minute, fails); got != want {
			t.Errorf("%d failures: %s, want %s", fails, got, want)
		}
	}
}
