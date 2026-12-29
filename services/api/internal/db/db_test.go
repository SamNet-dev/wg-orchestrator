package db

import (
	"database/sql"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/SamNet-dev/wg-orchestrator/services/api/migrations"
)

// cliSchema is what ensure_db_init in samnet.sh has created in every release so far
const cliSchema = `
CREATE TABLE system_config (key TEXT PRIMARY KEY, value TEXT);
CREATE TABLE users (id INTEGER PRIMARY KEY AUTOINCREMENT, username TEXT UNIQUE NOT NULL, password_hash TEXT NOT NULL, role TEXT NOT NULL DEFAULT 'viewer', failed_attempts INTEGER DEFAULT 0, lockout_until DATETIME);
CREATE TABLE sessions (id INTEGER PRIMARY KEY AUTOINCREMENT, token_hash TEXT UNIQUE NOT NULL, user_id INTEGER NOT NULL, created_at DATETIME NOT NULL, expires_at DATETIME NOT NULL);
CREATE TABLE peers (id INTEGER PRIMARY KEY AUTOINCREMENT, name TEXT UNIQUE NOT NULL, public_key TEXT UNIQUE NOT NULL, encrypted_private_key TEXT NOT NULL, allowed_ips TEXT NOT NULL, disabled INTEGER DEFAULT 0, last_handshake DATETIME, rx_bytes INTEGER DEFAULT 0, tx_bytes INTEGER DEFAULT 0, total_rx_bytes INTEGER DEFAULT 0, total_tx_bytes INTEGER DEFAULT 0, data_limit_gb INTEGER DEFAULT 0, expires_at INTEGER, created_at DATETIME DEFAULT CURRENT_TIMESTAMP);
CREATE TABLE historical_usage (id INTEGER PRIMARY KEY AUTOINCREMENT, peer_name TEXT NOT NULL, public_key TEXT, rx_bytes INTEGER DEFAULT 0, tx_bytes INTEGER DEFAULT 0, deleted_at DATETIME DEFAULT CURRENT_TIMESTAMP);
CREATE TABLE audit_logs (id INTEGER PRIMARY KEY AUTOINCREMENT, user_id INTEGER, action TEXT NOT NULL, target TEXT, details TEXT, created_at DATETIME DEFAULT CURRENT_TIMESTAMP);
CREATE TABLE system_state (key TEXT PRIMARY KEY, value TEXT);
CREATE TABLE ip_pool (id INTEGER PRIMARY KEY AUTOINCREMENT, ip TEXT UNIQUE, used INTEGER DEFAULT 0);
CREATE INDEX idx_peers_public_key ON peers(public_key);
CREATE INDEX idx_sessions_token_hash ON sessions(token_hash);
`

const versionTable = `CREATE TABLE schema_version (version INTEGER PRIMARY KEY, applied_at DATETIME DEFAULT CURRENT_TIMESTAMP);`

func initialSchema(t *testing.T) string {
	t.Helper()
	b, err := migrations.Files.ReadFile("001_initial_schema.sql")
	if err != nil {
		t.Fatal(err)
	}
	return string(b)
}

const testRows = `
INSERT INTO users (username, password_hash, role) VALUES ('admin', 'hash', 'admin');
INSERT INTO peers (name, public_key, encrypted_private_key, allowed_ips, rx_bytes, tx_bytes, total_rx_bytes, total_tx_bytes)
	VALUES ('phone', 'KEY', 'enc', '10.100.0.2/24', 10, 20, 100, 200);
`

func rawDB(t *testing.T, path, script string) {
	t.Helper()
	db, err := sql.Open("sqlite", path)
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	if _, err := db.Exec(script); err != nil {
		t.Fatal(err)
	}
}

func checkCurrent(t *testing.T, db *sql.DB) {
	t.Helper()
	if err := ValidateSchema(db); err != nil {
		t.Error(err)
	}
	for table, columns := range map[string]string{
		"users":            "must_change_password, email, totp_secret, auth_provider",
		"peers":            "disabled, disabled_reason, expires_at, data_limit_gb, total_rx_bytes, last_endpoint",
		"audit_logs":       "ip_address, user_agent, request_id",
		"historical_usage": "peer_name, deleted_at",
		"peer_schedules":   "peer_id",
		"login_attempts":   "username, ip, fails, last_at",
	} {
		rows, err := db.Query("SELECT " + columns + " FROM " + table)
		if err != nil {
			t.Errorf("%s: %v", table, err)
			continue
		}
		rows.Close()
	}
	var usageV2 string
	if err := db.QueryRow("SELECT value FROM system_config WHERE key = 'usage_v2'").Scan(&usageV2); err != nil || usageV2 != "1" {
		t.Errorf("usage_v2 = %q, %v", usageV2, err)
	}
	var integrity string
	if db.QueryRow("PRAGMA integrity_check").Scan(&integrity); integrity != "ok" {
		t.Errorf("integrity: %s", integrity)
	}
}

func TestUpgradeFromEveryOldSchema(t *testing.T) {
	// What the old runner left behind after each of its crashes: 002_data_limits is
	// version 2 and 003_add_correlation_ids is version 3, the other two never ran.
	afterFirstCrash := cliSchema + versionTable + `INSERT INTO schema_version (version) VALUES (1),(2);`
	halfMigrated := cliSchema + versionTable + `
		CREATE TABLE feature_flags (key TEXT PRIMARY KEY, enabled BOOLEAN DEFAULT 0, config TEXT);
		CREATE TABLE peer_settings (peer_id INTEGER PRIMARY KEY, dns_profile TEXT DEFAULT 'standard', FOREIGN KEY (peer_id) REFERENCES peers(id) ON DELETE CASCADE);
		ALTER TABLE audit_logs ADD COLUMN request_id TEXT;
		INSERT INTO schema_version (version) VALUES (1),(2),(3);`

	for name, schema := range map[string]string{
		"made by samnet.sh":                        cliSchema + testRows,
		"after the first crash":                    afterFirstCrash + `CREATE TABLE feature_flags (key TEXT PRIMARY KEY, enabled BOOLEAN DEFAULT 0, config TEXT);` + testRows,
		"half migrated, version 3":                 halfMigrated + testRows,
		"001 schema, version 1":                    initialSchema(t) + `INSERT INTO schema_version (version) VALUES (1);` + testRows,
		"001 schema, version 3, expires_at absent": initialSchema(t) + `ALTER TABLE audit_logs ADD COLUMN request_id TEXT; INSERT INTO schema_version (version) VALUES (1),(2),(3);` + testRows,
	} {
		t.Run(name, func(t *testing.T) {
			t.Parallel()
			path := filepath.Join(t.TempDir(), "samnet.db")
			rawDB(t, path, schema)

			for i := 0; i < 2; i++ { // the second run must change nothing
				if err := RunMigrations(path); err != nil {
					t.Fatalf("run %d: %v", i+1, err)
				}
			}
			db, err := Connect(path)
			if err != nil {
				t.Fatal(err)
			}
			defer db.Close()
			checkCurrent(t, db)

			var rx, tx, lastRx int64
			if err := db.QueryRow("SELECT total_rx_bytes, total_tx_bytes, rx_bytes FROM peers WHERE name = 'phone'").Scan(&rx, &tx, &lastRx); err != nil {
				t.Fatal(err)
			}
			if rx != 110 || tx != 220 || lastRx != 10 {
				t.Errorf("usage rx=%d tx=%d last=%d, want 110 220 10", rx, tx, lastRx)
			}
		})
	}
}

func TestEmptyDatabase(t *testing.T) {
	for _, leftover := range []bool{false, true} {
		t.Run(fmt.Sprintf("empty file exists=%v", leftover), func(t *testing.T) {
			path := filepath.Join(t.TempDir(), "samnet.db")
			if leftover {
				os.WriteFile(path, nil, 0600)
			}
			if err := RunMigrations(path); err != nil {
				t.Fatal(err)
			}
			db, err := Connect(path)
			if err != nil {
				t.Fatal(err)
			}
			defer db.Close()
			checkCurrent(t, db)
			if info, _ := os.Stat(path); info.Mode().Perm() != 0600 {
				t.Errorf("mode %v, want 0600", info.Mode())
			}
		})
	}
}

func TestMigrationsRunTogether(t *testing.T) {
	path := filepath.Join(t.TempDir(), "samnet.db")
	rawDB(t, path, cliSchema+testRows)
	var wg sync.WaitGroup
	for i := 0; i < 6; i++ {
		wg.Go(func() {
			if err := RunMigrations(path); err != nil {
				t.Error(err)
			}
		})
	}
	wg.Wait()
	db, err := Connect(path)
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	checkCurrent(t, db)
	var rx int64
	if db.QueryRow("SELECT total_rx_bytes FROM peers").Scan(&rx); rx != 110 {
		t.Errorf("usage converted more than once: %d", rx)
	}
}

func TestMigrationNumbersAreUnique(t *testing.T) {
	entries, _ := migrations.Files.ReadDir(".")
	seen := map[int]string{}
	for _, e := range entries {
		v, err := migrationVersion(e.Name())
		if err != nil {
			t.Fatal(err)
		}
		if seen[v] != "" {
			t.Errorf("%s and %s share number %d", seen[v], e.Name(), v)
		}
		seen[v] = e.Name()
	}
}

func TestPragmasOnEveryConnection(t *testing.T) {
	db, err := Connect(filepath.Join(t.TempDir(), "samnet.db"))
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	for i := 0; i < 5; i++ {
		conn, err := db.Conn(t.Context()) // kept open, so each one is new
		if err != nil {
			t.Fatal(err)
		}
		defer conn.Close()
		var busy, fk int
		var mode string
		conn.QueryRowContext(t.Context(), "PRAGMA busy_timeout").Scan(&busy)
		conn.QueryRowContext(t.Context(), "PRAGMA foreign_keys").Scan(&fk)
		conn.QueryRowContext(t.Context(), "PRAGMA journal_mode").Scan(&mode)
		if busy != BusyTimeout || fk != 1 || !strings.EqualFold(mode, "wal") {
			t.Errorf("connection %d: busy=%d fk=%d mode=%s", i, busy, fk, mode)
		}
	}
}

func TestWritersWaitForALock(t *testing.T) {
	path := filepath.Join(t.TempDir(), "samnet.db")
	if err := RunMigrations(path); err != nil {
		t.Fatal(err)
	}
	other, _ := Connect(path)
	defer other.Close()
	db, _ := Connect(path)
	defer db.Close()

	hold, err := other.Begin() // stands for the CLI in the middle of a write
	if err != nil {
		t.Fatal(err)
	}
	var wg sync.WaitGroup
	for i := 0; i < 8; i++ {
		wg.Go(func() {
			if _, err := db.Exec("INSERT INTO system_config (key, value) VALUES (?, 'x')", fmt.Sprint("k", i)); err != nil {
				t.Error(err)
			}
		})
	}
	time.Sleep(500 * time.Millisecond)
	hold.Commit()
	wg.Wait()
	var n int
	if db.QueryRow("SELECT COUNT(*) FROM system_config WHERE key LIKE 'k%'").Scan(&n); n != 8 {
		t.Errorf("%d of 8 writes saved", n)
	}
}
