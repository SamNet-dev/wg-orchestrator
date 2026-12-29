package handler

import (
	"crypto/rand"
	"database/sql"
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"
	"log/slog"
	"net/http"
	"os"
	"os/exec"
	"strconv"
	"sync/atomic"
	"time"

	"github.com/SamNet-dev/wg-orchestrator/services/api/internal/auth"
	"github.com/SamNet-dev/wg-orchestrator/services/api/internal/middleware"
)

// Global metrics counters
var (
	loginFailures  atomic.Int64
	loginSuccesses atomic.Int64
	apiErrors      atomic.Int64
)

// HealthLive returns 200 if process is alive
func HealthLive(w http.ResponseWriter, r *http.Request) {
	w.WriteHeader(http.StatusOK)
	w.Write([]byte("OK"))
}

// HealthReady checks actual backend health before returning 200
func HealthReady(db *sql.DB) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		// Read a table: Ping alone does not notice a broken database file
		var users int
		if err := db.QueryRow("SELECT COUNT(*) FROM users").Scan(&users); err != nil {
			apiErrors.Add(1)
			http.Error(w, "DB unavailable", http.StatusServiceUnavailable)
			return
		}

		// WireGuard check is best-effort - log but don't fail
		// Container may not have access to host WireGuard interface
		status := "READY"
		if _, err := exec.Command("wg", "show", "wg0").Output(); err != nil {
			status = "READY (WireGuard inaccessible from container)"
		}

		w.WriteHeader(http.StatusOK)
		w.Write([]byte(status))
	}
}

type LoginRequest struct {
	Username string `json:"username"`
	Password string `json:"password"`
}

// Lockout configuration per user and client address (can be overridden via env)
var (
	MaxFailedAttempts = getEnvInt("MAX_FAILED_ATTEMPTS", 5)
	LockoutDuration   = getEnvDuration("LOCKOUT_DURATION", 15*time.Minute)
)

func getEnvInt(key string, defaultVal int) int {
	if v := os.Getenv(key); v != "" {
		var i int
		if _, err := fmt.Sscanf(v, "%d", &i); err == nil {
			return i
		}
	}
	return defaultVal
}

func getEnvDuration(key string, defaultVal time.Duration) time.Duration {
	if v := os.Getenv(key); v != "" {
		if d, err := time.ParseDuration(v); err == nil {
			return d
		}
	}
	return defaultVal
}

// maxUsernameLen also keeps junk out of the audit log
const maxUsernameLen = 64

// audit writes one entry; a failure must not block the user but must be visible
func audit(db *sql.DB, r *http.Request, userID int, action, target, details string) {
	_, err := db.Exec("INSERT INTO audit_logs (user_id, action, target, details, ip_address, request_id) VALUES (?, ?, ?, ?, ?, ?)",
		userID, action, target, details, middleware.GetClientIP(r), middleware.GetRequestID(r))
	if err != nil {
		slog.Error("Failed to write audit log", "action", action, "error", err)
	}
}

// checkPassword verifies a password under the per-address attempt limit.
// It answers the request itself and returns false if the password was not accepted.
func checkPassword(db *sql.DB, w http.ResponseWriter, r *http.Request, username string, verify func() (bool, error), wrongStatus int, wrongText string) bool {
	key := middleware.ClientKey(r)
	allowed, err := auth.AttemptAllowed(db, username, key, MaxFailedAttempts, LockoutDuration)
	if err != nil {
		apiErrors.Add(1)
		slog.Error("Failed to count login attempt", "error", err)
		http.Error(w, "Server error", http.StatusInternalServerError)
		return false
	}
	if !allowed {
		w.Header().Set("Retry-After", strconv.Itoa(int(LockoutDuration.Seconds())))
		http.Error(w, fmt.Sprintf("Too many wrong passwords from your address. Try again in %d minutes.", int(LockoutDuration.Minutes())), http.StatusTooManyRequests)
		return false
	}

	valid, err := verify()
	if errors.Is(err, auth.ErrBusy) {
		auth.RefundAttempt(db, username, key)
		http.Error(w, "Server is busy. Try again in a moment.", http.StatusServiceUnavailable)
		return false
	}
	if err != nil {
		slog.Error("Password check failed", "error", err)
	}
	if !valid {
		http.Error(w, wrongText, wrongStatus)
		return false
	}
	if err := auth.ClearAttempts(db, username, key); err != nil {
		slog.Warn("Failed to clear login attempts", "error", err)
	}
	return true
}

func Login(db *sql.DB) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		var req LoginRequest
		if err := json.NewDecoder(r.Body).Decode(&req); err != nil || len(req.Username) > maxUsernameLen {
			http.Error(w, "Bad Request", http.StatusBadRequest)
			return
		}

		var id int
		var pHash, role string
		var mustChange bool
		err := db.QueryRow("SELECT id, password_hash, role, COALESCE(must_change_password, 0) <> 0 FROM users WHERE username = ?",
			req.Username).Scan(&id, &pHash, &role, &mustChange)
		if err != nil && !errors.Is(err, sql.ErrNoRows) {
			apiErrors.Add(1)
			slog.Error("Failed to read user", "error", err)
			http.Error(w, "Server error", http.StatusInternalServerError)
			return
		}
		userExists := err == nil

		// Known and unknown users take the same path, so the answer does not tell them apart
		if !checkPassword(db, w, r, req.Username, func() (bool, error) {
			return auth.VerifyPasswordConstantTime(pHash, req.Password, userExists)
		}, http.StatusUnauthorized, "Invalid Credentials") {
			loginFailures.Add(1)
			audit(db, r, id, "LOGIN_FAIL", req.Username, "Login refused")
			return
		}

		if req.Password == auth.DefaultPassword && !mustChange {
			if _, err := db.Exec("UPDATE users SET must_change_password = 1 WHERE id = ?", id); err != nil {
				apiErrors.Add(1)
				http.Error(w, "Server error", http.StatusInternalServerError)
				return
			}
			mustChange = true
		}

		token, err := auth.CreateSession(db, id)
		if err != nil {
			apiErrors.Add(1)
			slog.Error("Failed to create session", "error", err)
			http.Error(w, "Server error", http.StatusInternalServerError)
			return
		}
		loginSuccesses.Add(1)
		audit(db, r, id, "LOGIN_SUCCESS", req.Username, "Login successful")

		// Secure only when the browser really uses https: over plain http on the LAN
		// it would drop the cookie and the login would not stick
		isSecure := middleware.IsHTTPS(r)

		http.SetCookie(w, &http.Cookie{
			Name:     middleware.SessionCookie,
			Value:    token,
			HttpOnly: true,
			Path:     "/",
			SameSite: http.SameSiteLaxMode,
			Secure:   isSecure,
			MaxAge:   int(auth.SessionLifetime.Seconds()),
		})

		// Rotate CSRF token after login (security best practice)
		csrfBytes := make([]byte, 32)
		rand.Read(csrfBytes)
		newCSRF := base64.URLEncoding.EncodeToString(csrfBytes)
		http.SetCookie(w, &http.Cookie{
			Name:     "csrf_token",
			Value:    newCSRF,
			Path:     "/",
			HttpOnly: false, // Must be readable by JS
			Secure:   isSecure,
			SameSite: http.SameSiteStrictMode,
			MaxAge:   86400, // 24 hours
		})

		writeJSON(w, map[string]any{"status": "success", "role": role, "must_change_password": mustChange})
	}
}

func Logout(db *sql.DB) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		// The hash comes from the cookie or the Bearer token, whichever was used
		if _, err := db.Exec("DELETE FROM sessions WHERE token_hash = ?", middleware.SessionHash(r)); err != nil {
			apiErrors.Add(1)
			http.Error(w, "Logout failed. Try again.", http.StatusInternalServerError)
			return
		}

		http.SetCookie(w, &http.Cookie{
			Name:     middleware.SessionCookie,
			Value:    "",
			Path:     "/",
			MaxAge:   -1,
			HttpOnly: true,
		})
		writeJSON(w, map[string]string{"status": "logged_out"})
	}
}

// ChangePassword replaces the password and ends the user's other sessions
func ChangePassword(db *sql.DB) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		var req struct {
			CurrentPassword string `json:"current_password"`
			NewPassword     string `json:"new_password"`
		}
		if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
			http.Error(w, "Bad Request", http.StatusBadRequest)
			return
		}
		if len(req.NewPassword) < auth.MinPasswordLen {
			http.Error(w, fmt.Sprintf("Password must be at least %d characters", auth.MinPasswordLen), http.StatusBadRequest)
			return
		}
		if req.NewPassword == req.CurrentPassword || req.NewPassword == auth.DefaultPassword {
			http.Error(w, "Choose a new password that is different from the old one", http.StatusBadRequest)
			return
		}

		userID := middleware.GetUserID(r)
		var username, storedHash string
		if err := db.QueryRow("SELECT username, password_hash FROM users WHERE id = ?", userID).Scan(&username, &storedHash); err != nil {
			http.Error(w, "User not found", http.StatusNotFound)
			return
		}
		if !checkPassword(db, w, r, username, func() (bool, error) {
			return auth.VerifyPassword(storedHash, req.CurrentPassword)
		}, http.StatusForbidden, "Current password is incorrect") {
			return
		}

		if err := auth.ChangePassword(db, userID, req.NewPassword, middleware.SessionHash(r)); err != nil {
			apiErrors.Add(1)
			slog.Error("Failed to change password", "error", err)
			http.Error(w, "Failed to update password", http.StatusInternalServerError)
			return
		}
		audit(db, r, userID, "PASSWORD_CHANGE", username, "Password changed, other sessions ended")
		writeJSON(w, map[string]string{"status": "password_updated"})
	}
}

func writeJSON(w http.ResponseWriter, v any) {
	w.Header().Set("Content-Type", "application/json")
	json.NewEncoder(w).Encode(v)
}

// AuditLogs returns the latest audit entries
func AuditLogs(db *sql.DB) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		rows, err := db.Query(`
			SELECT a.created_at, COALESCE(u.username, 'system'), a.action, COALESCE(a.target, ''), COALESCE(a.ip_address, '')
			FROM audit_logs a
			LEFT JOIN users u ON a.user_id = u.id
			ORDER BY a.id DESC LIMIT 20`)
		if err != nil {
			http.Error(w, "Failed to read audit log", http.StatusInternalServerError)
			return
		}
		defer rows.Close()

		logs := []map[string]string{}
		for rows.Next() {
			var createdAt, username, action, target, ip string
			if err := rows.Scan(&createdAt, &username, &action, &target, &ip); err != nil {
				http.Error(w, "Failed to read audit log", http.StatusInternalServerError)
				return
			}
			logs = append(logs, map[string]string{
				"created_at": createdAt, "username": username, "action": action, "target": target, "ip_address": ip,
			})
		}
		writeJSON(w, logs)
	}
}

func Metrics(db *sql.DB) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		var peerCount int
		db.QueryRow("SELECT COUNT(*) FROM peers").Scan(&peerCount)

		var userCount int
		db.QueryRow("SELECT COUNT(*) FROM users").Scan(&userCount)

		var activeSessions int
		db.QueryRow("SELECT COUNT(*) FROM sessions WHERE expires_at > CURRENT_TIMESTAMP").Scan(&activeSessions)

		w.Header().Set("Content-Type", "text/plain")

		// Core metrics
		fmt.Fprintf(w, "# HELP samnet_peers_total Total number of WireGuard peers\n")
		fmt.Fprintf(w, "# TYPE samnet_peers_total gauge\n")
		fmt.Fprintf(w, "samnet_peers_total %d\n", peerCount)

		fmt.Fprintf(w, "# HELP samnet_users_total Total number of registered users\n")
		fmt.Fprintf(w, "# TYPE samnet_users_total gauge\n")
		fmt.Fprintf(w, "samnet_users_total %d\n", userCount)

		fmt.Fprintf(w, "# HELP samnet_active_sessions Current active sessions\n")
		fmt.Fprintf(w, "# TYPE samnet_active_sessions gauge\n")
		fmt.Fprintf(w, "samnet_active_sessions %d\n", activeSessions)

		fmt.Fprintf(w, "samnet_up 1\n")

		// Error rate metrics
		fmt.Fprintf(w, "# HELP samnet_login_failures_total Total login failures\n")
		fmt.Fprintf(w, "# TYPE samnet_login_failures_total counter\n")
		fmt.Fprintf(w, "samnet_login_failures_total %d\n", loginFailures.Load())

		fmt.Fprintf(w, "# HELP samnet_login_successes_total Total successful logins\n")
		fmt.Fprintf(w, "# TYPE samnet_login_successes_total counter\n")
		fmt.Fprintf(w, "samnet_login_successes_total %d\n", loginSuccesses.Load())

		fmt.Fprintf(w, "# HELP samnet_api_errors_total Total API errors\n")
		fmt.Fprintf(w, "# TYPE samnet_api_errors_total counter\n")
		fmt.Fprintf(w, "samnet_api_errors_total %d\n", apiErrors.Load())

		// Per-Peer Metrics
		rows, err := db.Query("SELECT name, last_handshake, COALESCE(total_rx_bytes, 0), COALESCE(total_tx_bytes, 0) FROM peers")
		if err == nil {
			defer rows.Close()
			for rows.Next() {
				var name string
				var hh sql.NullTime
				var rx, tx int64
				if err := rows.Scan(&name, &hh, &rx, &tx); err == nil {
					var ts int64
					if hh.Valid {
						ts = hh.Time.Unix()
					}
					fmt.Fprintf(w, "samnet_peer_last_handshake_seconds{peer=\"%s\"} %d\n", name, ts)
					fmt.Fprintf(w, "samnet_peer_rx_bytes_total{peer=\"%s\"} %d\n", name, rx)
					fmt.Fprintf(w, "samnet_peer_tx_bytes_total{peer=\"%s\"} %d\n", name, tx)
				}
			}
		}

		// Subnet capacity metrics for exhaustion monitoring
		var subnetCIDR string
		db.QueryRow("SELECT value FROM system_config WHERE key='subnet_cidr'").Scan(&subnetCIDR)
		if subnetCIDR == "" {
			subnetCIDR = "10.100.0.0/24"
		}
		maxPeers := CalculateMaxPeers(subnetCIDR)
		usagePercent := float64(peerCount) / float64(maxPeers) * 100

		fmt.Fprintf(w, "# HELP samnet_subnet_capacity_max Maximum peers in configured subnet\n")
		fmt.Fprintf(w, "# TYPE samnet_subnet_capacity_max gauge\n")
		fmt.Fprintf(w, "samnet_subnet_capacity_max{cidr=\"%s\"} %d\n", subnetCIDR, maxPeers)

		fmt.Fprintf(w, "# HELP samnet_subnet_usage_percent Percentage of subnet capacity used\n")
		fmt.Fprintf(w, "# TYPE samnet_subnet_usage_percent gauge\n")
		fmt.Fprintf(w, "samnet_subnet_usage_percent %.2f\n", usagePercent)
	}
}

// CalculateMaxPeers logic is centralized in subnet.go
