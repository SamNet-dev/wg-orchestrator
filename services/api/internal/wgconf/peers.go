package wgconf

import (
	"database/sql"
	"errors"
	"fmt"
	"log/slog"
	"os"
	"regexp"
	"strings"
	"time"

	"github.com/SamNet-dev/wg-orchestrator/services/api/internal/auth"
	"github.com/SamNet-dev/wg-orchestrator/services/api/internal/config"
)

const (
	ReasonManual = "manual"
	ReasonLimit  = "limit"

	MaxLimitGB    = 1 << 20 // 1 PB, far below int64 overflow in bytes
	MaxExpiryDays = 365

	MaxExpiryYears = 10
)

var nameRe = regexp.MustCompile(`^[A-Za-z0-9][A-Za-z0-9_-]{0,31}$`)

// Peer is a row of the peers table.
type Peer struct {
	ID               int64
	Name, PublicKey  string
	EncKey           string
	IP               string // without mask
	Disabled         bool
	Reason           string // why it is disabled
	LimitGB          int64
	TotalRx, TotalTx int64  // everything ever counted, current session included
	Rx, Tx           int64  // last raw counters seen on the interface
	ExpiresAt        int64  // unix seconds, 0 = never
	Monthly          bool   // the data limit starts again every month
	Routes           string // networks the client sends through the tunnel, "" = everything
}

// Used is the traffic a data limit counts, in bytes.
func (p Peer) Used() int64 { return p.TotalRx + p.TotalTx }

func (p Peer) overLimit() bool { return p.LimitGB > 0 && p.Used() >= p.LimitGB<<30 }

const peerCols = `SELECT id, name, public_key, encrypted_private_key, allowed_ips,
	COALESCE(disabled,0)+0, COALESCE(disabled_reason,''), COALESCE(data_limit_gb,0)+0,
	COALESCE(total_rx_bytes,0)+0, COALESCE(total_tx_bytes,0)+0, COALESCE(rx_bytes,0)+0, COALESCE(tx_bytes,0)+0,
	CASE typeof(expires_at) WHEN 'integer' THEN expires_at ELSE 0 END,
	COALESCE(limit_period,'') = 'monthly', COALESCE(client_routes,'') FROM peers `

func queryPeers(db *sql.DB, where string, args ...any) ([]Peer, error) {
	rows, err := db.Query(peerCols+where, args...)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	peers := []Peer{}
	for rows.Next() {
		var p Peer
		var disabled int
		var allowed string
		if err := rows.Scan(&p.ID, &p.Name, &p.PublicKey, &p.EncKey, &allowed, &disabled, &p.Reason, &p.LimitGB,
			&p.TotalRx, &p.TotalTx, &p.Rx, &p.Tx, &p.ExpiresAt, &p.Monthly, &p.Routes); err != nil {
			return nil, err
		}
		p.IP, _, _ = strings.Cut(allowed, "/")
		if p.Disabled = disabled != 0; p.Disabled && p.Reason == "" {
			p.Reason = ReasonManual
		} else if !p.Disabled {
			p.Reason = ""
		}
		peers = append(peers, p)
	}
	return peers, rows.Err()
}

func ListPeers(db *sql.DB) ([]Peer, error) { return queryPeers(db, "ORDER BY id") }

func GetPeer(db *sql.DB, id int64) (Peer, error) {
	peers, err := queryPeers(db, "WHERE id = ?", id)
	if err != nil {
		return Peer{}, err
	}
	if len(peers) == 0 {
		return Peer{}, &Error{404, "Peer not found."}
	}
	return peers[0], nil
}

// update saves a DB change and the matching wg0.conf change together: if either fails,
// neither is kept.
func update(db *sql.DB, dbFn func(*sql.Tx) error, edit func(string) string) error {
	tx, err := db.Begin()
	if err != nil {
		return err
	}
	defer tx.Rollback()
	if err := dbFn(tx); err != nil {
		return err
	}
	b, err := os.ReadFile(confPath())
	if err != nil {
		return err
	}
	old := string(b)
	changed := edit(old)
	if changed != old {
		if err := writeAtomic(confPath(), changed); err != nil {
			return err
		}
	}
	if err := tx.Commit(); err != nil {
		if changed != old {
			if werr := writeAtomic(confPath(), old); werr != nil {
				slog.Error("Could not put wg0.conf back after a failed save", "error", werr)
			}
		}
		return err
	}
	return nil
}

func stmt(query string, args ...any) func(*sql.Tx) error {
	return func(tx *sql.Tx) error {
		_, err := tx.Exec(query, args...)
		return err
	}
}

// NewPeer is what CreatePeer needs from the user.
type NewPeer struct {
	Name          string
	IP            string // optional address or last number
	ExpiresInDays int    // 0 = never
	LimitGB       int64  // 0 = none
	Monthly       bool   // the limit starts again every month
	Routes        string // see NormalizeRoutes
}

func checkNewName(name string) error {
	if !nameRe.MatchString(name) {
		return &Error{400, "Name must be 1 to 32 characters: letters, numbers, - and _, starting with a letter or number."}
	}
	return nil
}

func nameInUse(db *sql.DB, name string, exceptID int64) error {
	var n int
	if err := db.QueryRow("SELECT COUNT(*) FROM peers WHERE name = ? AND id != ?", name, exceptID).Scan(&n); err != nil {
		return err
	}
	if _, err := os.Lstat(clientPath(name)); n > 0 || err == nil {
		return &Error{409, "The name '" + name + "' is already in use."}
	}
	return nil
}

// CreatePeer makes keys, picks an address and saves the peer everywhere.
func CreatePeer(db *sql.DB, req NewPeer) (Peer, error) {
	if err := checkNewName(req.Name); err != nil {
		return Peer{}, err
	}
	if req.ExpiresInDays < 0 || req.ExpiresInDays > MaxExpiryDays {
		return Peer{}, &Error{400, fmt.Sprintf("Expiry must be 0 (never) to %d days.", MaxExpiryDays)}
	}
	if err := checkLimit(req.LimitGB); err != nil {
		return Peer{}, err
	}
	routes, err := NormalizeRoutes(req.Routes)
	if err != nil {
		return Peer{}, err
	}
	settings, err := LoadClientSettings(db)
	if err != nil {
		return Peer{}, err
	}
	priv, pub, err := auth.GenerateWireGuardKeys()
	if err != nil {
		return Peer{}, err
	}
	enc, err := auth.Encrypt(priv)
	if err != nil {
		return Peer{}, err
	}
	p := Peer{Name: req.Name, PublicKey: pub, EncKey: enc, LimitGB: req.LimitGB, Monthly: req.Monthly, Routes: routes}
	var expires any
	if req.ExpiresInDays > 0 {
		p.ExpiresAt = time.Now().AddDate(0, 0, req.ExpiresInDays).Unix()
		expires = p.ExpiresAt
	}

	unlock, err := Lock()
	if err != nil {
		return Peer{}, err
	}
	defer unlock()
	if err := nameInUse(db, p.Name, 0); err != nil {
		return Peer{}, err
	}
	if p.IP, err = allocateIP(db, req.IP); err != nil {
		return Peer{}, err
	}
	if err := os.MkdirAll(config.Get().ClientsDir, 0700); err != nil {
		return Peer{}, err
	}
	block := StandardBlock(p.Name, pub, p.IP)
	err = update(db, func(tx *sql.Tx) error {
		res, err := tx.Exec(`INSERT INTO peers (name, public_key, encrypted_private_key, allowed_ips, expires_at,
				data_limit_gb, limit_period, period_start, client_routes) VALUES (?, ?, ?, ?, ?, ?, ?, ?, NULLIF(?, ''))`,
			p.Name, pub, enc, p.IP+"/32", expires, p.LimitGB, period(p.Monthly), time.Now().Unix(), p.Routes)
		if err != nil {
			return err
		}
		p.ID, _ = res.LastInsertId()
		return writeAtomic(clientPath(p.Name), BuildClient(priv, p, settings))
	}, func(c string) string { return AddBlock(c, block) })
	if err != nil {
		os.Remove(clientPath(p.Name))
		return Peer{}, err
	}
	addLive(block)
	return p, nil
}

// sidecars are the files that belong to one peer.
var sidecars = []string{"", ".disabled", ".expiry", ".limit"}

func renameFiles(from, to string) error {
	for i, s := range sidecars {
		err := os.Rename(clientPath(from)+s, clientPath(to)+s)
		if err != nil && !errors.Is(err, os.ErrNotExist) {
			for _, u := range sidecars[:i] {
				os.Rename(clientPath(to)+u, clientPath(from)+u)
			}
			return err
		}
	}
	return nil
}

func RenamePeer(db *sql.DB, id int64, name string) error {
	if err := checkNewName(name); err != nil {
		return err
	}
	unlock, err := Lock()
	if err != nil {
		return err
	}
	defer unlock()
	p, err := GetPeer(db, id)
	if err != nil || p.Name == name {
		return err
	}
	if err := nameInUse(db, name, id); err != nil {
		return err
	}
	renamed := false
	err = update(db, func(tx *sql.Tx) error {
		if _, err := tx.Exec("UPDATE peers SET name = ? WHERE id = ?", name, id); err != nil {
			return err
		}
		if err := renameFiles(p.Name, name); err != nil {
			return err
		}
		renamed = true
		return nil
	}, func(c string) string { return RenameBlock(c, p.PublicKey, name) })
	if err != nil && renamed {
		if uerr := renameFiles(name, p.Name); uerr != nil {
			slog.Error("Could not undo a rename", "peer", p.Name, "error", uerr)
		}
	}
	return err
}

// DeletePeer removes a peer everywhere and keeps its usage in historical_usage.
func DeletePeer(db *sql.DB, id int64) (Peer, error) {
	unlock, err := Lock()
	if err != nil {
		return Peer{}, err
	}
	defer unlock()
	if err := collectUsage(db); err != nil {
		return Peer{}, err
	}
	p, err := GetPeer(db, id)
	if err != nil {
		return Peer{}, err
	}
	return p, deletePeer(db, p)
}

func deletePeer(db *sql.DB, p Peer) error {
	err := update(db, func(tx *sql.Tx) error {
		if _, err := tx.Exec("INSERT INTO historical_usage (peer_name, public_key, rx_bytes, tx_bytes) VALUES (?, ?, ?, ?)",
			p.Name, p.PublicKey, p.TotalRx, p.TotalTx); err != nil {
			return err
		}
		_, err := tx.Exec("DELETE FROM peers WHERE id = ?", p.ID)
		return err
	}, func(c string) string { return RemoveBlock(c, p.PublicKey) })
	if err != nil {
		return err
	}
	removeLive(p.PublicKey)
	for _, s := range sidecars {
		if err := os.Remove(clientPath(p.Name) + s); err != nil && !errors.Is(err, os.ErrNotExist) {
			slog.Error("Could not delete a client file", "peer", p.Name, "error", err)
		}
	}
	return nil
}

// DeleteExpired removes peers whose time is up, also disabled ones.
func DeleteExpired(db *sql.DB) ([]string, error) {
	const due = "WHERE typeof(expires_at) = 'integer' AND expires_at <= ?"
	now := time.Now().Unix()
	if peers, err := queryPeers(db, due, now); err != nil || len(peers) == 0 {
		return nil, err
	}
	unlock, err := Lock()
	if err != nil {
		return nil, err
	}
	defer unlock()
	if err := collectUsage(db); err != nil {
		return nil, err
	}
	peers, err := queryPeers(db, due, now)
	if err != nil {
		return nil, err
	}
	var gone []string
	for _, p := range peers {
		if err := deletePeer(db, p); err != nil {
			return gone, fmt.Errorf("delete expired peer %s: %w", p.Name, err)
		}
		gone = append(gone, p.Name)
	}
	return gone, nil
}

// SetDisabled switches a peer off or on by hand.
func SetDisabled(db *sql.DB, id int64, disabled bool) error {
	unlock, err := Lock()
	if err != nil {
		return err
	}
	defer unlock()
	if err := collectUsage(db); err != nil {
		return err
	}
	p, err := GetPeer(db, id)
	if err != nil {
		return err
	}
	if disabled {
		if p.Disabled && p.Reason == ReasonManual {
			return nil
		}
		return disablePeer(db, p, ReasonManual)
	}
	if !p.Disabled {
		return nil
	}
	if p.overLimit() {
		return &Error{409, fmt.Sprintf("'%s' has used its data limit of %d GB. Raise the limit or reset its usage first.", p.Name, p.LimitGB)}
	}
	return enablePeer(db, p)
}

func marker(p Peer) string { return clientPath(p.Name) + ".disabled" }

func disablePeer(db *sql.DB, p Peer, reason string) error {
	var block string
	err := update(db, stmt("UPDATE peers SET disabled = 1, disabled_reason = ?, rx_bytes = 0, tx_bytes = 0 WHERE id = ?", reason, p.ID),
		func(c string) string {
			block = Block(c, p.PublicKey)
			return RemoveBlock(c, p.PublicKey)
		})
	if err != nil {
		return err
	}
	removeLive(p.PublicKey)
	saveMarker(p, block)
	return nil
}

// saveMarker writes the .disabled file. Hand-made settings (PresharedKey, extra
// AllowedIPs) are kept in it, so that enabling brings them back.
func saveMarker(p Peer, block string) {
	if block == "" {
		if _, err := os.Stat(marker(p)); err == nil {
			return // keep what an earlier disable saved
		}
	}
	if err := writeAtomic(marker(p), block); err != nil {
		slog.Error("Could not write the disabled marker", "peer", p.Name, "error", err)
	}
}

func enablePeer(db *sql.DB, p Peer) error {
	peers, err := ListPeers(db)
	if err != nil {
		return err
	}
	for _, o := range peers {
		if o.ID != p.ID && !o.Disabled && o.IP == p.IP {
			return &Error{409, fmt.Sprintf("'%s' uses the same address %s as '%s'.", o.Name, p.IP, p.Name)}
		}
	}
	block := StandardBlock(p.Name, p.PublicKey, p.IP)
	if b, err := os.ReadFile(marker(p)); err == nil {
		if saved := Block(string(b), p.PublicKey); saved != "" {
			block = RenameBlock(saved, p.PublicKey, p.Name)
		}
	}
	err = update(db, stmt("UPDATE peers SET disabled = 0, disabled_reason = NULL, rx_bytes = 0, tx_bytes = 0 WHERE id = ?", p.ID),
		func(c string) string { return AddBlock(RemoveBlock(c, p.PublicKey), block) })
	if err != nil {
		return err
	}
	if live, err := Live(); err == nil {
		if _, ok := live[p.PublicKey]; ok {
			removeLive(p.PublicKey) // its counters must start at 0, like ours
		}
	}
	addLive(block)
	if err := os.Remove(marker(p)); err != nil && !errors.Is(err, os.ErrNotExist) {
		slog.Error("Could not remove the disabled marker", "peer", p.Name, "error", err)
	}
	return nil
}

// SetLimit changes the data limit (0 = none). A peer that was cut off by its limit comes
// back when the new limit allows it.
func SetLimit(db *sql.DB, id, gb int64) error {
	if err := checkLimit(gb); err != nil {
		return err
	}
	return changeUsageRule(db, id, "UPDATE peers SET data_limit_gb = ? WHERE id = ?", gb, id)
}

func checkLimit(gb int64) error {
	if gb < 0 || gb > MaxLimitGB {
		return &Error{400, fmt.Sprintf("Data limit must be a whole number of GB from 0 (none) to %d.", MaxLimitGB)}
	}
	return nil
}

func period(monthly bool) string {
	if monthly {
		return "monthly"
	}
	return "total"
}

// SetPeriod says if the data limit starts again every month. What was used so far stays.
func SetPeriod(db *sql.DB, id int64, monthly bool) error {
	return changeUsageRule(db, id, `UPDATE peers SET limit_period = ?2,
		period_start = CASE WHEN COALESCE(limit_period,'') = ?2 THEN period_start ELSE ?1 END WHERE id = ?3`, time.Now().Unix(), period(monthly), id)
}

// startMonths resets monthly peers on the 1st (UTC, so that samnet.sh agrees about the
// day). The finished month is kept in historical_usage. Needs the lock and fresh counters.
func startMonths(db *sql.DB) error {
	const due = " FROM peers WHERE limit_period = 'monthly' AND COALESCE(period_start,0) < CAST(strftime('%s','now','start of month') AS INTEGER)"
	var n int
	if err := db.QueryRow("SELECT COUNT(*)" + due).Scan(&n); err != nil || n == 0 {
		return err
	}
	tx, err := db.Begin()
	if err != nil {
		return err
	}
	defer tx.Rollback()
	if _, err := tx.Exec(`INSERT INTO historical_usage (peer_name, public_key, rx_bytes, tx_bytes)
		SELECT name, public_key, COALESCE(total_rx_bytes,0), COALESCE(total_tx_bytes,0)` + due +
		" AND COALESCE(total_rx_bytes,0) + COALESCE(total_tx_bytes,0) > 0"); err != nil {
		return err
	}
	if _, err := tx.Exec(`UPDATE peers SET total_rx_bytes = 0, total_tx_bytes = 0,
		period_start = CAST(strftime('%s','now') AS INTEGER) WHERE id IN (SELECT id` + due + ")"); err != nil {
		return err
	}
	return tx.Commit()
}

// SetExpiry sets the time a peer is deleted, 0 = never.
func SetExpiry(db *sql.DB, id, at int64) error {
	now := time.Now()
	if at != 0 && (at <= now.Unix() || at > now.AddDate(MaxExpiryYears, 0, 0).Unix()) {
		return &Error{400, fmt.Sprintf("Expiry must be 0 (never) or a time in the next %d years.", MaxExpiryYears)}
	}
	unlock, err := Lock()
	if err != nil {
		return err
	}
	defer unlock()
	p, err := GetPeer(db, id)
	if err != nil {
		return err
	}
	if _, err := db.Exec("UPDATE peers SET expires_at = NULLIF(?, 0) WHERE id = ?", at, id); err != nil {
		return err
	}
	// Left by old versions, which would read a date back from it.
	if err := os.Remove(clientPath(p.Name) + ".expiry"); err != nil && !errors.Is(err, os.ErrNotExist) {
		slog.Error("Could not remove an old expiry file", "peer", p.Name, "error", err)
	}
	return nil
}

// SetRoutes changes what the client sends through the tunnel and rewrites its file. The
// device keeps its old behaviour until it gets the new config.
func SetRoutes(db *sql.DB, id int64, routes string) error {
	routes, err := NormalizeRoutes(routes)
	if err != nil {
		return err
	}
	unlock, err := Lock()
	if err != nil {
		return err
	}
	defer unlock()
	p, err := GetPeer(db, id)
	if err != nil {
		return err
	}
	tx, err := db.Begin()
	if err != nil {
		return err
	}
	defer tx.Rollback()
	if _, err := tx.Exec("UPDATE peers SET client_routes = NULLIF(?, '') WHERE id = ?", routes, id); err != nil {
		return err
	}
	b, err := os.ReadFile(clientPath(p.Name))
	if err == nil {
		err = writeAtomic(clientPath(p.Name), setSectionLine(string(b), "[Peer]", "AllowedIPs", clientRoutes(routes, vpnSubnet(tx))))
	}
	if err != nil && !errors.Is(err, os.ErrNotExist) {
		return err
	}
	return tx.Commit()
}

// ResetUsage starts counting from zero.
func ResetUsage(db *sql.DB, id int64) error {
	return changeUsageRule(db, id, "UPDATE peers SET total_rx_bytes = 0, total_tx_bytes = 0 WHERE id = ?", id)
}

func changeUsageRule(db *sql.DB, id int64, query string, args ...any) error {
	unlock, err := Lock()
	if err != nil {
		return err
	}
	defer unlock()
	if err := collectUsage(db); err != nil {
		return err
	}
	if _, err := GetPeer(db, id); err != nil {
		return err
	}
	if _, err := db.Exec(query, args...); err != nil {
		return err
	}
	p, err := GetPeer(db, id)
	if err != nil {
		return err
	}
	switch {
	case p.Disabled && p.Reason == ReasonLimit && !p.overLimit():
		return enablePeer(db, p)
	case !p.Disabled && p.overLimit():
		return disablePeer(db, p, ReasonLimit)
	}
	return nil
}

// CollectUsage adds the traffic since the last call to the totals.
func CollectUsage(db *sql.DB) error {
	unlock, err := Lock()
	if err != nil {
		return err
	}
	defer unlock()
	return collectUsage(db)
}

func collectUsage(db *sql.DB) error {
	live, err := Live()
	if err != nil {
		return nil // interface is down: nothing new to count
	}
	tx, err := db.Begin()
	if err != nil {
		return err
	}
	defer tx.Rollback()
	// A live counter below the last one means the interface was restarted from 0.
	const q = `UPDATE peers SET
		total_rx_bytes = COALESCE(total_rx_bytes,0) + ?1 - CASE WHEN ?1 >= COALESCE(rx_bytes,0) THEN COALESCE(rx_bytes,0) ELSE 0 END,
		total_tx_bytes = COALESCE(total_tx_bytes,0) + ?2 - CASE WHEN ?2 >= COALESCE(tx_bytes,0) THEN COALESCE(tx_bytes,0) ELSE 0 END,
		rx_bytes = ?1, tx_bytes = ?2
		WHERE public_key = ?3 AND (COALESCE(rx_bytes,0) != ?1 OR COALESCE(tx_bytes,0) != ?2)`
	for pub, l := range live {
		if _, err := tx.Exec(q, l.Rx, l.Tx, pub); err != nil {
			return err
		}
		if l.Handshake > 0 {
			seen := time.Unix(l.Handshake, 0).UTC()
			if _, err := tx.Exec("UPDATE peers SET last_handshake = ?1 WHERE public_key = ?2 AND last_handshake IS NOT ?1", seen, pub); err != nil {
				return err
			}
		}
	}
	return tx.Commit()
}

// EnforceLimits counts usage, cuts off peers that used up their data limit, and starts
// new months.
func EnforceLimits(db *sql.DB) ([]string, error) {
	unlock, err := Lock()
	if err != nil {
		return nil, err
	}
	defer unlock()
	if err := collectUsage(db); err != nil {
		return nil, err
	}
	if err := startMonths(db); err != nil {
		return nil, err
	}
	peers, err := queryPeers(db, "WHERE (data_limit_gb > 0 AND COALESCE(disabled,0) = 0) OR (disabled = 1 AND disabled_reason = 'limit')")
	if err != nil {
		return nil, err
	}
	var cut []string
	for _, p := range peers {
		if p.Disabled && !p.overLimit() { // a new month, or a change by hand
			if err := enablePeer(db, p); err != nil {
				slog.Error("Could not enable a peer that is below its limit", "peer", p.Name, "error", err)
			}
		} else if !p.Disabled && p.overLimit() {
			if err := disablePeer(db, p, ReasonLimit); err != nil {
				return cut, err
			}
			cut = append(cut, p.Name)
		}
	}
	return cut, nil
}
