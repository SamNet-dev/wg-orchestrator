package auth

import (
	"database/sql"
	"errors"
	"time"
)

// AttemptAllowed counts a password attempt before it is checked and reports whether
// it may go on. After max attempts from one address, that address must wait; other
// addresses are not affected, so a stranger cannot lock the real admin out.
// It is a single statement, so parallel guesses are all counted.
func AttemptAllowed(db *sql.DB, username, ip string, max int, lockout time.Duration) (bool, error) {
	now := time.Now().Unix()
	expired := now - int64(lockout/time.Second)
	var fails int
	err := db.QueryRow(`
		INSERT INTO login_attempts (username, ip, fails, last_at) VALUES (?1, ?2, 1, ?3)
		ON CONFLICT (username, ip) DO UPDATE SET
			fails = CASE WHEN last_at <= ?4 THEN 1 ELSE fails + 1 END,
			last_at = ?3
		WHERE fails < ?5 OR last_at <= ?4
		RETURNING fails`, username, ip, now, expired, max).Scan(&fails)
	if errors.Is(err, sql.ErrNoRows) {
		return false, nil
	}
	return err == nil, err
}

// ClearAttempts forgets the failed attempts after a correct password
func ClearAttempts(db *sql.DB, username, ip string) error {
	_, err := db.Exec("DELETE FROM login_attempts WHERE username = ? AND ip = ?", username, ip)
	return err
}

// RefundAttempt takes back an attempt that was never checked (server busy)
func RefundAttempt(db *sql.DB, username, ip string) error {
	_, err := db.Exec("UPDATE login_attempts SET fails = fails - 1 WHERE username = ? AND ip = ? AND fails > 0", username, ip)
	return err
}

// SetAdmin creates the admin or resets it: password, lockout and all sessions
func SetAdmin(db *sql.DB, username, password string) error {
	hash, err := HashPassword(password)
	if err != nil {
		return err
	}
	tx, err := db.Begin()
	if err != nil {
		return err
	}
	defer tx.Rollback()
	for _, q := range []struct {
		sql  string
		args []any
	}{
		{`INSERT INTO users (username, password_hash, role, must_change_password) VALUES (?1, ?2, 'admin', ?3)
			ON CONFLICT (username) DO UPDATE SET password_hash = ?2, role = 'admin', must_change_password = ?3,
			failed_attempts = 0, lockout_until = NULL`, []any{username, hash, password == DefaultPassword}},
		{"DELETE FROM sessions WHERE user_id = (SELECT id FROM users WHERE username = ?)", []any{username}},
		{"DELETE FROM login_attempts WHERE username = ?", []any{username}},
	} {
		if _, err := tx.Exec(q.sql, q.args...); err != nil {
			return err
		}
	}
	return tx.Commit()
}

// DefaultPassword was set by old installers and is public
const DefaultPassword = "changeme"

const MinPasswordLen = 8

// ChangePassword stores the new password and ends every other session of the user
func ChangePassword(db *sql.DB, userID int, newPassword, keepTokenHash string) error {
	hash, err := HashPassword(newPassword)
	if err != nil {
		return err
	}
	tx, err := db.Begin()
	if err != nil {
		return err
	}
	defer tx.Rollback()
	if _, err := tx.Exec("UPDATE users SET password_hash = ?, must_change_password = 0 WHERE id = ?", hash, userID); err != nil {
		return err
	}
	if _, err := tx.Exec("DELETE FROM sessions WHERE user_id = ? AND token_hash <> ?", userID, keepTokenHash); err != nil {
		return err
	}
	return tx.Commit()
}
