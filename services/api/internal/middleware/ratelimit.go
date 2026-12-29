package middleware

import (
	"context"
	"crypto/rand"
	"crypto/subtle"
	"encoding/base64"
	"net"
	"net/http"
	"sync"
	"time"
)

const (
	csrfCookieName = "csrf_token"
	csrfHeaderName = "X-CSRF-Token"
	csrfTokenLen   = 32
)

// CSRFToken generates a new CSRF token
func generateCSRFToken() (string, error) {
	b := make([]byte, csrfTokenLen)
	if _, err := rand.Read(b); err != nil {
		return "", err
	}
	return base64.URLEncoding.EncodeToString(b), nil
}

// CSRF middleware implements double-submit cookie pattern
func CSRF(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		// GET/HEAD/OPTIONS are safe methods - just ensure token exists
		if r.Method == "GET" || r.Method == "HEAD" || r.Method == "OPTIONS" {
			ensureCSRFCookie(w, r)
			next.ServeHTTP(w, r)
			return
		}

		// For state-changing methods (POST/PUT/DELETE), validate token
		cookie, err := r.Cookie(csrfCookieName)
		if err != nil {
			http.Error(w, "CSRF token missing", http.StatusForbidden)
			return
		}

		headerToken := r.Header.Get(csrfHeaderName)
		if headerToken == "" {
			// Also check form field for traditional form submissions
			headerToken = r.FormValue("csrf_token")
		}

		if headerToken == "" {
			http.Error(w, "CSRF token not provided", http.StatusForbidden)
			return
		}

		// Constant-time comparison to prevent timing attacks
		if subtle.ConstantTimeCompare([]byte(cookie.Value), []byte(headerToken)) != 1 {
			http.Error(w, "CSRF token invalid", http.StatusForbidden)
			return
		}

		next.ServeHTTP(w, r)
	})
}

func ensureCSRFCookie(w http.ResponseWriter, r *http.Request) {
	if _, err := r.Cookie(csrfCookieName); err != nil {
		token, _ := generateCSRFToken()
		http.SetCookie(w, &http.Cookie{
			Name:     csrfCookieName,
			Value:    token,
			Path:     "/",
			HttpOnly: false, // Must be readable by JS
			Secure:   IsHTTPS(r),
			SameSite: http.SameSiteStrictMode,
			MaxAge:   86400, // 24 hours
		})
	}
}

// Rate limiter with bounded memory and LRU eviction
type boundedVisitor struct {
	lastSeen time.Time
	count    int
}

type BoundedRateLimiter struct {
	visitors map[string]*boundedVisitor
	order    []string // LRU order tracking
	mu       sync.Mutex
	maxSize  int
	limit    int
	window   time.Duration
	ctx      context.Context
	cancel   context.CancelFunc
}

var globalLimiter = NewBoundedRateLimiter(100000, 300, time.Minute) // 100k IPs max, 300 req/min
var loginLimiter = NewBoundedRateLimiter(10000, 5, time.Minute)     // 10k IPs max, 5 login attempts/min

func NewBoundedRateLimiter(maxSize, limit int, window time.Duration) *BoundedRateLimiter {
	ctx, cancel := context.WithCancel(context.Background())
	rl := &BoundedRateLimiter{
		visitors: make(map[string]*boundedVisitor),
		order:    make([]string, 0, maxSize),
		maxSize:  maxSize,
		limit:    limit,
		window:   window,
		ctx:      ctx,
		cancel:   cancel,
	}
	go rl.cleanup()
	return rl
}

func (rl *BoundedRateLimiter) cleanup() {
	ticker := time.NewTicker(10 * time.Minute)
	defer ticker.Stop()
	for {
		select {
		case <-ticker.C:
			rl.mu.Lock()
			now := time.Now()
			newOrder := make([]string, 0, len(rl.order))
			for _, ip := range rl.order {
				if v, ok := rl.visitors[ip]; ok {
					if now.Sub(v.lastSeen) > 10*time.Minute {
						delete(rl.visitors, ip)
					} else {
						newOrder = append(newOrder, ip)
					}
				}
			}
			rl.order = newOrder
			rl.mu.Unlock()
		case <-rl.ctx.Done():
			return
		}
	}
}

// Stop gracefully stops the rate limiter cleanup goroutine
func (rl *BoundedRateLimiter) Stop() {
	rl.cancel()
}

func (rl *BoundedRateLimiter) evictOldest() {
	if len(rl.order) > 0 {
		oldest := rl.order[0]
		rl.order = rl.order[1:]
		delete(rl.visitors, oldest)
	}
}

// allow counts one request for key and reports whether it is within the limit
func (rl *BoundedRateLimiter) allow(key string) bool {
	rl.mu.Lock()
	defer rl.mu.Unlock()

	v, exists := rl.visitors[key]
	if !exists {
		if len(rl.visitors) >= rl.maxSize {
			rl.evictOldest()
		}
		rl.visitors[key] = &boundedVisitor{time.Now(), 1}
		rl.order = append(rl.order, key)
		return true
	}
	if time.Since(v.lastSeen) > rl.window {
		v.lastSeen = time.Now()
		v.count = 1
		return true
	}
	if v.count >= rl.limit {
		return false
	}
	v.count++
	return true
}

func remoteIP(r *http.Request) string {
	host, _, err := net.SplitHostPort(r.RemoteAddr)
	if err != nil {
		return r.RemoteAddr
	}
	return host
}

func isLoopbackPeer(r *http.Request) bool {
	ip := net.ParseIP(remoteIP(r))
	return ip != nil && ip.IsLoopback()
}

func isProxied(r *http.Request) bool {
	for _, name := range []string{"X-Real-IP", "X-Forwarded-For", "X-Forwarded-Proto", "Forwarded"} {
		if r.Header.Get(name) != "" {
			return true
		}
	}
	return false
}

// GetClientIP returns the address of the client. nginx on this host sets X-Real-IP
// itself; X-Forwarded-For can be written by the client and is never used.
func GetClientIP(r *http.Request) string {
	if isLoopbackPeer(r) {
		if ip := net.ParseIP(r.Header.Get("X-Real-IP")); ip != nil {
			return ip.String()
		}
	}
	return remoteIP(r)
}

// ClientKey is the address to count requests for. One IPv6 client usually owns a whole /64.
func ClientKey(r *http.Request) string {
	client := GetClientIP(r)
	if ip := net.ParseIP(client); ip != nil && ip.To4() == nil {
		return ip.Mask(net.CIDRMask(64, 128)).String()
	}
	return client
}

// IsHTTPS reports whether the browser is using https, directly or through nginx on this host
func IsHTTPS(r *http.Request) bool {
	return r.TLS != nil || (isLoopbackPeer(r) && r.Header.Get("X-Forwarded-Proto") == "https")
}

// StopGlobalLimiter stops the rate limiter cleanup goroutines
func StopGlobalLimiter() {
	globalLimiter.Stop()
	loginLimiter.Stop()
}

// RateLimitMiddleware applies rate limiting to http.Handler
func RateLimitMiddleware(next http.Handler) http.Handler {
	return limitWith(globalLimiter, "Too many requests. Try again in a minute.", next)
}

// LoginRateLimitMiddleware applies tighter rate limiting to login attempts
func LoginRateLimitMiddleware(next http.Handler) http.Handler {
	return limitWith(loginLimiter, "Too many login attempts. Try again in a minute.", next)
}

func limitWith(rl *BoundedRateLimiter, message string, next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if !rl.allow(ClientKey(r)) {
			w.Header().Set("Retry-After", "60")
			http.Error(w, message, http.StatusTooManyRequests)
			return
		}
		next.ServeHTTP(w, r)
	})
}
