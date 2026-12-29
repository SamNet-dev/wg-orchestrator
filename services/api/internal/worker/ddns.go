package worker

import (
	"bytes"
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log/slog"
	"net"
	"net/http"
	"net/url"
	"strings"
	"sync"
	"syscall"
	"time"

	"github.com/SamNet-dev/wg-orchestrator/services/api/internal/auth"
	"github.com/SamNet-dev/wg-orchestrator/services/api/internal/wgconf"
)

// DDNSConfig is the JSON in feature_flags, key 'ddns'. The CLI writes the same row.
type DDNSConfig struct {
	Enabled    bool   `json:"-"`
	Provider   string `json:"provider"`
	Domain     string `json:"domain,omitempty"`
	Token      string `json:"token,omitempty"`
	WebhookURL string `json:"webhook_url,omitempty"`
	Interval   int    `json:"interval_minutes,omitempty"`
}

// ddnsPublished is what the provider has now (system_config 'ddns_published').
type ddnsPublished struct {
	Provider string `json:"provider"`
	Target   string `json:"target"` // domain, or webhook URL
	IPv4     string `json:"ipv4"`
	IPv6     string `json:"ipv6"`
	At       int64  `json:"at"`
}

const (
	defaultInterval = 5 * time.Minute
	minAgreeing     = 3 // of 6 IP services that must return the same address
	// Not wan_ip: that is saved on install, before anything is published.
	publishedKey = "ddns_published"
)

// Changed in tests.
var (
	duckURL       = "https://www.duckdns.org/update"
	cloudflareAPI = "https://api.cloudflare.com/client/v4"
	ipv4Services  = []string{"https://ifconfig.me/ip", "https://icanhazip.com", "https://ipinfo.io/ip", "https://api.ipify.org", "https://checkip.amazonaws.com", "https://ident.me"}
	ipv6Services  = []string{"https://api6.ipify.org", "https://ipv6.icanhazip.com", "https://v6.ident.me", "https://ipv6.wtfismyip.com/text", "https://ipv6.ident.me", "https://v6.ipinfo.io/ip"}
	httpClient    = &http.Client{Timeout: 10 * time.Second}
	webhookClient = &http.Client{Timeout: 10 * time.Second, Transport: &http.Transport{
		// Checked on the real connection, so redirects and DNS tricks cannot reach the LAN.
		DialContext: (&net.Dialer{Timeout: 5 * time.Second, Control: func(_, addr string, _ syscall.RawConn) error {
			host, _, _ := net.SplitHostPort(addr)
			if !wgconf.IsPublicIP(net.ParseIP(host)) {
				return errors.New("webhook address is not public")
			}
			return nil
		}}).DialContext}}
)

var (
	ddnsRun  sync.Mutex // one update at a time
	ddnsMu   sync.Mutex // guards the two fields below
	lastErr  string
	fails    int
	ddnsWake = make(chan struct{}, 1)
)

// WakeDDNS makes the worker check now, for example after the settings changed.
func WakeDDNS() {
	select {
	case ddnsWake <- struct{}{}:
	default:
	}
}

// LoadDDNS reads the settings with the token in plain text.
func LoadDDNS(db *sql.DB) (DDNSConfig, error) {
	var c DDNSConfig
	var raw sql.NullString
	err := db.QueryRow("SELECT COALESCE(enabled,0)+0, config FROM feature_flags WHERE key='ddns'").Scan(&c.Enabled, &raw)
	if errors.Is(err, sql.ErrNoRows) {
		return c, nil
	}
	if err != nil {
		return c, err
	}
	if raw.String != "" {
		if err := json.Unmarshal([]byte(raw.String), &c); err != nil {
			return c, fmt.Errorf("DDNS settings are damaged: %w", err)
		}
	}
	if plain, err := auth.Decrypt(c.Token); c.Token != "" && err == nil { // the CLI saves plain text
		c.Token = plain
	}
	return c, nil
}

// SaveDDNS checks and saves the settings. An empty token keeps the saved one.
func SaveDDNS(db *sql.DB, c DDNSConfig) error {
	old, err := LoadDDNS(db)
	if err != nil {
		slog.Warn("Replacing unreadable DDNS settings", "error", err)
	}
	c.Domain, c.Token = strings.ToLower(strings.TrimSpace(c.Domain)), strings.TrimSpace(c.Token)
	c.WebhookURL = strings.TrimSpace(c.WebhookURL)
	if c.Interval <= 0 {
		c.Interval = old.Interval
	}
	if c.Provider == old.Provider {
		if c.Token == "" {
			c.Token = old.Token
		}
		if c.WebhookURL == "" {
			c.WebhookURL = old.WebhookURL
		}
	}
	if c.Enabled {
		if err := c.check(); err != nil {
			return err
		}
	}
	if c.Token != "" {
		enc, err := auth.Encrypt(c.Token)
		if err != nil {
			return err
		}
		c.Token = enc
	}
	raw, err := json.Marshal(c)
	if err != nil {
		return err
	}
	if _, err := db.Exec("INSERT OR REPLACE INTO feature_flags (key, enabled, config) VALUES ('ddns', ?, ?)", c.Enabled, string(raw)); err != nil {
		return err
	}
	// Clients must not depend on a name that is no longer updated.
	if host := wgconf.GetConfig(db, "endpoint_hostname"); host != "" && host == old.host() && (!c.Enabled || c.host() != host) {
		if err := wgconf.SetConfig(db, "endpoint_hostname", ""); err != nil {
			return err
		}
	}
	setResult(nil)
	WakeDDNS()
	return nil
}

func (c DDNSConfig) check() error {
	bad := func(msg string) error { return &wgconf.Error{Status: 400, Msg: msg} }
	switch c.Provider {
	case "duckdns", "cloudflare":
		if c.host() == "" || strings.ContainsAny(c.Domain, " /&?#") {
			return bad("Enter the domain that DDNS should update.")
		}
		if c.Token == "" {
			return bad("Enter the API token of your DDNS provider.")
		}
	case "webhook":
		if u, err := url.Parse(c.WebhookURL); err != nil || u.Host == "" || (u.Scheme != "http" && u.Scheme != "https") {
			return bad("Enter the webhook URL (http:// or https://).")
		}
	default:
		return bad("Choose a DDNS provider: duckdns, cloudflare or webhook.")
	}
	return nil
}

// host is the full name clients can connect to, or "".
func (c DDNSConfig) host() string {
	if c.Provider == "duckdns" && c.Domain != "" {
		return strings.TrimSuffix(c.Domain, ".duckdns.org") + ".duckdns.org"
	}
	return c.Domain
}

func (c DDNSConfig) target() string {
	if c.Provider == "webhook" {
		return c.WebhookURL
	}
	return c.host()
}

func setResult(err error) {
	ddnsMu.Lock()
	defer ddnsMu.Unlock()
	if err == nil {
		lastErr, fails = "", 0
		return
	}
	lastErr = err.Error()
	fails++
}

// DDNSWorker keeps the DNS name pointing at the current public IP.
func DDNSWorker(db *sql.DB) {
	importOldDDNS(db)
	wait := 5 * time.Second // let the network come up
	for {
		select {
		case <-ddnsWake:
		case <-time.After(wait):
		}
		wait = defaultInterval
		c, err := LoadDDNS(db)
		if err != nil {
			slog.Error("[DDNS] Settings not readable", "error", err)
			continue
		}
		if c.Interval > 0 && c.Interval <= 1440 {
			wait = time.Duration(c.Interval) * time.Minute
		}
		if !c.Enabled {
			continue
		}
		if err := updateDDNS(db, c, false); err != nil {
			ddnsMu.Lock()
			wait = backoff(wait, fails)
			ddnsMu.Unlock()
			slog.Warn("[DDNS] Update failed", "provider", c.Provider, "error", err, "retry_in", wait.String())
		}
	}
}

// backoff doubles the wait after each failure, up to an hour.
func backoff(base time.Duration, failures int) time.Duration {
	d := base
	for ; failures > 1 && d < time.Hour; failures-- {
		d *= 2
	}
	return min(d, max(time.Hour, base))
}

// ForceUpdate publishes the address now, even if it did not change.
func ForceUpdate(db *sql.DB) error {
	c, err := LoadDDNS(db)
	if err != nil {
		return err
	}
	if !c.Enabled {
		return &wgconf.Error{Status: 409, Msg: "DDNS is not enabled. Save the settings with DDNS enabled first."}
	}
	if err := updateDDNS(db, c, true); err != nil {
		return &wgconf.Error{Status: 502, Msg: "DDNS update failed: " + err.Error()}
	}
	return nil
}

func updateDDNS(db *sql.DB, c DDNSConfig, force bool) (err error) {
	ddnsRun.Lock()
	defer ddnsRun.Unlock()
	defer func() { setResult(err) }()

	if err := c.check(); err != nil {
		return err
	}
	ipv4 := detectIPv4()
	if ipv4 == "" {
		return errors.New("the public IPv4 address could not be found")
	}
	ipv6 := agreedIP(ipv6Services, true)

	last := published(db)
	now := ddnsPublished{Provider: c.Provider, Target: c.target(), IPv4: ipv4, IPv6: ipv6, At: time.Now().Unix()}
	same := last.Provider == now.Provider && last.Target == now.Target && last.IPv4 == ipv4 && (ipv6 == "" || last.IPv6 == ipv6)
	if !same || force {
		switch c.Provider {
		case "duckdns":
			err = updateDuckDNS(c, ipv4, ipv6)
		case "cloudflare":
			err = updateCloudflare(c, ipv4, ipv6)
		case "webhook":
			err = updateWebhook(c, ipv4, ipv6)
		}
		if err != nil {
			return hideURL(err)
		}
		raw, _ := json.Marshal(now)
		if err := wgconf.SetConfig(db, publishedKey, string(raw)); err != nil {
			return err
		}
		slog.Info("[DDNS] Address published", "provider", c.Provider, "domain", c.host(), "ipv4", ipv4, "ipv6", ipv6)
		if _, err := db.Exec("INSERT INTO audit_logs (user_id, action, target, details) VALUES (0, 'DDNS_UPDATE', ?, ?)", c.host(), "Published "+ipv4); err != nil {
			slog.Error("Audit log write failed", "error", err)
		}
	}
	if wgconf.GetConfig(db, "wan_ip") != ipv4 {
		if err := wgconf.SetConfig(db, "wan_ip", ipv4); err != nil {
			return err
		}
	}
	// New client configs should use the name; an address chosen by the user stays.
	if c.host() != "" && c.Provider != "webhook" && wgconf.GetConfig(db, "endpoint_hostname") == "" {
		return wgconf.SetConfig(db, "endpoint_hostname", c.host())
	}
	return nil
}

func published(db *sql.DB) (p ddnsPublished) {
	json.Unmarshal([]byte(wgconf.GetConfig(db, publishedKey)), &p)
	return p
}

// hideURL drops the request URL from an error: DuckDNS has the token in it.
func hideURL(err error) error {
	var ue *url.Error
	if errors.As(err, &ue) {
		return ue.Err
	}
	return err
}

func detectIPv4() string {
	if ip := agreedIP(ipv4Services, false); ip != "" {
		return ip
	}
	// Without the services only an address on our own interface helps, if it is public.
	conn, err := net.Dial("udp4", "8.8.8.8:80") // sends nothing
	if err != nil {
		return ""
	}
	defer conn.Close()
	if ip := conn.LocalAddr().(*net.UDPAddr).IP; wgconf.IsPublicIP(ip) {
		return ip.String()
	}
	return ""
}

// agreedIP returns the public address that enough services agree on, or "".
func agreedIP(services []string, v6 bool) string {
	answers := make(chan string, len(services))
	for _, u := range services {
		go func() {
			ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
			defer cancel()
			body, _, err := call(ctx, httpClient, "GET", u, nil, "")
			ip := net.ParseIP(strings.TrimSpace(string(body)))
			if err != nil || !wgconf.IsPublicIP(ip) || (ip.To4() == nil) != v6 {
				answers <- ""
				return
			}
			answers <- ip.String()
		}()
	}
	votes := map[string]int{}
	for range services {
		ip := <-answers
		if votes[ip]++; ip != "" && votes[ip] >= minAgreeing {
			return ip
		}
	}
	return ""
}

// call does one request and returns the body and status code.
func call(ctx context.Context, client *http.Client, method, u string, body any, bearer string) ([]byte, int, error) {
	var in io.Reader
	if body != nil {
		b, err := json.Marshal(body)
		if err != nil {
			return nil, 0, err
		}
		in = bytes.NewReader(b)
	}
	req, err := http.NewRequestWithContext(ctx, method, u, in)
	if err != nil {
		return nil, 0, err
	}
	if body != nil {
		req.Header.Set("Content-Type", "application/json")
	}
	if bearer != "" {
		req.Header.Set("Authorization", "Bearer "+bearer)
	}
	resp, err := client.Do(req)
	if err != nil {
		return nil, 0, err
	}
	defer resp.Body.Close()
	out, err := io.ReadAll(io.LimitReader(resp.Body, 1<<20))
	return out, resp.StatusCode, err
}

func updateDuckDNS(c DDNSConfig, ipv4, ipv6 string) error {
	q := url.Values{"domains": {strings.TrimSuffix(c.Domain, ".duckdns.org")}, "token": {c.Token}, "ip": {ipv4}}
	if ipv6 != "" {
		q.Set("ipv6", ipv6)
	}
	body, _, err := call(context.Background(), httpClient, "GET", duckURL+"?"+q.Encode(), nil, "")
	if err != nil {
		return err
	}
	if !strings.HasPrefix(strings.TrimSpace(string(body)), "OK") {
		return errors.New("DuckDNS refused the update: check the domain and token")
	}
	return nil
}

// cloudflare calls the v4 API and decodes "result" into out.
func cloudflare(c DDNSConfig, method, path string, body, out any) error {
	raw, code, err := call(context.Background(), httpClient, method, cloudflareAPI+path, body, c.Token)
	if err != nil {
		return err
	}
	var reply struct {
		Success bool
		Errors  []struct{ Message string }
		Result  json.RawMessage
	}
	if err := json.Unmarshal(raw, &reply); err != nil {
		return fmt.Errorf("Cloudflare sent an unexpected reply (HTTP %d)", code)
	}
	if !reply.Success {
		if len(reply.Errors) > 0 {
			return fmt.Errorf("Cloudflare: %s", reply.Errors[0].Message)
		}
		return fmt.Errorf("Cloudflare returned HTTP %d", code)
	}
	if out == nil {
		return nil
	}
	return json.Unmarshal(reply.Result, out)
}

func updateCloudflare(c DDNSConfig, ipv4, ipv6 string) error {
	type item struct{ ID string }
	var zone string
	// vpn.example.co.uk: try the longest name first, down to two labels.
	for name := c.Domain; strings.Contains(name, ".") && zone == ""; _, name, _ = strings.Cut(name, ".") {
		var zones []item
		if err := cloudflare(c, "GET", "/zones?name="+url.QueryEscape(name), nil, &zones); err != nil {
			return err
		}
		if len(zones) > 0 {
			zone = zones[0].ID
		}
	}
	if zone == "" {
		return fmt.Errorf("Cloudflare: no zone found for %s with this token (it needs Zone:Read and DNS:Edit)", c.Domain)
	}
	for _, r := range []struct{ kind, ip string }{{"A", ipv4}, {"AAAA", ipv6}} {
		if r.ip == "" {
			continue
		}
		var records []item
		base := "/zones/" + zone + "/dns_records"
		if err := cloudflare(c, "GET", base+"?type="+r.kind+"&name="+url.QueryEscape(c.Domain), nil, &records); err != nil {
			return err
		}
		// Not proxied: Cloudflare's proxy does not carry WireGuard (UDP).
		record := map[string]any{"type": r.kind, "name": c.Domain, "content": r.ip, "ttl": 60, "proxied": false}
		method, path := "POST", base
		if len(records) > 0 {
			method, path = "PATCH", base+"/"+records[0].ID
		}
		if err := cloudflare(c, method, path, record, nil); err != nil {
			return err
		}
	}
	return nil
}

func updateWebhook(c DDNSConfig, ipv4, ipv6 string) error {
	payload := map[string]string{"ipv4": ipv4, "ipv6": ipv6, "domain": c.Domain}
	_, code, err := call(context.Background(), webhookClient, "POST", c.WebhookURL, payload, c.Token)
	if err == nil && code >= 400 {
		err = fmt.Errorf("the webhook returned HTTP %d", code)
	}
	return err
}

// DDNSStatus is what the UI shows. LastUpdate is nil when nothing was published yet.
type DDNSStatus struct {
	Enabled    bool    `json:"enabled"`
	Provider   string  `json:"provider"`
	Domain     string  `json:"domain"`
	CurrentIP  string  `json:"current_ip"`
	LastUpdate *string `json:"last_update"`
	LastError  string  `json:"last_error"`
	Fails      int     `json:"consecutive_fails"`
}

func GetDDNSStatus(db *sql.DB) (DDNSStatus, error) {
	c, err := LoadDDNS(db)
	if err != nil {
		return DDNSStatus{}, err
	}
	s := DDNSStatus{Enabled: c.Enabled, Provider: c.Provider, Domain: c.host()}
	if p := published(db); p.At > 0 && p.Provider == c.Provider && p.Target == c.target() {
		at := time.Unix(p.At, 0).UTC().Format(time.RFC3339)
		s.CurrentIP, s.LastUpdate = p.IPv4, &at
	}
	ddnsMu.Lock()
	s.LastError, s.Fails = lastErr, fails
	ddnsMu.Unlock()
	return s, nil
}

// importOldDDNS moves settings that the Web UI used to save where nothing read them.
func importOldDDNS(db *sql.DB) {
	raw := wgconf.GetConfig(db, "ddns_config")
	if raw == "" {
		return
	}
	c, err := LoadDDNS(db)
	if err == nil && c.Provider == "" {
		var old DDNSConfig
		if json.Unmarshal([]byte(raw), &old) == nil {
			old.Enabled = wgconf.GetConfig(db, "ddns_enabled") == "true"
			var bad *wgconf.Error
			if err = SaveDDNS(db, old); errors.As(err, &bad) { // incomplete: keep it, switched off
				old.Enabled = false
				err = SaveDDNS(db, old)
			}
		}
	}
	if err == nil {
		_, err = db.Exec("DELETE FROM system_config WHERE key IN ('ddns_config', 'ddns_enabled')")
	}
	if err != nil {
		slog.Warn("[DDNS] Old Web UI settings were not taken over", "error", err)
	}
}
