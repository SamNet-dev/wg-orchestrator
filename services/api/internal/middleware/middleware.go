package middleware

import (
	"context"
	"crypto/rand"
	"database/sql"
	"encoding/hex"
	"encoding/json"
	"log/slog"
	"net/http"
	"strings"
	"time"

	"github.com/SamNet-dev/wg-orchestrator/services/api/internal/auth"
)

// Context keys for user info and request correlation
type contextKey string

const (
	UserIDKey    contextKey = "user_id"
	UserRoleKey  contextKey = "user_role"
	RequestIDKey contextKey = "request_id"
	sessionKey   contextKey = "session_hash"
)

// SessionCookie is the name of the login cookie
const SessionCookie = "samnet_session"

// SessionHash returns the stored hash of the session token used for this request
func SessionHash(r *http.Request) string {
	hash, _ := r.Context().Value(sessionKey).(string)
	return hash
}

// GetUserID retrieves user ID from request context
func GetUserID(r *http.Request) int {
	if id, ok := r.Context().Value(UserIDKey).(int); ok {
		return id
	}
	return 0
}

// GetUserRole retrieves user role from request context
func GetUserRole(r *http.Request) string {
	if role, ok := r.Context().Value(UserRoleKey).(string); ok {
		return role
	}
	return ""
}

// GetRequestID retrieves request ID from context
func GetRequestID(r *http.Request) string {
	if id, ok := r.Context().Value(RequestIDKey).(string); ok {
		return id
	}
	return ""
}

// generateRequestID creates a new random request ID
func generateRequestID() string {
	b := make([]byte, 16)
	rand.Read(b)
	return hex.EncodeToString(b)
}

// RequestID middleware injects a unique request ID for distributed tracing
func RequestID(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		// Check if request already has an ID (from upstream proxy/load balancer)
		id := r.Header.Get("X-Request-ID")
		if id == "" {
			id = generateRequestID()
		}

		// Add to response headers for client correlation
		w.Header().Set("X-Request-ID", id)

		ctx := context.WithValue(r.Context(), RequestIDKey, id)
		next.ServeHTTP(w, r.WithContext(ctx))
	})
}

// Logger middleware with structured logging including User-Agent
func Logger(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		start := time.Now()

		rw := &responseWriter{ResponseWriter: w, statusCode: http.StatusOK}
		next.ServeHTTP(rw, r)

		duration := time.Since(start)

		slog.Info("request",
			"request_id", GetRequestID(r),
			"method", r.Method,
			"path", r.URL.Path,
			"status", rw.statusCode,
			"duration_ms", duration.Milliseconds(),
			"ip", GetClientIP(r),
			"user_agent", r.Header.Get("User-Agent"),
			"user_id", GetUserID(r),
		)
	})
}

type responseWriter struct {
	http.ResponseWriter
	statusCode int
}

func (rw *responseWriter) WriteHeader(code int) {
	rw.statusCode = code
	rw.ResponseWriter.WriteHeader(code)
}

// Unwrap lets http.ResponseController reach the connection (used for long downloads)
func (rw *responseWriter) Unwrap() http.ResponseWriter { return rw.ResponseWriter }

func sessionToken(r *http.Request) string {
	if cookie, err := r.Cookie(SessionCookie); err == nil {
		return cookie.Value
	}
	token, _ := strings.CutPrefix(r.Header.Get("Authorization"), "Bearer ")
	return token
}

// Auth middleware validates session and propagates user context
func Auth(db *sql.DB, next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		token := sessionToken(r)
		if token == "" {
			http.Error(w, "Unauthorized", http.StatusUnauthorized)
			return
		}

		tokenHash := auth.HashToken(token)

		var userID int
		var role string
		var mustChange bool
		err := db.QueryRow(`
			SELECT s.user_id, u.role, COALESCE(u.must_change_password, 0) <> 0
			FROM sessions s 
			JOIN users u ON s.user_id = u.id 
			WHERE s.token_hash = ? AND s.expires_at > CURRENT_TIMESTAMP`,
			tokenHash).Scan(&userID, &role, &mustChange)
		if err != nil {
			http.Error(w, "Unauthorized (Invalid/Expired)", http.StatusUnauthorized)
			return
		}

		// Until the default password is replaced, only changing it and leaving work
		if mustChange && r.URL.Path != "/users/password" && r.URL.Path != "/logout" {
			http.Error(w, "password_change_required", http.StatusForbidden)
			return
		}

		ctx := context.WithValue(r.Context(), UserIDKey, userID)
		ctx = context.WithValue(ctx, UserRoleKey, role)
		ctx = context.WithValue(ctx, sessionKey, tokenHash)

		next.ServeHTTP(w, r.WithContext(ctx))
	})
}

// RequireAdmin middleware ensures user has admin role
func RequireAdmin(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		role := GetUserRole(r)
		if role != "admin" {
			http.Error(w, "Forbidden (Admin Required)", http.StatusForbidden)
			return
		}
		next.ServeHTTP(w, r)
	})
}

// SecurityHeaders adds security headers to all responses
func SecurityHeaders(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("X-Content-Type-Options", "nosniff")
		w.Header().Set("X-Frame-Options", "DENY")
		w.Header().Set("X-XSS-Protection", "1; mode=block")
		w.Header().Set("Referrer-Policy", "strict-origin-when-cross-origin")
		w.Header().Set("Content-Security-Policy", "default-src 'self'; script-src 'self' 'unsafe-inline'; style-src 'self' 'unsafe-inline'")
		next.ServeHTTP(w, r)
	})
}

// LocalOrAdmin allows a program on this host (monitoring, CLI) or a logged-in admin.
// Anything that came through the proxy has a proxy header and needs the login.
func LocalOrAdmin(db *sql.DB, next http.Handler) http.Handler {
	admin := Auth(db, RequireAdmin(next))
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if isLoopbackPeer(r) && !isProxied(r) {
			next.ServeHTTP(w, r)
			return
		}
		admin.ServeHTTP(w, r)
	})
}

// MaxBody limits request bodies; no request to this API needs more
func MaxBody(limit int64, next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		r.Body = http.MaxBytesReader(w, r.Body, limit)
		next.ServeHTTP(w, r)
	})
}

// JSONErrors turns plain text errors (http.Error, and the router's 404/405) into
// {"error": "..."}, so clients can always read them the same way.
func JSONErrors(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		jw := &jsonErrorWriter{ResponseWriter: w}
		next.ServeHTTP(jw, r)
		jw.finish()
	})
}

type jsonErrorWriter struct {
	http.ResponseWriter
	wrote   bool
	isError bool // a plain text error is being collected in text
	status  int
	text    strings.Builder
}

func (w *jsonErrorWriter) Unwrap() http.ResponseWriter { return w.ResponseWriter }

func (w *jsonErrorWriter) WriteHeader(code int) {
	if w.wrote {
		return
	}
	w.wrote = true
	contentType := w.Header().Get("Content-Type")
	if code >= 400 && (contentType == "" || strings.HasPrefix(contentType, "text/plain")) {
		w.isError, w.status = true, code
		return
	}
	w.ResponseWriter.WriteHeader(code)
}

func (w *jsonErrorWriter) Write(b []byte) (int, error) {
	if !w.wrote {
		w.WriteHeader(http.StatusOK)
	}
	if w.isError {
		return w.text.Write(b)
	}
	return w.ResponseWriter.Write(b)
}

func (w *jsonErrorWriter) finish() {
	if !w.isError {
		return
	}
	message := strings.TrimSpace(w.text.String())
	if message == "" {
		message = http.StatusText(w.status)
	}
	w.Header().Set("Content-Type", "application/json")
	w.Header().Del("Content-Length")
	w.ResponseWriter.WriteHeader(w.status)
	json.NewEncoder(w.ResponseWriter).Encode(map[string]string{"error": message})
}
