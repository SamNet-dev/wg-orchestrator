package db

import (
	"context"
	"database/sql"
	"errors"
	"fmt"
	"io/fs"
	"log/slog"
	"os"
	"strconv"
	"strings"
	"time"

	"github.com/SamNet-dev/wg-orchestrator/services/api/migrations"
	_ "modernc.org/sqlite"
)

const (
	MaxOpenConns    = 25
	MaxIdleConns    = 5
	ConnMaxLifetime = 30 * time.Minute
	BusyTimeout     = 10000 // ms
)

// dsn puts the PRAGMAs in the connection string: they are per connection, so
// running them once on the pool would only cover one of the connections.
// _txlock=immediate makes write transactions wait for the CLI instead of failing halfway.
func dsn(path string) string {
	return fmt.Sprintf("%s?_pragma=busy_timeout(%d)&_pragma=foreign_keys(1)&_pragma=journal_mode(WAL)&_txlock=immediate", path, BusyTimeout)
}

// Connect opens the database, creating an empty private file if there is none.
// Call RunMigrations before using the tables.
func Connect(path string) (*sql.DB, error) {
	// SQLite would create it world-readable, and it holds password hashes
	f, err := os.OpenFile(path, os.O_CREATE|os.O_EXCL|os.O_WRONLY, 0600)
	if err == nil {
		f.Close()
	} else if !errors.Is(err, fs.ErrExist) {
		return nil, fmt.Errorf("failed to create database: %w", err)
	}

	db, err := sql.Open("sqlite", dsn(path))
	if err != nil {
		return nil, fmt.Errorf("failed to open database: %w", err)
	}

	// Connection pool limits to prevent "too many open files"
	db.SetMaxOpenConns(MaxOpenConns)
	db.SetMaxIdleConns(MaxIdleConns)
	db.SetConnMaxLifetime(ConnMaxLifetime)

	// Ping does not touch the file, so read something to find a broken database now
	var version int
	if err := db.QueryRow("PRAGMA schema_version").Scan(&version); err != nil {
		db.Close()
		return nil, fmt.Errorf("failed to read database: %w", err)
	}
	return db, nil
}

// CleanupOldSessions removes expired sessions (call from background worker)
func CleanupOldSessions(db *sql.DB) error {
	_, err := db.Exec("DELETE FROM sessions WHERE expires_at < CURRENT_TIMESTAMP")
	return err
}

// CleanupOldAuditLogs keeps last 90 days of audit logs (call from background worker)
func CleanupOldAuditLogs(db *sql.DB) error {
	_, err := db.Exec("DELETE FROM audit_logs WHERE created_at < datetime('now', '-90 days')")
	return err
}

// RunMaintenance performs DB maintenance tasks
func RunMaintenance(db *sql.DB) {
	if err := CleanupOldSessions(db); err != nil {
		slog.Warn("Session cleanup failed", "error", err)
	}
	if err := CleanupOldAuditLogs(db); err != nil {
		slog.Warn("Audit log cleanup failed", "error", err)
	}
	if _, err := db.Exec("DELETE FROM login_attempts WHERE last_at < ?", time.Now().Add(-24*time.Hour).Unix()); err != nil {
		slog.Warn("Login attempt cleanup failed", "error", err)
	}
	db.Exec("PRAGMA optimize;")
	db.Exec("PRAGMA wal_checkpoint(TRUNCATE);")
}

// RunMigrations brings any database (empty, made by samnet.sh, or made by an
// older API) to the current schema. Safe to run again and next to another process.
func RunMigrations(dbPath string) error {
	db, err := Connect(dbPath)
	if err != nil {
		return fmt.Errorf("failed to open DB for migrations: %w", err)
	}
	defer db.Close()

	if _, err := db.Exec(`CREATE TABLE IF NOT EXISTS schema_version (version INTEGER PRIMARY KEY, applied_at DATETIME DEFAULT CURRENT_TIMESTAMP)`); err != nil {
		return fmt.Errorf("failed to create schema_version table: %w", err)
	}

	files, err := fs.Glob(migrations.Files, "*.sql") // sorted by name
	if err != nil {
		return fmt.Errorf("failed to list migrations: %w", err)
	}
	for _, file := range files {
		if err := applyMigration(db, file); err != nil {
			return fmt.Errorf("migration %s: %w", file, err)
		}
	}
	return convertUsageCounters(db)
}

func migrationVersion(file string) (int, error) {
	number, _, _ := strings.Cut(file, "_")
	return strconv.Atoi(number)
}

func applyMigration(db *sql.DB, file string) error {
	version, err := migrationVersion(file)
	if err != nil {
		return fmt.Errorf("file name has no number: %w", err)
	}
	script, err := migrations.Files.ReadFile(file)
	if err != nil {
		return err
	}

	tx, err := db.BeginTx(context.Background(), nil)
	if err != nil {
		return err
	}
	defer tx.Rollback()

	// Checked inside the transaction: another process may be migrating too
	var done bool
	if err := tx.QueryRow("SELECT EXISTS(SELECT 1 FROM schema_version WHERE version = ?)", version).Scan(&done); err != nil {
		return err
	}
	if done {
		return nil
	}

	slog.Info("Applying migration", "file", file)
	for _, stmt := range splitStatements(string(script)) {
		// Per statement, so an existing column does not skip the rest of the file
		if _, err := tx.Exec(stmt); err != nil && !strings.Contains(err.Error(), "duplicate column name") {
			return fmt.Errorf("%w in %q", err, stmt)
		}
	}
	if _, err := tx.Exec("INSERT INTO schema_version (version) VALUES (?)", version); err != nil {
		return err
	}
	return tx.Commit()
}

// splitStatements is enough for our own files: no triggers, no ';' or '--' inside strings
func splitStatements(script string) []string {
	var clean strings.Builder
	for _, line := range strings.Split(script, "\n") {
		code, _, _ := strings.Cut(line, "--")
		clean.WriteString(code + "\n")
	}
	var stmts []string
	for _, s := range strings.Split(clean.String(), ";") {
		if s = strings.TrimSpace(s); s != "" {
			stmts = append(stmts, s)
		}
	}
	return stmts
}

// convertUsageCounters runs once per database. Totals used to exclude the current
// session (rx_bytes/tx_bytes); now they include it. samnet.sh does the same conversion.
func convertUsageCounters(db *sql.DB) error {
	tx, err := db.Begin()
	if err != nil {
		return err
	}
	defer tx.Rollback()

	var done bool
	if err := tx.QueryRow("SELECT EXISTS(SELECT 1 FROM system_config WHERE key = 'usage_v2')").Scan(&done); err != nil {
		return err
	}
	if done {
		return nil
	}
	if _, err := tx.Exec(`UPDATE peers SET
		total_rx_bytes = COALESCE(total_rx_bytes, 0) + COALESCE(rx_bytes, 0),
		total_tx_bytes = COALESCE(total_tx_bytes, 0) + COALESCE(tx_bytes, 0)`); err != nil {
		return err
	}
	if _, err := tx.Exec("INSERT INTO system_config (key, value) VALUES ('usage_v2', '1')"); err != nil {
		return err
	}
	return tx.Commit()
}

// ValidateSchema ensures all required tables exist
func ValidateSchema(db *sql.DB) error {
	for _, table := range []string{
		"users", "sessions", "peers", "system_config",
		"audit_logs", "feature_flags", "login_attempts",
	} {
		var name string
		err := db.QueryRow("SELECT name FROM sqlite_master WHERE type='table' AND name = ?", table).Scan(&name)
		if errors.Is(err, sql.ErrNoRows) {
			return fmt.Errorf("required table missing: %s", table)
		}
		if err != nil {
			return fmt.Errorf("failed to check table %s: %w", table, err)
		}
	}
	return nil
}
