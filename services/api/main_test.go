package main

import (
	"archive/tar"
	"bytes"
	"compress/gzip"
	"database/sql"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"testing"

	"github.com/SamNet-dev/wg-orchestrator/services/api/internal/auth"
	"github.com/SamNet-dev/wg-orchestrator/services/api/internal/config"
	"github.com/SamNet-dev/wg-orchestrator/services/api/internal/db"
)

type server struct {
	t   *testing.T
	db  *sql.DB
	dir string
	h   http.Handler
}

func newServer(t *testing.T) *server {
	dir := t.TempDir()
	for _, d := range []string{"wireguard", "clients"} {
		os.Mkdir(filepath.Join(dir, d), 0700)
	}
	t.Setenv("SAMNET_DB_PATH", filepath.Join(dir, "samnet.db"))
	t.Setenv("MASTER_KEY_PATH", filepath.Join(dir, "master.key"))
	t.Setenv("WG_CONFIG_PATH", filepath.Join(dir, "wireguard/wg0.conf"))
	t.Setenv("CLIENTS_DIR", filepath.Join(dir, "clients"))
	cfg := config.Load()
	if err := db.RunMigrations(cfg.DBPath); err != nil {
		t.Fatal(err)
	}
	database, err := db.Connect(cfg.DBPath)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { database.Close() })
	return &server{t, database, dir, newRouter(database)}
}

var nextIP int

func freshIP() string { nextIP++; return fmt.Sprintf("198.51.%d.%d", nextIP/250, nextIP%250+1) }

// do sends a request the way nginx does. token "" = not logged in.
func (s *server) do(ip, token, method, path, body string) *httptest.ResponseRecorder {
	r := httptest.NewRequest(method, path, strings.NewReader(body))
	r.RemoteAddr = "127.0.0.1:40000"
	r.Header.Set("X-Real-IP", ip)
	r.AddCookie(&http.Cookie{Name: "csrf_token", Value: "t"})
	r.Header.Set("X-CSRF-Token", "t")
	if token != "" {
		r.AddCookie(&http.Cookie{Name: "samnet_session", Value: token})
	}
	w := httptest.NewRecorder()
	s.h.ServeHTTP(w, r)
	return w
}

func (s *server) login(ip, user, password string) (*httptest.ResponseRecorder, string) {
	w := s.do(ip, "", "POST", "/api/v1/login", fmt.Sprintf(`{"username":%q,"password":%q}`, user, password))
	for _, c := range w.Result().Cookies() {
		if c.Name == "samnet_session" {
			return w, c.Value
		}
	}
	return w, ""
}

func (s *server) addUser(name, password, role string) string {
	s.t.Helper()
	if err := auth.SetAdmin(s.db, name, password); err != nil {
		s.t.Fatal(err)
	}
	s.db.Exec("UPDATE users SET role = ? WHERE username = ?", role, name)
	w, token := s.login(freshIP(), name, password)
	if token == "" {
		s.t.Fatalf("login failed: %d %s", w.Code, w.Body)
	}
	return token
}

func want(t *testing.T, w *httptest.ResponseRecorder, code int, text string) {
	t.Helper()
	if w.Code != code || !strings.Contains(w.Body.String(), text) {
		t.Errorf("got %d %s, want %d with %q", w.Code, strings.TrimSpace(w.Body.String()), code, text)
	}
	if code >= 400 {
		var e map[string]string
		if json.Unmarshal(w.Body.Bytes(), &e) != nil || e["error"] == "" {
			t.Errorf("error is not {\"error\": ...}: %s", w.Body)
		}
	}
}

func TestRoles(t *testing.T) {
	s := newServer(t)
	viewer := s.addUser("viewer", "viewer-password", "viewer")
	ip := freshIP()
	for _, route := range []string{
		"POST /peers", "GET /peers/config?id=1", "GET /peers/qr?id=1", "GET /peers/export", "DELETE /peers/1", "PUT /peers/1",
		"GET /backup", "GET /audit-logs", "POST /network/subnet", "POST /subnets/configure",
		"POST /network/global", "GET /ddns/config", "POST /ddns/config", "POST /ddns/force-update",
	} {
		method, path, _ := strings.Cut(route, " ")
		if w := s.do(ip, viewer, method, "/api/v1"+path, "{}"); w.Code != 403 {
			t.Errorf("viewer %s: %d", route, w.Code)
		}
		if w := s.do(ip, "", method, "/api/v1"+path, "{}"); w.Code != 401 {
			t.Errorf("no login %s: %d", route, w.Code)
		}
	}
	for _, path := range []string{"/network/subnet", "/subnets/current", "/network/stats", "/ddns/status", "/system/stats", "/system/alerts"} {
		if w := s.do(ip, viewer, "GET", "/api/v1"+path, ""); w.Code != 200 {
			t.Errorf("viewer GET %s: %d %s", path, w.Code, w.Body)
		}
	}
	want(t, s.do(ip, viewer, "GET", "/api/v1/nope", ""), 404, "")
	want(t, s.do(ip, viewer, "PATCH", "/api/v1/peers", ""), 405, "")
}

func TestInternalAPIIsGone(t *testing.T) {
	s := newServer(t)
	for _, path := range []string{"/internal/peers/config?id=1", "/internal/peers/1%2f..%2f..%2f..%2fapi%2fx"} {
		r := httptest.NewRequest("GET", path, nil)
		r.RemoteAddr = "127.0.0.1:1"
		w := httptest.NewRecorder()
		s.h.ServeHTTP(w, r)
		if w.Code != 404 {
			t.Errorf("%s: %d", path, w.Code)
		}
	}
}

func TestMetricsAccess(t *testing.T) {
	s := newServer(t)
	admin := s.addUser("admin", "admin-password", "admin")
	viewer := s.addUser("viewer", "viewer-password", "viewer")
	get := func(remote, path, realIP, token string) int {
		r := httptest.NewRequest("GET", path, nil)
		r.RemoteAddr = remote
		if realIP != "" {
			r.Header.Set("X-Real-IP", realIP)
		}
		if token != "" {
			r.Header.Set("Authorization", "Bearer "+token)
		}
		w := httptest.NewRecorder()
		s.h.ServeHTTP(w, r)
		return w.Code
	}
	for _, path := range []string{"/metrics", "/health/sync"} {
		for name, c := range map[string]struct{ got, want int }{
			"local program":       {get("127.0.0.1:1", path, "", ""), 200},
			"through the proxy":   {get("127.0.0.1:1", path, "192.168.1.5", ""), 401},
			"from the LAN":        {get("192.168.1.5:1", path, "", ""), 401},
			"viewer from the LAN": {get("192.168.1.5:1", path, "", viewer), 403},
			"admin from the LAN":  {get("192.168.1.5:1", path, "", admin), 200},
		} {
			if c.got != c.want {
				t.Errorf("%s, %s: %d, want %d", path, name, c.got, c.want)
			}
		}
	}
}

func TestLoginLockoutAndAudit(t *testing.T) {
	s := newServer(t)
	s.addUser("admin", "admin-password", "admin")
	stranger, owner := freshIP(), freshIP()

	// All at once. The per-minute limit also allows 5, so count in the database.
	var wg sync.WaitGroup
	for i := 0; i < 5; i++ {
		wg.Go(func() { s.login(stranger, "admin", "guess") })
	}
	wg.Wait()
	var fails int
	s.db.QueryRow("SELECT fails FROM login_attempts WHERE username = 'admin' AND ip = ?", stranger).Scan(&fails)
	if fails != 5 {
		t.Errorf("%d of 5 parallel guesses counted", fails)
	}
	if ok, _ := auth.AttemptAllowed(s.db, "admin", stranger, 5, 900e9); ok {
		t.Error("stranger may go on guessing")
	}
	if w, token := s.login(owner, "admin", "admin-password"); token == "" {
		t.Errorf("owner is locked out by a stranger: %d %s", w.Code, w.Body)
	}

	w, _ := s.login(freshIP(), "nobody", "guess")
	want(t, w, 401, "Invalid Credentials")
	w, _ = s.login(freshIP(), strings.Repeat("a", 65), "guess")
	want(t, w, 400, "Bad Request")

	count := func(action, ip string) (n int) {
		s.db.QueryRow("SELECT COUNT(*) FROM audit_logs WHERE action = ? AND ip_address = ?", action, ip).Scan(&n)
		return
	}
	if count("LOGIN_FAIL", stranger) != 5 || count("LOGIN_SUCCESS", owner) != 1 {
		t.Error("logins are missing from the audit log")
	}
}

func TestDefaultPasswordMustBeChanged(t *testing.T) {
	s := newServer(t)
	// An old install: changeme, and no mark in the database
	auth.SetAdmin(s.db, "admin", "changeme")
	s.db.Exec("UPDATE users SET must_change_password = 0")

	ip := freshIP()
	w, token := s.login(ip, "admin", "changeme")
	want(t, w, 200, `"must_change_password":true`)
	want(t, s.do(ip, token, "GET", "/api/v1/peers", ""), 403, `{"error":"password_change_required"}`)

	change := func(token, old, new string) *httptest.ResponseRecorder {
		return s.do(ip, token, "POST", "/api/v1/users/password", fmt.Sprintf(`{"current_password":%q,"new_password":%q}`, old, new))
	}
	_, other := s.login(ip, "admin", "changeme")
	want(t, change(token, "changeme", "changeme"), 400, "different")
	want(t, change(token, "changeme", "short"), 400, "at least 8")
	want(t, change(token, "wrong", "a-good-password"), 403, "incorrect")
	want(t, change(token, "changeme", "a-good-password"), 200, "password_updated")

	if w := s.do(ip, token, "GET", "/api/v1/audit-logs", ""); w.Code != 200 || !strings.Contains(w.Body.String(), "PASSWORD_CHANGE") {
		t.Errorf("own session after the change: %d %s", w.Code, w.Body)
	}
	want(t, s.do(ip, other, "GET", "/api/v1/audit-logs", ""), 401, "Unauthorized")
	w, _ = s.login(ip, "admin", "a-good-password")
	want(t, w, 200, `"must_change_password":false`)
}

func TestLogoutEndsBearerSession(t *testing.T) {
	s := newServer(t)
	token := s.addUser("admin", "admin-password", "admin")
	send := func(method, path string) int {
		r := httptest.NewRequest(method, path, nil)
		r.Header.Set("Authorization", "Bearer "+token)
		r.Header.Set("X-CSRF-Token", "t")
		r.AddCookie(&http.Cookie{Name: "csrf_token", Value: "t"})
		w := httptest.NewRecorder()
		s.h.ServeHTTP(w, r)
		return w.Code
	}
	if a, b := send("POST", "/api/v1/logout"), send("GET", "/api/v1/audit-logs"); a != 200 || b != 401 {
		t.Errorf("logout %d, then %d, want 200 and 401", a, b)
	}
}

func TestDDNSConfigIsWhatTheWorkerReads(t *testing.T) {
	s := newServer(t)
	admin, ip := s.addUser("admin", "admin-password", "admin"), freshIP()
	// Saved by samnet.sh
	s.db.Exec(`INSERT OR REPLACE INTO feature_flags (key, enabled, config) VALUES ('ddns', 1, '{"provider":"duckdns","domain":"a.duckdns.org","token":"SECRET","interval_minutes":7}')`)

	w := s.do(ip, admin, "GET", "/api/v1/ddns/config", "")
	want(t, w, 200, `"has_token":true`)
	if strings.Contains(w.Body.String(), "SECRET") {
		t.Error("token was sent to the browser")
	}
	stored := func() (enabled bool, cfg map[string]any) {
		var raw string
		s.db.QueryRow("SELECT enabled, config FROM feature_flags WHERE key = 'ddns'").Scan(&enabled, &raw)
		json.Unmarshal([]byte(raw), &cfg)
		return
	}
	want(t, s.do(ip, admin, "POST", "/api/v1/ddns/config", `{"enabled":true,"provider":"duckdns","domain":"b.duckdns.org","token":""}`), 200, "saved")
	on, c := stored()
	enc, _ := c["token"].(string)
	if token, err := auth.Decrypt(enc); !on || err != nil || token != "SECRET" || c["domain"] != "b.duckdns.org" || c["interval_minutes"] != 7.0 {
		t.Errorf("stored: %v %v", on, c)
	}
	want(t, s.do(ip, admin, "POST", "/api/v1/ddns/config", `{"enabled":true,"provider":"cloudflare","domain":"b.example.com"}`), 400, "token")
	want(t, s.do(ip, admin, "POST", "/api/v1/ddns/config", `{"enabled":true,"provider":"webhook","webhook_url":"file:///etc/passwd"}`), 400, "webhook")
	want(t, s.do(ip, admin, "POST", "/api/v1/ddns/config", `{"enabled":false,"provider":"duckdns","domain":"b.duckdns.org"}`), 200, "saved")
	if on, _ := stored(); on {
		t.Error("still enabled")
	}
}

func TestSubnetIsValidated(t *testing.T) {
	s := newServer(t)
	admin, ip := s.addUser("admin", "admin-password", "admin"), freshIP()
	for _, bad := range []string{"foo/bar", "10.200.0/24", "0.0.0.0/0", ""} {
		if w := s.do(ip, admin, "POST", "/api/v1/network/subnet", fmt.Sprintf(`{"subnet":%q}`, bad)); w.Code != 400 {
			t.Errorf("%q: %d %s", bad, w.Code, w.Body)
		}
	}
	var n int
	if s.db.QueryRow("SELECT COUNT(*) FROM system_config WHERE key = 'subnet_cidr'").Scan(&n); n != 0 {
		t.Error("a refused subnet was stored")
	}
}

func TestBackup(t *testing.T) {
	s := newServer(t)
	admin, ip := s.addUser("admin", "admin-password", "admin"), freshIP()
	want(t, s.do(ip, admin, "GET", "/api/v1/backup", ""), 500, "Backup failed") // files missing: no half backup

	if _, err := auth.GetMasterKey(); err != nil {
		t.Fatal(err)
	}
	for name, text := range map[string]string{
		"wireguard/wg0.conf": "[Interface]\n", "wireguard/privatekey": "PRIV\n",
		"clients/phone.conf": "[Interface]\n", "clients/phone.conf.disabled": "",
	} {
		os.WriteFile(filepath.Join(s.dir, name), []byte(text), 0600)
	}
	s.db.Exec("INSERT INTO peers (name, public_key, encrypted_private_key, allowed_ips) VALUES ('phone', 'K', 'E', '10.100.0.2/32')")

	w := s.do(ip, admin, "GET", "/api/v1/backup?download=true", "")
	if w.Code != 200 {
		t.Fatalf("%d %s", w.Code, w.Body)
	}
	gz, err := gzip.NewReader(w.Body)
	if err != nil {
		t.Fatal(err)
	}
	files := map[string][]byte{}
	for tr := tar.NewReader(gz); ; {
		h, err := tr.Next()
		if err == io.EOF {
			break
		}
		if err != nil {
			t.Fatal(err)
		}
		files[h.Name], _ = io.ReadAll(tr)
	}
	for _, name := range []string{"wireguard/wg0.conf", "wireguard/privatekey", "data/samnet.db", "data/master.key", "clients/phone.conf", "clients/phone.conf.disabled", "VERSION"} {
		if _, ok := files[name]; !ok {
			t.Errorf("%s is missing", name)
		}
	}
	if key, _ := os.ReadFile(filepath.Join(s.dir, "master.key")); !bytes.Equal(key, files["data/master.key"]) {
		t.Error("wrong master key")
	}

	restored := filepath.Join(t.TempDir(), "restored.db")
	os.WriteFile(restored, files["data/samnet.db"], 0600)
	copyDB, err := db.Connect(restored)
	if err != nil {
		t.Fatal(err)
	}
	defer copyDB.Close()
	var peers, users int
	copyDB.QueryRow("SELECT (SELECT COUNT(*) FROM peers), (SELECT COUNT(*) FROM users)").Scan(&peers, &users)
	if peers != 1 || users != 1 {
		t.Errorf("backup has %d peers and %d users, want 1 and 1", peers, users)
	}
	if left, _ := filepath.Glob(filepath.Join(os.TempDir(), "samnet-backup-*")); len(left) > 0 {
		t.Errorf("backup files left behind: %v", left)
	}
}
