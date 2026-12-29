package auth

import (
	"bytes"
	"database/sql"
	"errors"
	"os"
	"path/filepath"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"github.com/SamNet-dev/wg-orchestrator/services/api/internal/config"
	"github.com/SamNet-dev/wg-orchestrator/services/api/internal/db"
)

func testDB(t *testing.T) *sql.DB {
	t.Helper()
	path := filepath.Join(t.TempDir(), "samnet.db")
	if err := db.RunMigrations(path); err != nil {
		t.Fatal(err)
	}
	d, err := db.Connect(path)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { d.Close() })
	return d
}

func useKeyPath(t *testing.T) string {
	path := filepath.Join(t.TempDir(), "master.key")
	t.Setenv("MASTER_KEY_PATH", path)
	config.Load()
	return path
}

func TestMasterKeyIsNeverReplaced(t *testing.T) {
	path := useKeyPath(t)
	if _, err := Decrypt("AAAA"); err == nil {
		t.Error("Decrypt without a key must fail")
	}
	if _, err := os.Stat(path); !os.IsNotExist(err) {
		t.Fatal("Decrypt created a master key")
	}

	secret, err := Encrypt("hello")
	if err != nil {
		t.Fatal(err)
	}
	if got, err := Decrypt(secret); err != nil || got != "hello" {
		t.Fatalf("got %q, %v", got, err)
	}
	if info, _ := os.Stat(path); info.Mode().Perm() != 0600 {
		t.Errorf("key mode %v", info.Mode())
	}

	good, _ := os.ReadFile(path)
	for _, damaged := range [][]byte{append(bytes.Clone(good), '\n'), good[:10], {}} {
		os.WriteFile(path, damaged, 0600)
		if _, err := Encrypt("x"); err == nil {
			t.Error("Encrypt accepted a damaged key")
		}
		if _, err := Decrypt(secret); err == nil {
			t.Error("Decrypt accepted a damaged key")
		}
		if now, _ := os.ReadFile(path); !bytes.Equal(now, damaged) {
			t.Error("damaged key was replaced")
		}
	}
}

func TestMasterKeyCreatedOnce(t *testing.T) {
	path := useKeyPath(t)
	keys := make([][]byte, 30)
	var wg sync.WaitGroup
	for i := range keys {
		wg.Go(func() {
			key, err := GetMasterKey()
			if err != nil {
				t.Error(err)
			}
			keys[i] = key
		})
	}
	wg.Wait()
	for _, k := range keys {
		if !bytes.Equal(k, keys[0]) {
			t.Fatal("different keys were handed out")
		}
	}
	if left, _ := filepath.Glob(filepath.Join(filepath.Dir(path), ".master.key.*")); len(left) > 0 {
		t.Errorf("temp files left: %v", left)
	}
}

func TestParallelAttemptsAreAllCounted(t *testing.T) {
	d := testDB(t)
	var allowed atomic.Int32
	var wg sync.WaitGroup
	for i := 0; i < 40; i++ {
		wg.Go(func() {
			ok, err := AttemptAllowed(d, "admin", "192.0.2.1", 5, time.Minute)
			if err != nil {
				t.Error(err)
			}
			if ok {
				allowed.Add(1)
			}
		})
	}
	wg.Wait()
	if allowed.Load() != 5 {
		t.Errorf("%d attempts allowed, want 5", allowed.Load())
	}
	if ok, _ := AttemptAllowed(d, "admin", "192.0.2.2", 5, time.Minute); !ok {
		t.Error("another address was locked out too")
	}

	// The wait ends by itself, is not extended by refused attempts, and gives all 5 tries again
	d.Exec("UPDATE login_attempts SET last_at = last_at - 61")
	for i := 0; i < 5; i++ {
		if ok, _ := AttemptAllowed(d, "admin", "192.0.2.1", 5, time.Minute); !ok {
			t.Fatalf("attempt %d after the wait refused", i+1)
		}
	}
	ClearAttempts(d, "admin", "192.0.2.1")
	if ok, _ := AttemptAllowed(d, "admin", "192.0.2.1", 5, time.Minute); !ok {
		t.Error("still locked after a correct password")
	}
}

func TestHashQueueIsBounded(t *testing.T) {
	hash, err := HashPassword("secret-password")
	if err != nil {
		t.Fatal(err)
	}
	if ok, err := VerifyPassword(hash, "secret-password"); !ok || err != nil {
		t.Fatal(ok, err)
	}
	if ok, _ := VerifyPassword(hash, "wrong"); ok {
		t.Fatal("wrong password accepted")
	}
	if ok, err := VerifyPasswordConstantTime("", "x", false); ok || err != nil {
		t.Fatal(ok, err)
	}

	// Fill the queue without doing the work
	hashWaiting.Add(maxWaitingHashes + maxParallelHashes)
	defer hashWaiting.Add(-(maxWaitingHashes + maxParallelHashes))
	if _, err := VerifyPassword(hash, "secret-password"); !errors.Is(err, ErrBusy) {
		t.Errorf("full queue: %v, want ErrBusy", err)
	}
}

func TestSetAdminResetsEverything(t *testing.T) {
	d := testDB(t)
	if err := SetAdmin(d, "admin", "first-password"); err != nil {
		t.Fatal(err)
	}
	var id int
	d.QueryRow("SELECT id FROM users WHERE username = 'admin'").Scan(&id)
	for i := 0; i < MaxSessionsPerUser+3; i++ {
		if _, err := CreateSession(d, id); err != nil {
			t.Fatal(err)
		}
	}
	count := func(q string) (n int) { d.QueryRow(q).Scan(&n); return }
	if n := count("SELECT COUNT(*) FROM sessions"); n != MaxSessionsPerUser {
		t.Errorf("%d sessions, want %d", n, MaxSessionsPerUser)
	}
	AttemptAllowed(d, "admin", "192.0.2.1", 5, time.Minute)
	d.Exec("UPDATE users SET failed_attempts = 9, lockout_until = '2099-01-01', must_change_password = 1")

	if err := SetAdmin(d, "admin", "second-password"); err != nil {
		t.Fatal(err)
	}
	if n := count("SELECT COUNT(*) FROM sessions") + count("SELECT COUNT(*) FROM login_attempts"); n != 0 {
		t.Error("sessions or lockouts left after reset")
	}
	if count("SELECT COUNT(*) FROM users WHERE failed_attempts = 0 AND lockout_until IS NULL AND must_change_password = 0 AND id = "+string(rune('0'+id))) != 1 {
		t.Error("user row not reset")
	}
	SetAdmin(d, "admin", DefaultPassword)
	if count("SELECT must_change_password FROM users") != 1 {
		t.Error("the public default password must be marked for change")
	}
}
