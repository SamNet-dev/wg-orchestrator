package handler

import (
	"archive/zip"
	"bytes"
	"database/sql"
	"encoding/json"
	"errors"
	"fmt"
	"log/slog"
	"net/http"
	"strconv"
	"strings"
	"time"

	"github.com/SamNet-dev/wg-orchestrator/services/api/internal/middleware"
	"github.com/SamNet-dev/wg-orchestrator/services/api/internal/wgconf"
)

// reply sends v as JSON.
func reply(w http.ResponseWriter, status int, v any) {
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(status)
	json.NewEncoder(w).Encode(v)
}

// fail sends {"error": ...}. Problems the user cannot act on are logged, not shown.
func fail(w http.ResponseWriter, err error) {
	var known *wgconf.Error
	if errors.As(err, &known) {
		reply(w, known.Status, map[string]string{"error": known.Msg})
		return
	}
	apiErrors.Add(1)
	slog.Error("Request failed", "error", err)
	reply(w, http.StatusInternalServerError, map[string]string{"error": "The change could not be saved or read. See the API log for details."})
}

func badRequest(w http.ResponseWriter, msg string) {
	fail(w, &wgconf.Error{Status: http.StatusBadRequest, Msg: msg})
}

// readBody decodes a small JSON body. A field we do not know is an error, so that a
// setting is never silently ignored.
func readBody(w http.ResponseWriter, r *http.Request, v any) bool {
	dec := json.NewDecoder(http.MaxBytesReader(w, r.Body, 64<<10))
	dec.DisallowUnknownFields()
	if err := dec.Decode(v); err != nil {
		badRequest(w, "Invalid request: "+strings.TrimPrefix(err.Error(), "json: "))
		return false
	}
	return true
}

func logAction(db *sql.DB, r *http.Request, action, target, details string) {
	_, err := db.Exec("INSERT INTO audit_logs (user_id, action, target, details, ip_address, request_id) VALUES (?, ?, ?, ?, ?, ?)",
		middleware.GetUserID(r), action, target, details, middleware.GetClientIP(r), middleware.GetRequestID(r))
	if err != nil {
		slog.Error("Audit log write failed", "action", action, "target", target, "error", err)
	}
}

// peerID reads the id from the path or the query. It answers the request itself on error.
func peerID(w http.ResponseWriter, s string) (int64, bool) {
	id, err := strconv.ParseInt(s, 10, 64)
	if err != nil || id <= 0 {
		badRequest(w, "Missing or invalid peer id.")
		return 0, false
	}
	return id, true
}

// Peer is one entry of the peer list.
type Peer struct {
	ID             int64  `json:"id"`
	Name           string `json:"name"`
	PublicKey      string `json:"public_key"`
	AllowedIPs     string `json:"allowed_ips"`
	Disabled       bool   `json:"disabled"`
	DisabledReason string `json:"disabled_reason,omitempty"` // manual or limit
	ExpiresAt      *int64 `json:"expires_at,omitempty"`      // Unix timestamp, nil = permanent
	Rx             string `json:"rx"`                        // received by the server, formatted
	Tx             string `json:"tx"`                        // sent by the server, formatted
	RxBytes        int64  `json:"rx_bytes"`
	TxBytes        int64  `json:"tx_bytes"`
	DataLimitGB    int64  `json:"data_limit_gb"`
	LimitPeriod    string `json:"limit_period"`  // total or monthly
	ClientRoutes   string `json:"client_routes"` // "" = all traffic, else networks and/or "vpn"
	LastHandshake  string `json:"last_handshake,omitempty"`
}

type PeerListResponse struct {
	Peers      []Peer `json:"peers"`
	Total      int    `json:"total"`
	Page       int    `json:"page"`
	PageSize   int    `json:"page_size"`
	TotalPages int    `json:"total_pages"`
}

// WireGuardStats holds the live counters of one peer
type WireGuardStats struct {
	RxBytes       int64
	TxBytes       int64
	LastHandshake string // "" = never
}

// GetWireGuardStats reads the live interface; empty when wg0 is down
func GetWireGuardStats() map[string]WireGuardStats {
	stats := make(map[string]WireGuardStats)
	live, err := wgconf.Live()
	if err != nil {
		return stats
	}
	for pub, p := range live {
		stats[pub] = WireGuardStats{RxBytes: p.Rx, TxBytes: p.Tx, LastHandshake: ago(p.Handshake)}
	}
	return stats
}

func ago(ts int64) string {
	if ts == 0 {
		return ""
	}
	s := max(0, time.Now().Unix()-ts)
	switch {
	case s >= 86400:
		return fmt.Sprintf("%dd ago", s/86400)
	case s >= 3600:
		return fmt.Sprintf("%dh ago", s/3600)
	case s >= 60:
		return fmt.Sprintf("%dm ago", s/60)
	}
	return fmt.Sprintf("%ds ago", s)
}

// formatBytes converts bytes to human-readable format
func formatBytes(b int64) string {
	const unit = 1024
	if b < unit {
		return fmt.Sprintf("%d B", b)
	}
	div, exp := int64(unit), 0
	for n := b / unit; n >= unit; n /= unit {
		div *= unit
		exp++
	}
	return fmt.Sprintf("%.1f %cB", float64(b)/float64(div), "KMGTPE"[exp])
}

// sinceLast is the traffic the background worker has not added to the totals yet
func sinceLast(live, last int64) int64 {
	if live >= last {
		return live - last
	}
	return live // interface was restarted
}

// ListPeers returns all peers, or one page when page or page_size is given
func ListPeers(db *sql.DB) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		rows, err := wgconf.ListPeers(db)
		if err != nil {
			fail(w, err)
			return
		}
		total := len(rows)
		q := r.URL.Query()
		page, size := 1, max(total, 1)
		if q.Has("page") || q.Has("page_size") {
			size = 100
			if v, err := strconv.Atoi(q.Get("page_size")); err == nil && v > 0 {
				size = min(v, 500)
			}
			if v, err := strconv.Atoi(q.Get("page")); err == nil && v > 0 {
				page = min(v, total+1)
			}
		}
		start := min((page-1)*size, total)
		stats := GetWireGuardStats()
		peers := make([]Peer, 0, size)
		for _, p := range rows[start:min(start+size, total)] {
			item := Peer{ID: p.ID, Name: p.Name, PublicKey: p.PublicKey, AllowedIPs: p.IP + "/32", Disabled: p.Disabled,
				DisabledReason: p.Reason, DataLimitGB: p.LimitGB, RxBytes: p.TotalRx, TxBytes: p.TotalTx,
				LimitPeriod: "total", ClientRoutes: p.Routes}
			if p.Monthly {
				item.LimitPeriod = "monthly"
			}
			if p.ExpiresAt > 0 {
				item.ExpiresAt = &p.ExpiresAt
			}
			if live, ok := stats[p.PublicKey]; ok {
				item.RxBytes += sinceLast(live.RxBytes, p.Rx)
				item.TxBytes += sinceLast(live.TxBytes, p.Tx)
				item.LastHandshake = live.LastHandshake
			}
			item.Rx, item.Tx = formatBytes(item.RxBytes), formatBytes(item.TxBytes)
			peers = append(peers, item)
		}
		reply(w, http.StatusOK, PeerListResponse{Peers: peers, Total: total, Page: page, PageSize: size, TotalPages: (total + size - 1) / size})
	}
}

func CreatePeer(db *sql.DB) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		var req struct {
			Name         string `json:"name"`
			IP           string `json:"ip"`
			ExpiresIn    int    `json:"expires_in"` // days, 0 = permanent
			DataLimitGB  int64  `json:"data_limit_gb"`
			LimitPeriod  string `json:"limit_period"`
			ClientRoutes string `json:"client_routes"`
		}
		if !readBody(w, r, &req) {
			return
		}
		monthly, ok := isMonthly(w, req.LimitPeriod)
		if !ok {
			return
		}
		p, err := wgconf.CreatePeer(db, wgconf.NewPeer{Name: req.Name, IP: req.IP, ExpiresInDays: req.ExpiresIn,
			LimitGB: req.DataLimitGB, Monthly: monthly, Routes: req.ClientRoutes})
		if err != nil {
			fail(w, err)
			return
		}
		logAction(db, r, "CREATE_PEER", p.Name, "Address "+p.IP)
		reply(w, http.StatusCreated, map[string]any{"status": "created", "id": p.ID, "name": p.Name, "allowed_ips": p.IP + "/32"})
	}
}

// isMonthly answers the request itself on error.
func isMonthly(w http.ResponseWriter, period string) (monthly, ok bool) {
	if period != "" && period != "total" && period != "monthly" {
		badRequest(w, "limit_period must be total or monthly.")
		return false, false
	}
	return period == "monthly", true
}

func DeletePeer(db *sql.DB) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		id, ok := peerID(w, r.PathValue("id"))
		if !ok {
			return
		}
		p, err := wgconf.DeletePeer(db, id)
		var known *wgconf.Error
		if errors.As(err, &known) && known.Status == http.StatusNotFound {
			reply(w, http.StatusOK, map[string]any{"status": "deleted", "already_deleted": true})
			return
		}
		if err != nil {
			fail(w, err)
			return
		}
		logAction(db, r, "DELETE_PEER", p.Name, "")
		reply(w, http.StatusOK, map[string]string{"status": "deleted"})
	}
}

// UpdatePeer changes only the fields that are sent
func UpdatePeer(db *sql.DB) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		id, ok := peerID(w, r.PathValue("id"))
		if !ok {
			return
		}
		var req struct {
			Name         *string `json:"name"`
			Disabled     *bool   `json:"disabled"`
			DataLimitGB  *int64  `json:"data_limit_gb"` // 0 = no limit
			LimitPeriod  *string `json:"limit_period"`  // total or monthly
			ExpiresAt    *int64  `json:"expires_at"`    // Unix timestamp, 0 = never
			ClientRoutes *string `json:"client_routes"` // "" = all traffic
		}
		if !readBody(w, r, &req) {
			return
		}
		if req.Name == nil && req.Disabled == nil && req.DataLimitGB == nil && req.LimitPeriod == nil && req.ExpiresAt == nil && req.ClientRoutes == nil {
			badRequest(w, "Nothing to change.")
			return
		}
		monthly := false
		if req.LimitPeriod != nil {
			if monthly, ok = isMonthly(w, *req.LimitPeriod); !ok {
				return
			}
		}
		p, err := wgconf.GetPeer(db, id)
		if err != nil {
			fail(w, err)
			return
		}
		if req.Name != nil && *req.Name != p.Name {
			if err := wgconf.RenamePeer(db, id, *req.Name); err != nil {
				fail(w, err)
				return
			}
			logAction(db, r, "RENAME_PEER", *req.Name, "Was "+p.Name)
			p.Name = *req.Name
		}
		if req.DataLimitGB != nil {
			if err := wgconf.SetLimit(db, id, *req.DataLimitGB); err != nil {
				fail(w, err)
				return
			}
			logAction(db, r, "SET_LIMIT", p.Name, fmt.Sprintf("%d GB", *req.DataLimitGB))
		}
		if req.LimitPeriod != nil && monthly != p.Monthly {
			if err := wgconf.SetPeriod(db, id, monthly); err != nil {
				fail(w, err)
				return
			}
			logAction(db, r, "SET_LIMIT_PERIOD", p.Name, *req.LimitPeriod)
		}
		if req.ExpiresAt != nil && *req.ExpiresAt != p.ExpiresAt {
			if err := wgconf.SetExpiry(db, id, *req.ExpiresAt); err != nil {
				fail(w, err)
				return
			}
			until := "never"
			if *req.ExpiresAt > 0 {
				until = time.Unix(*req.ExpiresAt, 0).UTC().Format("2006-01-02 15:04 UTC")
			}
			logAction(db, r, "SET_EXPIRY", p.Name, until)
		}
		if req.ClientRoutes != nil && *req.ClientRoutes != p.Routes {
			if err := wgconf.SetRoutes(db, id, *req.ClientRoutes); err != nil {
				fail(w, err)
				return
			}
			logAction(db, r, "SET_ROUTES", p.Name, *req.ClientRoutes)
		}
		if req.Disabled != nil {
			if err := wgconf.SetDisabled(db, id, *req.Disabled); err != nil {
				fail(w, err)
				return
			}
			action := "ENABLE_PEER"
			if *req.Disabled {
				action = "DISABLE_PEER"
			}
			logAction(db, r, action, p.Name, "")
		}
		reply(w, http.StatusOK, map[string]string{"status": "updated"})
	}
}

// ResetPeerUsage starts the traffic count of a peer from zero
func ResetPeerUsage(db *sql.DB) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		id, ok := peerID(w, r.PathValue("id"))
		if !ok {
			return
		}
		p, err := wgconf.GetPeer(db, id)
		if err == nil {
			err = wgconf.ResetUsage(db, id)
		}
		if err != nil {
			fail(w, err)
			return
		}
		logAction(db, r, "RESET_USAGE", p.Name, "")
		reply(w, http.StatusOK, map[string]string{"status": "reset"})
	}
}

// peerConfig returns the client config of one peer
func peerConfig(db *sql.DB, id int64) (name, config string, err error) {
	p, err := wgconf.GetPeer(db, id)
	if err != nil {
		return "", "", err
	}
	priv, err := wgconf.PrivateKey(p)
	if err != nil {
		return "", "", err
	}
	settings, err := wgconf.LoadClientSettings(db)
	if err != nil {
		return "", "", err
	}
	return p.Name, wgconf.BuildClient(priv, p, settings), nil
}

func DownloadPeerConfig(db *sql.DB) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		id, ok := peerID(w, r.URL.Query().Get("id"))
		if !ok {
			return
		}
		name, config, err := peerConfig(db, id)
		if err != nil {
			fail(w, err)
			return
		}
		w.Header().Set("Content-Type", "text/plain; charset=utf-8")
		w.Header().Set("Cache-Control", "no-store")
		w.Header().Set("Content-Disposition", fmt.Sprintf("attachment; filename=%q", name+".conf"))
		w.Write([]byte(config))
	}
}

// ExportAllPeers sends a zip with every client config
func ExportAllPeers(db *sql.DB) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		peers, err := wgconf.ListPeers(db)
		if err != nil {
			fail(w, err)
			return
		}
		settings, err := wgconf.LoadClientSettings(db)
		if err != nil {
			fail(w, err)
			return
		}
		var buf bytes.Buffer // complete before the first byte is sent, so an error is still an error
		zw := zip.NewWriter(&buf)
		add := func(name, content string) error {
			f, err := zw.CreateHeader(&zip.FileHeader{Name: name, Method: zip.Deflate, Modified: time.Now()})
			if err == nil {
				_, err = f.Write([]byte(content))
			}
			return err
		}
		var skipped []string
		for _, p := range peers {
			priv, kerr := wgconf.PrivateKey(p)
			if kerr != nil {
				skipped = append(skipped, p.Name)
			} else if err == nil {
				err = add(p.Name+".conf", wgconf.BuildClient(priv, p, settings))
			}
		}
		if len(skipped) > 0 && err == nil {
			err = add("NOT_INCLUDED.txt", "The private keys of these peers are not stored on the server:\n"+strings.Join(skipped, "\n")+"\n")
		}
		if cerr := zw.Close(); err == nil {
			err = cerr
		}
		if err != nil {
			fail(w, err)
			return
		}
		w.Header().Set("Content-Type", "application/zip")
		w.Header().Set("Cache-Control", "no-store")
		w.Header().Set("Content-Disposition", `attachment; filename="samnet-configs.zip"`)
		w.Write(buf.Bytes())
	}
}
