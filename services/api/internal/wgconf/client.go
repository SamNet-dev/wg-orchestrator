package wgconf

import (
	"context"
	"database/sql"
	"errors"
	"fmt"
	"io"
	"log/slog"
	"net"
	"net/http"
	"os"
	"regexp"
	"slices"
	"strconv"
	"strings"
	"time"

	"github.com/SamNet-dev/wg-orchestrator/services/api/internal/auth"
	"github.com/SamNet-dev/wg-orchestrator/services/api/internal/config"
)

const (
	DefaultMTU  = "1380"
	DefaultDNS  = "1.1.1.1, 8.8.8.8"
	defaultPort = "51820"
)

var hostnameRe = regexp.MustCompile(`^([a-zA-Z0-9]([a-zA-Z0-9-]*[a-zA-Z0-9])?)(\.[a-zA-Z0-9]([a-zA-Z0-9-]*[a-zA-Z0-9])?)*$`)

// ClientSettings is the part of a client config that is the same for every peer.
type ClientSettings struct{ DNS, MTU, Endpoint, ServerKey, Subnet string }

// GetConfig reads one system_config value ("" when missing).
func GetConfig(db *sql.DB, key string) string {
	var v sql.NullString
	if err := db.QueryRow("SELECT value FROM system_config WHERE key=?", key).Scan(&v); err != nil && !errors.Is(err, sql.ErrNoRows) {
		slog.Error("Reading setting failed", "key", key, "error", err)
	}
	return strings.TrimSpace(v.String)
}

func SetConfig(db *sql.DB, key, val string) error {
	_, err := db.Exec("INSERT OR REPLACE INTO system_config (key, value) VALUES (?, ?)", key, val)
	return err
}

// LoadClientSettings may look up the public IP on the network: call it without the lock.
func LoadClientSettings(db *sql.DB) (ClientSettings, error) {
	s := ClientSettings{DNS: GetConfig(db, "dns_server"), MTU: GetConfig(db, "mtu"), Subnet: vpnSubnet(db)}
	if s.DNS == "" {
		s.DNS = DefaultDNS
	}
	if s.MTU == "" {
		s.MTU = DefaultMTU
	}
	if s.ServerKey = serverPublicKey(); s.ServerKey == "" {
		return s, errors.New("the server's WireGuard public key was not found")
	}
	host := endpointHost(db)
	if host == "" {
		return s, &Error{409, "The server's public address is not known. Set the public IP or hostname on the server with 'samnet' first."}
	}
	port := GetConfig(db, "listen_port")
	if port == "" {
		port = defaultPort
	}
	s.Endpoint = net.JoinHostPort(host, port)
	return s, nil
}

// serverPublicKey is read every time: a restore can change it while the API runs.
func serverPublicKey() string {
	if b, err := os.ReadFile(config.Get().WGPublicKeyPath); err == nil && len(strings.TrimSpace(string(b))) == 44 {
		return strings.TrimSpace(string(b))
	}
	content, _ := os.ReadFile(confPath())
	for _, s := range split(string(content)) {
		if priv := value(s, "PrivateKey"); priv != "" {
			pub, _ := auth.GetPublicKeyFromPrivate(priv)
			return pub
		}
	}
	return ""
}

func validHost(h string) bool {
	if net.ParseIP(h) != nil {
		return true
	}
	// Digits and dots only is a mistyped IP, not a hostname.
	return strings.Trim(h, "0123456789.") != "" && len(h) <= 253 && hostnameRe.MatchString(h)
}

func endpointHost(db *sql.DB) string {
	for _, key := range []string{"endpoint_hostname", "wan_ip"} {
		if h := GetConfig(db, key); h != "" && validHost(h) {
			return h
		}
	}
	ip := lookupPublicIP()
	if ip != "" {
		if err := SetConfig(db, "wan_ip", ip); err != nil {
			slog.Error("Could not save the detected public IP", "error", err)
		}
	}
	return ip
}

// lookupPublicIP asks a web service for our public IPv4. Tests replace it.
var lookupPublicIP = func() string {
	client := http.Client{Timeout: 5 * time.Second, Transport: &http.Transport{
		DialContext: func(ctx context.Context, _, addr string) (net.Conn, error) {
			return (&net.Dialer{}).DialContext(ctx, "tcp4", addr)
		}}}
	resp, err := client.Get("https://ifconfig.me/ip")
	if err != nil {
		slog.Warn("Public IP lookup failed", "error", err)
		return ""
	}
	defer resp.Body.Close()
	b, _ := io.ReadAll(io.LimitReader(resp.Body, 64))
	ip := strings.TrimSpace(string(b))
	if resp.StatusCode != 200 || !IsPublicIP(net.ParseIP(ip)) {
		return ""
	}
	return ip
}

var cgnat = net.IPNet{IP: net.IPv4(100, 64, 0, 0).To4(), Mask: net.CIDRMask(10, 32)}

// IsPublicIP is false for nil, private, CGNAT, loopback and link-local addresses.
func IsPublicIP(ip net.IP) bool {
	return ip != nil && ip.IsGlobalUnicast() && !ip.IsPrivate() && !cgnat.Contains(ip)
}

// BuildClient is the only client config generator: file, download, QR and export all use it.
func BuildClient(priv string, p Peer, s ClientSettings) string {
	return fmt.Sprintf("[Interface]\nPrivateKey = %s\nAddress = %s/32\nDNS = %s\nMTU = %s\n\n"+
		"[Peer]\nPublicKey = %s\nAllowedIPs = %s\nEndpoint = %s\nPersistentKeepalive = 25\n",
		priv, p.IP, s.DNS, s.MTU, s.ServerKey, clientRoutes(p.Routes, s.Subnet), s.Endpoint)
}

const (
	routeAll  = "0.0.0.0/0, ::/0"
	routeVPN  = "vpn" // stands for the VPN subnet, so the setting survives a subnet change
	maxRoutes = 50
)

// NormalizeRoutes checks what the client sends through the tunnel: "" for everything, or
// a comma list of networks, addresses and the word vpn.
func NormalizeRoutes(s string) (string, error) {
	var out []string
	for _, r := range strings.Split(s, ",") {
		r = strings.ToLower(strings.TrimSpace(r))
		if r == "" {
			continue
		}
		if r != routeVPN {
			if ip := net.ParseIP(r); ip != nil {
				bits := 128
				if ip.To4() != nil {
					bits = 32
				}
				r = fmt.Sprintf("%s/%d", r, bits)
			}
			_, n, err := net.ParseCIDR(r)
			if err != nil {
				return "", &Error{400, "'" + r + "' is not a network. Use the form 192.168.1.0/24, or the word vpn for the VPN itself."}
			}
			if r = n.String(); r == "0.0.0.0/0" {
				return "", nil
			}
		}
		if !slices.Contains(out, r) {
			out = append(out, r)
		}
	}
	if len(out) > maxRoutes {
		return "", &Error{400, fmt.Sprintf("Too many networks, the limit is %d.", maxRoutes)}
	}
	return strings.Join(out, ","), nil
}

// clientRoutes is the AllowedIPs value for a client config.
func clientRoutes(routes, subnet string) string {
	if routes == "" {
		return routeAll
	}
	var out []string
	for _, r := range strings.Split(routes, ",") {
		if r == routeVPN {
			r = subnet
		}
		if r != "" && !slices.Contains(out, r) {
			out = append(out, r)
		}
	}
	if len(out) == 0 {
		return routeAll
	}
	return strings.Join(out, ", ")
}

type querier interface {
	QueryRow(string, ...any) *sql.Row
}

func vpnSubnet(db querier) string {
	var v sql.NullString
	db.QueryRow("SELECT value FROM system_config WHERE key='subnet_cidr'").Scan(&v)
	if _, n, err := net.ParseCIDR(strings.TrimSpace(v.String)); err == nil {
		return n.String()
	}
	b, _ := os.ReadFile(confPath())
	if _, n := serverNet(string(b)); n != nil {
		return n.String()
	}
	return ""
}

// PrivateKey returns the peer's key from the DB, or from its client file if the DB has none.
func PrivateKey(p Peer) (string, error) {
	if priv := decryptKey(p); priv != "" {
		return priv, nil
	}
	if content, err := os.ReadFile(clientPath(p.Name)); err == nil {
		// A file with another peer's key must never be handed out.
		if priv := value(string(content), "PrivateKey"); pubOf(priv) == p.PublicKey {
			return priv, nil
		}
	}
	return "", &Error{409, "The private key of '" + p.Name + "' is not stored on this server, so its config cannot be created. Use the config file on the device, or delete the peer and create it again."}
}

func decryptKey(p Peer) string {
	if p.EncKey == "" || p.EncKey == "CLI_MANAGED" {
		return ""
	}
	priv, err := auth.Decrypt(p.EncKey)
	if err != nil {
		priv = p.EncKey // old versions stored it in plain text
	}
	if pubOf(priv) != p.PublicKey {
		return ""
	}
	return priv
}

func pubOf(priv string) string {
	if priv == "" {
		return ""
	}
	pub, err := auth.GetPublicKeyFromPrivate(priv)
	if err != nil {
		return ""
	}
	return pub
}

// SetGlobal saves DNS and MTU and rewrites them in every client file. Empty = keep.
func SetGlobal(db *sql.DB, mtu, dns string) error {
	if mtu != "" {
		if n, err := strconv.Atoi(mtu); err != nil || n < 1280 || n > 1500 {
			return &Error{400, "MTU must be a number from 1280 to 1500."}
		}
	}
	if dns != "" {
		var ips []string
		for _, s := range strings.Split(dns, ",") {
			ip := net.ParseIP(strings.TrimSpace(s))
			if ip == nil {
				return &Error{400, "DNS must be one or more IP addresses, separated by commas."}
			}
			ips = append(ips, ip.String())
		}
		dns = strings.Join(ips, ", ")
	}
	if mtu == "" && dns == "" {
		return &Error{400, "Nothing to change: send mtu and/or dns_server."}
	}
	unlock, err := Lock()
	if err != nil {
		return err
	}
	defer unlock()
	tx, err := db.Begin()
	if err != nil {
		return err
	}
	defer tx.Rollback()
	set := map[string]string{"mtu": mtu, "dns_server": dns}
	for k, v := range set {
		if v != "" {
			if _, err := tx.Exec("INSERT OR REPLACE INTO system_config (key, value) VALUES (?, ?)", k, v); err != nil {
				return err
			}
		}
	}
	if err := tx.Commit(); err != nil {
		return err
	}
	var failed []string
	for _, name := range clientNames() {
		b, err := os.ReadFile(clientPath(name))
		content := string(b)
		if err == nil {
			if dns != "" {
				content = setLine(content, "DNS", dns)
			}
			if mtu != "" {
				content = setLine(content, "MTU", mtu)
			}
			if content != string(b) {
				err = writeAtomic(clientPath(name), content)
			}
		}
		if err != nil {
			slog.Error("Updating client file failed", "peer", name, "error", err)
			failed = append(failed, name)
		}
	}
	if len(failed) > 0 {
		return &Error{500, "Settings were saved, but these client files could not be updated: " + strings.Join(failed, ", ")}
	}
	return nil
}

// clientNames lists the peer names that have a config file.
func clientNames() []string {
	entries, err := os.ReadDir(config.Get().ClientsDir)
	if err != nil {
		return nil
	}
	var names []string
	for _, e := range entries {
		if n, ok := strings.CutSuffix(e.Name(), ".conf"); ok && !e.IsDir() && !strings.HasPrefix(n, ".") {
			names = append(names, n)
		}
	}
	return names
}
