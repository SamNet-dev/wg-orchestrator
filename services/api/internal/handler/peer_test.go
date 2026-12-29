package handler

import (
	"archive/zip"
	"bytes"
	"context"
	"database/sql"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/SamNet-dev/wg-orchestrator/services/api/internal/config"
	"github.com/SamNet-dev/wg-orchestrator/services/api/internal/middleware"
	_ "modernc.org/sqlite"
)

// api starts the peer routes on a temporary server directory. There is no wg0, as in a
// container that is not allowed to change it.
func api(t *testing.T) (*sql.DB, func(method, path, body string) (int, string)) {
	t.Helper()
	dir := t.TempDir()
	for k, v := range map[string]string{"WG_CONFIG_PATH": "wg0.conf", "WG_PUBKEY_PATH": "publickey", "CLIENTS_DIR": "clients", "MASTER_KEY_PATH": "master.key"} {
		t.Setenv(k, filepath.Join(dir, v))
	}
	t.Setenv("PATH", dir) // no real wg or ip command can run
	config.Load()
	os.Mkdir(filepath.Join(dir, "clients"), 0700)
	os.WriteFile(filepath.Join(dir, "publickey"), []byte("5RrBOYvcyUn4QYlYVmFYDcDmTQsMUTbbHkMPYyPyM1Q=\n"), 0600)
	os.WriteFile(filepath.Join(dir, "wg0.conf"), []byte("[Interface]\nAddress = 10.9.0.1/22\nPrivateKey = x\n"), 0600)
	db, err := sql.Open("sqlite", filepath.Join(dir, "t.db")+"?_pragma=busy_timeout(10000)&_txlock=immediate")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { db.Close() })
	if _, err := db.Exec(`CREATE TABLE system_config (key TEXT PRIMARY KEY, value TEXT);
		CREATE TABLE feature_flags (key TEXT PRIMARY KEY, enabled BOOLEAN DEFAULT 0, config TEXT);
		CREATE TABLE audit_logs (user_id INTEGER, action TEXT, target TEXT, details TEXT, ip_address TEXT, request_id TEXT);
		CREATE TABLE historical_usage (peer_name TEXT, public_key TEXT, rx_bytes INTEGER, tx_bytes INTEGER);
		CREATE TABLE peers (id INTEGER PRIMARY KEY AUTOINCREMENT, name TEXT UNIQUE NOT NULL, public_key TEXT UNIQUE NOT NULL,
		 encrypted_private_key TEXT NOT NULL, allowed_ips TEXT NOT NULL, disabled INTEGER DEFAULT 0, rx_bytes INTEGER DEFAULT 0,
		 tx_bytes INTEGER DEFAULT 0, total_rx_bytes INTEGER DEFAULT 0, total_tx_bytes INTEGER DEFAULT 0,
		 data_limit_gb INTEGER DEFAULT 0, expires_at INTEGER, disabled_reason TEXT, limit_period TEXT, period_start INTEGER, client_routes TEXT);
		INSERT INTO system_config VALUES ('wan_ip','203.0.113.7'), ('subnet_cidr','10.9.0.0/22')`); err != nil {
		t.Fatal(err)
	}
	mux := http.NewServeMux()
	mux.HandleFunc("GET /peers", ListPeers(db))
	mux.HandleFunc("POST /peers", CreatePeer(db))
	mux.HandleFunc("PUT /peers/{id}", UpdatePeer(db))
	mux.HandleFunc("DELETE /peers/{id}", DeletePeer(db))
	mux.HandleFunc("POST /peers/{id}/reset-usage", ResetPeerUsage(db))
	mux.HandleFunc("GET /peers/config", DownloadPeerConfig(db))
	mux.HandleFunc("GET /peers/qr", GetPeerQR(db))
	mux.HandleFunc("GET /peers/export", ExportAllPeers(db))
	mux.HandleFunc("GET /ddns/config", GetDDNSConfig(db))
	mux.HandleFunc("POST /ddns/config", UpdateDDNSConfig(db))
	mux.HandleFunc("POST /network/subnet", ConfigureSubnet(db))
	mux.HandleFunc("POST /network/global", UpdateGlobalSettings(db))
	return db, func(method, path, body string) (int, string) {
		t.Helper()
		rec := httptest.NewRecorder()
		req := httptest.NewRequest(method, path, strings.NewReader(body))
		mux.ServeHTTP(rec, req.WithContext(context.WithValue(req.Context(), middleware.UserRoleKey, "admin")))
		if rec.Code >= 400 {
			var e struct{ Error string }
			if json.Unmarshal(rec.Body.Bytes(), &e) != nil || e.Error == "" {
				t.Errorf("%s %s: error is not JSON: %q", method, path, rec.Body)
			}
		}
		return rec.Code, rec.Body.String()
	}
}

func TestPeerAPI(t *testing.T) {
	db, call := api(t)
	want := func(status int, method, path, body string) string {
		t.Helper()
		code, out := call(method, path, body)
		if code != status {
			t.Errorf("%s %s %s: got %d %s, want %d", method, path, body, code, out, status)
		}
		return out
	}
	want(201, "POST", "/peers", `{"name":"alice"}`)
	want(201, "POST", "/peers", `{"name":"bob","expires_in":7}`)
	want(409, "POST", "/peers", `{"name":"bob"}`)
	want(400, "POST", "/peers", `{"name":"a/b"}`)
	want(400, "POST", "/peers", `nonsense`)
	want(400, "POST", "/peers", `{"name":"x","dns":"1.1.1.1"}`)
	want(200, "PUT", "/peers/1", `{"data_limit_gb":5}`)
	want(200, "PUT", "/peers/1", `{"disabled":true}`)
	want(200, "PUT", "/peers/1", `{"disabled":false,"name":"alina"}`)
	want(409, "PUT", "/peers/1", `{"name":"bob"}`)
	want(400, "PUT", "/peers/1", `{"data_limit_gb":-1}`)
	want(400, "PUT", "/peers/1", `{}`)
	want(404, "PUT", "/peers/99", `{"disabled":true}`)
	want(400, "PUT", "/peers/x", `{"disabled":true}`)
	soon := time.Now().Unix() + 600
	want(201, "POST", "/peers", `{"name":"kid","data_limit_gb":3,"limit_period":"monthly","client_routes":"vpn,192.168.1.0/24"}`)
	if list := want(200, "GET", "/peers", ""); !strings.Contains(list, `"data_limit_gb":3,"limit_period":"monthly","client_routes":"vpn,192.168.1.0/24"`) {
		t.Errorf("new settings are not listed: %s", list)
	}
	if c := want(200, "GET", "/peers/config?id=3", ""); !strings.Contains(c, "AllowedIPs = 10.9.0.0/22, 192.168.1.0/24\n") {
		t.Errorf("routes are not in the config: %s", c)
	}
	want(200, "PUT", "/peers/3", fmt.Sprintf(`{"limit_period":"total","client_routes":"","expires_at":%d}`, soon))
	if list := want(200, "GET", "/peers", ""); !strings.Contains(list, fmt.Sprintf(`"expires_at":%d`, soon)) || strings.Contains(list, "monthly") {
		t.Errorf("changed settings are not listed: %s", list)
	}
	want(200, "PUT", "/peers/3", `{"expires_at":0}`)
	for _, bad := range []string{`{"limit_period":"weekly"}`, `{"expires_at":5}`, `{"client_routes":"x"}`} {
		want(400, "PUT", "/peers/3", bad)
	}
	want(400, "POST", "/peers", `{"name":"y","limit_period":"weekly"}`)
	db.Exec("DELETE FROM peers WHERE id = 3")
	want(404, "GET", "/peers/config?id=99", "")
	want(400, "GET", "/peers/config", "")
	want(409, "POST", "/network/subnet", `{"custom_cidr":"10.8.0.0/24"}`)
	want(400, "POST", "/network/subnet", `{"custom_cidr":"nope"}`)
	want(400, "POST", "/network/global", `{"mtu":"99999"}`)

	db.Exec("UPDATE peers SET total_rx_bytes=77 WHERE id=1")
	want(200, "POST", "/peers/1/reset-usage", "")
	want(404, "POST", "/peers/99/reset-usage", "")
	var total int
	db.QueryRow("SELECT total_rx_bytes FROM peers WHERE id=1").Scan(&total)
	if total != 0 {
		t.Error("usage not reset")
	}

	config := want(200, "GET", "/peers/config?id=1", "")
	file, _ := os.ReadFile(os.Getenv("CLIENTS_DIR") + "/alina.conf")
	if config != string(file) {
		t.Error("download and file differ")
	}
	want(200, "GET", "/peers/qr?id=1", "")
	db.Exec("INSERT INTO peers (name,public_key,encrypted_private_key,allowed_ips) VALUES ('nokey','K','','10.9.0.9/32')")
	want(409, "GET", "/peers/qr?id=4", "")
	z := want(200, "GET", "/peers/export", "")
	zr, err := zip.NewReader(bytes.NewReader([]byte(z)), int64(len(z)))
	if err != nil || len(zr.File) != 3 {
		t.Fatalf("export: %v", err)
	}
	f, _ := zr.File[0].Open()
	if b, _ := io.ReadAll(f); zr.File[0].Name != "alina.conf" || string(b) != config {
		t.Errorf("export differs: %s", zr.File[0].Name)
	}

	// A failed save is never a success.
	db.Exec("CREATE TRIGGER no BEFORE UPDATE ON peers BEGIN SELECT RAISE(ABORT,'secret detail'); END")
	for _, body := range []string{`{"disabled":true}`, `{"data_limit_gb":9}`, `{"name":"z"}`} {
		if out := want(500, "PUT", "/peers/1", body); strings.Contains(out, "secret detail") {
			t.Error("internal error shown to the user")
		}
	}
	want(500, "POST", "/peers/1/reset-usage", "")
	db.Exec("DROP TRIGGER no")
	want(200, "DELETE", "/peers/1", "")
	if out := want(200, "DELETE", "/peers/1", ""); !strings.Contains(out, "already_deleted") {
		t.Error("second delete: " + out)
	}
	var log int
	db.QueryRow("SELECT COUNT(*) FROM audit_logs WHERE action='DELETE_PEER'").Scan(&log)
	if log != 1 {
		t.Errorf("%d delete entries in the audit log", log)
	}
}

func TestListAllAndPages(t *testing.T) {
	db, call := api(t)
	for i := range 250 {
		if _, err := db.Exec("INSERT INTO peers (name,public_key,encrypted_private_key,allowed_ips) VALUES (?,?,'',?)",
			fmt.Sprintf("p%03d", i), fmt.Sprint(i), fmt.Sprintf("10.9.%d.%d/32", i/200, i%200+2)); err != nil {
			t.Fatal(err)
		}
	}
	for path, want := range map[string][3]int{
		"/peers": {250, 1, 1}, "/peers?page=1": {100, 1, 3}, "/peers?page=3": {50, 3, 3},
		"/peers?page=9": {0, 9, 3}, "/peers?page_size=20&page=2": {20, 2, 13},
	} {
		_, out := call("GET", path, "")
		var got PeerListResponse
		if err := json.Unmarshal([]byte(out), &got); err != nil {
			t.Fatal(err)
		}
		if len(got.Peers) != want[0] || got.Page != want[1] || got.TotalPages != want[2] || got.Total != 250 {
			t.Errorf("%s: %d peers, page %d of %d, total %d", path, len(got.Peers), got.Page, got.TotalPages, got.Total)
		}
	}
	db.Exec("DELETE FROM peers")
	if _, out := call("GET", "/peers", ""); !strings.Contains(out, `"peers":[]`) {
		t.Errorf("empty list: %s", out)
	}
}

func TestDDNSConfigHidesTheToken(t *testing.T) {
	_, call := api(t)
	if code, out := call("POST", "/ddns/config", `{"enabled":true,"provider":"duckdns","domain":"home","token":"s3cret"}`); code != 200 {
		t.Fatal(out)
	}
	_, out := call("GET", "/ddns/config", "")
	if strings.Contains(out, "s3cret") || !strings.Contains(out, `"has_token":true`) {
		t.Error(out)
	}
	if code, _ := call("POST", "/ddns/config", `{"enabled":true,"provider":"other"}`); code != 400 {
		t.Errorf("unknown provider: %d", code)
	}
}
