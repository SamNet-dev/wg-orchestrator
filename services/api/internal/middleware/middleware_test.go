package middleware

import (
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"
)

func request(remote string, headers ...string) *http.Request {
	r := httptest.NewRequest("GET", "/", nil)
	r.RemoteAddr = remote
	for i := 0; i < len(headers); i += 2 {
		r.Header.Set(headers[i], headers[i+1])
	}
	return r
}

func TestClientIP(t *testing.T) {
	for _, c := range []struct{ name, remote, header, value, want string }{
		{"nginx on this host", "127.0.0.1:1", "X-Real-IP", "192.168.1.50", "192.168.1.50"},
		{"nginx over IPv6", "[::1]:1", "X-Real-IP", "2001:db8::5", "2001:db8::5"},
		{"client-written X-Forwarded-For", "127.0.0.1:1", "X-Forwarded-For", "9.9.9.9", "127.0.0.1"},
		{"LAN client writes X-Real-IP", "192.168.1.50:1", "X-Real-IP", "9.9.9.9", "192.168.1.50"},
		{"junk in X-Real-IP", "127.0.0.1:1", "X-Real-IP", "junk", "127.0.0.1"},
		{"plain IPv6", "[2001:db8::7]:1", "", "", "2001:db8::7"},
	} {
		if got := GetClientIP(request(c.remote, c.header, c.value)); got != c.want {
			t.Errorf("%s: %s, want %s", c.name, got, c.want)
		}
	}
	a := ClientKey(request("[2001:db8:1:2::1]:1"))
	b := ClientKey(request("[2001:db8:1:2:ffff::9]:1"))
	if a != b {
		t.Errorf("one /64 counts as several clients: %s %s", a, b)
	}
}

func TestRateLimiterIsPerClient(t *testing.T) {
	rl := NewBoundedRateLimiter(2, 3, time.Minute)
	defer rl.Stop()
	h := limitWith(rl, "slow down", http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {}))
	get := func(ip string) int {
		w := httptest.NewRecorder()
		h.ServeHTTP(w, request("127.0.0.1:1", "X-Real-IP", ip))
		return w.Code
	}
	for i := 0; i < 3; i++ {
		if code := get("192.168.1.50"); code != 200 {
			t.Fatal(code)
		}
	}
	if code := get("192.168.1.50"); code != 429 {
		t.Errorf("4th request: %d", code)
	}
	if code := get("192.168.1.60"); code != 200 {
		t.Errorf("another LAN client shares the limit: %d", code)
	}
	get("192.168.1.70") // over maxSize: the oldest goes
	if len(rl.visitors) != 2 {
		t.Errorf("%d entries kept, want 2", len(rl.visitors))
	}
}

func TestIsHTTPS(t *testing.T) {
	if !IsHTTPS(request("127.0.0.1:1", "X-Forwarded-Proto", "https")) {
		t.Error("https through nginx not seen")
	}
	if IsHTTPS(request("127.0.0.1:1", "X-Forwarded-Proto", "http")) || IsHTTPS(request("192.168.1.5:1", "X-Forwarded-Proto", "https")) {
		t.Error("http taken for https")
	}
}

func TestJSONErrors(t *testing.T) {
	run := func(f http.HandlerFunc) *httptest.ResponseRecorder {
		w := httptest.NewRecorder()
		JSONErrors(f).ServeHTTP(w, request("127.0.0.1:1"))
		return w
	}
	w := run(func(w http.ResponseWriter, r *http.Request) { http.Error(w, `say "hi"`, 409) })
	if w.Code != 409 || strings.TrimSpace(w.Body.String()) != `{"error":"say \"hi\""}` || w.Header().Get("Content-Type") != "application/json" {
		t.Errorf("%d %s", w.Code, w.Body)
	}
	w = run(func(w http.ResponseWriter, r *http.Request) { w.WriteHeader(404) })
	if strings.TrimSpace(w.Body.String()) != `{"error":"Not Found"}` {
		t.Errorf("empty body: %s", w.Body)
	}
	w = run(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		w.WriteHeader(400)
		w.Write([]byte(`{"error":"x"}`))
	})
	if w.Body.String() != `{"error":"x"}` {
		t.Errorf("JSON error was changed: %s", w.Body)
	}
	w = run(func(w http.ResponseWriter, r *http.Request) { w.Write([]byte("fine")) })
	if w.Code != 200 || w.Body.String() != "fine" {
		t.Errorf("normal answer was changed: %d %s", w.Code, w.Body)
	}
}
