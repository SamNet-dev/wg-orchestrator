package wgconf

import (
	"database/sql"
	"errors"
	"fmt"
	"log/slog"
	"net"
	"os"
	"regexp"
	"strings"

	"github.com/SamNet-dev/wg-orchestrator/services/api/internal/auth"
)

type clientFile struct{ name, priv, pub, ip string }

func readClientFiles() []clientFile {
	var files []clientFile
	for _, name := range clientNames() {
		b, err := os.ReadFile(clientPath(name))
		if err != nil {
			slog.Warn("Client file not readable", "peer", name, "error", err)
			continue
		}
		f := clientFile{name: name, priv: value(string(b), "PrivateKey")}
		f.pub = pubOf(f.priv)
		if ip, _ := serverNet(string(b)); ip != nil {
			f.ip = ip.String()
		} else if ip := net.ParseIP(value(string(b), "Address")).To4(); ip != nil {
			f.ip = ip.String()
		}
		files = append(files, f)
	}
	return files
}

// Sync repairs differences between the DB, wg0.conf, wg0 and the client files, whatever
// left them behind (older versions, hand edits, a crash). The DB decides for peers it has.
func Sync(db *sql.DB) error {
	settings, serr := LoadClientSettings(db) // may use the network: before the lock
	unlock, err := Lock()
	if err != nil {
		return err
	}
	defer unlock()

	// Old CLI versions saved the expiry as text, which never compares as expired.
	if _, err := db.Exec(`UPDATE peers SET expires_at = CAST(strftime('%s', expires_at) AS INTEGER)
		WHERE typeof(expires_at) = 'text' AND strftime('%s', expires_at) IS NOT NULL`); err != nil {
		return err
	}
	if err := collectUsage(db); err != nil {
		return err
	}
	files := readClientFiles()
	if err := importPeers(db, files); err != nil {
		return err
	}
	peers, err := ListPeers(db)
	if err != nil {
		return err
	}
	if err := saveMissingKeys(db, peers, files); err != nil {
		return err
	}
	if err := repairConf(db, peers); err != nil {
		return err
	}
	repairFiles(peers, settings, serr)
	return nil
}

// importPeers adopts peers the DB does not know: from wg0.conf as they are, and client
// files without a wg0.conf entry as disabled, so an old file never gives access again.
func importPeers(db *sql.DB, files []clientFile) error {
	b, err := os.ReadFile(confPath())
	if err != nil {
		return err
	}
	content := string(b)
	_, subnet := serverNet(content)
	peers, err := ListPeers(db)
	if err != nil {
		return err
	}
	known, names, ips := map[string]bool{}, map[string]bool{}, map[string]bool{}
	for _, p := range peers {
		known[p.PublicKey], names[p.Name], ips[p.IP] = true, true, true
	}
	byKey := map[string]clientFile{}
	for _, f := range files {
		byKey[f.pub] = f
	}
	insert := func(name, pub, ip string, disabled int, reason any) error {
		_, err := db.Exec(`INSERT INTO peers (name, public_key, encrypted_private_key, allowed_ips, disabled, disabled_reason)
			VALUES (?, ?, '', ?, ?, ?)`, name, pub, ip+"/32", disabled, reason)
		if err != nil {
			return fmt.Errorf("adopt peer %s: %w", name, err)
		}
		known[pub], names[name], ips[ip] = true, true, true
		slog.Info("Adopted a peer that was not in the database", "peer", name, "disabled", disabled == 1)
		return nil
	}
	for _, c := range confPeers(content) {
		if known[c.pub] {
			continue
		}
		ip := ""
		for _, a := range c.ips {
			if h, n, err := net.ParseCIDR(a); err == nil && subnet != nil && subnet.Contains(h) {
				if ones, _ := n.Mask.Size(); ones == 32 {
					ip = h.String()
					break
				}
			}
		}
		if ip == "" || ips[ip] {
			continue // not one of ours, for example a link to another site
		}
		name := byKey[c.pub].name
		if name == "" {
			name = freeName(c.name, c.pub, names)
		}
		if err := insert(name, c.pub, ip, 0, nil); err != nil {
			return err
		}
	}
	for _, f := range files {
		if f.pub == "" || f.ip == "" || known[f.pub] || names[f.name] || ips[f.ip] || !anyNameRe.MatchString(f.name) {
			continue
		}
		if err := insert(f.name, f.pub, f.ip, 1, ReasonManual); err != nil {
			return err
		}
	}
	return nil
}

var (
	anyNameRe = regexp.MustCompile(`^[A-Za-z0-9_-]{1,64}$`) // older versions allowed longer names
	notNameRe = regexp.MustCompile(`[^A-Za-z0-9_-]+`)
)

// freeName turns a wg0.conf comment into a valid, unused peer name.
func freeName(comment, pub string, taken map[string]bool) string {
	comment, _, _ = strings.Cut(comment, " (TEMP")
	name := strings.Trim(notNameRe.ReplaceAllString(comment, "-"), "-_")
	if name == "" {
		name = "peer-" + strings.Trim(notNameRe.ReplaceAllString(pub[:min(8, len(pub))], ""), "-_")
	}
	if len(name) > 28 {
		name = name[:28]
	}
	try := name
	for i := 2; ; i++ {
		if _, err := os.Lstat(clientPath(try)); !taken[try] && err != nil {
			return try
		}
		try = fmt.Sprintf("%s-%d", name, i)
	}
}

// saveMissingKeys stores keys the DB does not have (CLI-made peers) or has in plain text.
func saveMissingKeys(db *sql.DB, peers []Peer, files []clientFile) error {
	for i := range peers {
		p := &peers[i]
		priv := ""
		if p.EncKey == "" || p.EncKey == "CLI_MANAGED" {
			for _, f := range files {
				if f.pub == p.PublicKey {
					priv = f.priv
				}
			}
		} else if len(p.EncKey) == 44 && pubOf(p.EncKey) == p.PublicKey {
			priv = p.EncKey
		}
		if priv == "" {
			continue
		}
		enc, err := auth.Encrypt(priv)
		if err != nil {
			return err
		}
		if _, err := db.Exec("UPDATE peers SET encrypted_private_key = ? WHERE id = ?", enc, p.ID); err != nil {
			return err
		}
		p.EncKey = enc
	}
	return nil
}

// repairConf makes wg0.conf and wg0 hold exactly the enabled peers. Peers unknown to the
// DB are left alone.
func repairConf(db *sql.DB, peers []Peer) error {
	b, err := os.ReadFile(confPath())
	if err != nil {
		return err
	}
	content := string(b)
	owner := map[string]string{}
	for _, c := range confPeers(content) {
		for _, a := range c.ips {
			owner[strings.TrimSuffix(a, "/32")] = c.pub
		}
	}
	live, liveErr := Live()
	changed := content
	var add, drop []string
	for _, p := range peers {
		block := Block(changed, p.PublicKey)
		_, isLive := live[p.PublicKey]
		if p.Disabled {
			if block != "" {
				saveMarker(p, block)
				changed = RemoveBlock(changed, p.PublicKey)
			}
			if isLive {
				drop = append(drop, p.PublicKey)
				if _, err := db.Exec("UPDATE peers SET rx_bytes = 0, tx_bytes = 0 WHERE id = ?", p.ID); err != nil {
					return err
				}
			}
			continue
		}
		if block == "" {
			if net.ParseIP(p.IP).To4() == nil || owner[p.IP] != "" {
				slog.Error("Peer cannot be put back in wg0.conf: its address is invalid or used by another peer", "peer", p.Name, "ip", p.IP)
				continue
			}
			owner[p.IP] = p.PublicKey
			block = StandardBlock(p.Name, p.PublicKey, p.IP)
			changed = AddBlock(changed, block)
			slog.Info("Put an enabled peer back in wg0.conf", "peer", p.Name)
		}
		if liveErr == nil && !isLive {
			add = append(add, block)
		}
	}
	if changed != content {
		if err := writeAtomic(confPath(), changed); err != nil {
			return err
		}
	}
	for _, pub := range drop {
		removeLive(pub)
	}
	for _, block := range add {
		addLive(block)
	}
	if liveErr != nil && changed != content {
		askHostReload(liveErr)
	}
	return nil
}

// repairFiles restores missing client files and makes the .disabled markers match the DB.
func repairFiles(peers []Peer, settings ClientSettings, settingsErr error) {
	for _, p := range peers {
		if _, err := os.Stat(clientPath(p.Name)); errors.Is(err, os.ErrNotExist) && settingsErr == nil {
			if priv := decryptKey(p); priv != "" {
				if err := writeAtomic(clientPath(p.Name), BuildClient(priv, p, settings)); err != nil {
					slog.Error("Could not restore a client file", "peer", p.Name, "error", err)
				}
			}
		}
		if p.Disabled {
			saveMarker(p, "")
		} else if err := os.Remove(marker(p)); err != nil && !errors.Is(err, os.ErrNotExist) {
			slog.Error("Could not remove the disabled marker", "peer", p.Name, "error", err)
		}
	}
}
