package wgconf

import (
	"database/sql"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/SamNet-dev/wg-orchestrator/services/api/internal/auth"
	"github.com/SamNet-dev/wg-orchestrator/services/api/internal/config"
	_ "modernc.org/sqlite"
)

const schema = `
CREATE TABLE system_config (key TEXT PRIMARY KEY, value TEXT);
CREATE TABLE peers (id INTEGER PRIMARY KEY AUTOINCREMENT, name TEXT UNIQUE NOT NULL, public_key TEXT UNIQUE NOT NULL,
 encrypted_private_key TEXT NOT NULL, allowed_ips TEXT NOT NULL, disabled INTEGER DEFAULT 0, last_handshake DATETIME,
 rx_bytes INTEGER DEFAULT 0, tx_bytes INTEGER DEFAULT 0, total_rx_bytes INTEGER DEFAULT 0, total_tx_bytes INTEGER DEFAULT 0,
 data_limit_gb INTEGER DEFAULT 0, expires_at INTEGER, disabled_reason TEXT,
 limit_period TEXT DEFAULT 'total', period_start INTEGER, client_routes TEXT);
CREATE TABLE historical_usage (id INTEGER PRIMARY KEY, peer_name TEXT, public_key TEXT, rx_bytes INTEGER, tx_bytes INTEGER);`

// fakeWG stands in for the kernel interface.
type fakeWG struct {
	sync.Mutex
	down  bool
	peers map[string]*LivePeer
	addrs map[string]bool
}

func (f *fakeWG) run(stdin, name string, args ...string) (string, error) {
	f.Lock()
	defer f.Unlock()
	if f.down {
		return "", errors.New("no such device")
	}
	cmd := name + " " + strings.Join(args, " ")
	switch {
	case cmd == "wg show wg0 dump":
		out := "priv\tpub\t51820\toff\n"
		for k, p := range f.peers {
			out += fmt.Sprintf("%s\t(none)\t(none)\tips\t%d\t%d\t%d\toff\n", k, p.Handshake, p.Rx, p.Tx)
		}
		return out, nil
	case cmd == "wg addconf wg0 /dev/stdin":
		k := value(stdin, "PublicKey")
		if f.peers[k] == nil {
			f.peers[k] = &LivePeer{}
		}
	case strings.HasPrefix(cmd, "wg set wg0 peer ") && strings.HasSuffix(cmd, " remove"):
		delete(f.peers, args[3])
	case strings.HasPrefix(cmd, "ip address add "):
		f.addrs[args[2]] = true
	case strings.HasPrefix(cmd, "ip address del "):
		delete(f.addrs, args[2])
	default:
		return "", errors.New("unexpected command: " + cmd)
	}
	return "", nil
}

func (f *fakeWG) traffic(pub string, rx, tx int64) {
	f.Lock()
	defer f.Unlock()
	f.peers[pub].Rx, f.peers[pub].Tx = rx, tx
}

func setup(t *testing.T, subnet, server string) (*sql.DB, *fakeWG) {
	t.Helper()
	dir := t.TempDir()
	for k, v := range map[string]string{"WG_CONFIG_PATH": "wg0.conf", "WG_PUBKEY_PATH": "publickey", "CLIENTS_DIR": "clients",
		"MASTER_KEY_PATH": "master.key", "SAMNET_DB_PATH": "samnet.db"} {
		t.Setenv(k, filepath.Join(dir, v))
	}
	config.Load()
	priv, pub, _ := auth.GenerateWireGuardKeys()
	write(t, confPath(), "[Interface]\nAddress = "+server+"\nListenPort = 51820\nPrivateKey = "+priv+"\n\n# Peers\n")
	write(t, filepath.Join(dir, "publickey"), pub+"\n")
	os.Mkdir(filepath.Join(dir, "clients"), 0700)
	db, err := sql.Open("sqlite", filepath.Join(dir, "samnet.db")+"?_pragma=busy_timeout(10000)&_pragma=journal_mode(WAL)&_txlock=immediate")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { db.Close() })
	must(t, dbExec(db, schema))
	must(t, dbExec(db, "INSERT INTO system_config VALUES ('wan_ip','203.0.113.7'),('listen_port','51820'),('subnet_cidr',?)", subnet))
	f := &fakeWG{peers: map[string]*LivePeer{}, addrs: map[string]bool{server: true}}
	oldRun, oldLookup := run, lookupPublicIP
	run, lookupPublicIP = f.run, func() string { return "" }
	t.Cleanup(func() { run, lookupPublicIP = oldRun, oldLookup })
	return db, f
}

func dbExec(db *sql.DB, q string, args ...any) error { _, err := db.Exec(q, args...); return err }

func must(t *testing.T, err error) {
	t.Helper()
	if err != nil {
		t.Fatal(err)
	}
}

func write(t *testing.T, path, s string) { t.Helper(); must(t, os.WriteFile(path, []byte(s), 0600)) }

func read(t *testing.T, path string) string {
	t.Helper()
	b, err := os.ReadFile(path)
	must(t, err)
	return string(b)
}

func create(t *testing.T, db *sql.DB, names ...string) []Peer {
	t.Helper()
	var out []Peer
	for _, n := range names {
		p, err := CreatePeer(db, NewPeer{Name: n})
		must(t, err)
		out = append(out, p)
	}
	return out
}

func get(t *testing.T, db *sql.DB, id int64) Peer {
	t.Helper()
	p, err := GetPeer(db, id)
	must(t, err)
	return p
}

func wantStatus(t *testing.T, err error, status int) {
	t.Helper()
	var e *Error
	if !errors.As(err, &e) || e.Status != status {
		t.Fatalf("got error %v, want status %d", err, status)
	}
}

// consistent checks the main rule: in wg0.conf and live if and only if enabled.
func consistent(t *testing.T, db *sql.DB, f *fakeWG) {
	t.Helper()
	peers, err := ListPeers(db)
	must(t, err)
	conf := read(t, confPath())
	enabled := 0
	for _, p := range peers {
		inConf, live := Block(conf, p.PublicKey) != "", f.peers[p.PublicKey] != nil
		if inConf == p.Disabled || live == p.Disabled {
			t.Errorf("%s: disabled=%v but in conf=%v, live=%v", p.Name, p.Disabled, inConf, live)
		}
		if !p.Disabled {
			enabled++
		}
		if _, err := os.Stat(marker(p)); (err == nil) != p.Disabled {
			t.Errorf("%s: wrong .disabled marker", p.Name)
		}
		priv, err := PrivateKey(p)
		must(t, err)
		if file := read(t, clientPath(p.Name)); !strings.Contains(file, priv) || !strings.Contains(file, "Address = "+p.IP+"/") {
			t.Errorf("%s: client file is not its own:\n%s", p.Name, file)
		}
	}
	if n := len(confPeers(conf)); n != enabled {
		t.Errorf("wg0.conf has %d peers, want %d", n, enabled)
	}
}

func TestBlockEditorKeepsEverythingElse(t *testing.T) {
	conf := "[Interface]\nAddress = 10.0.0.1/24\r\n# Peers\n\n[Peer]\n# bob\nPublicKey = KB=\nAllowedIPs = 10.0.0.2/32\n\n" +
		"# office router, do not touch\n[Peer]\n  publickey=KO= # inline\nPresharedKey = S=\nEndpoint = 1.2.3.4:5\nAllowedIPs = 10.0.0.9/32, 192.168.0.0/24\n" +
		"[Peer]\n# bobby\nPublicKey = KB2=\nAllowedIPs = 10.0.0.3/32\n"
	if strings.Join(split(conf), "") != conf {
		t.Fatal("split changes the text")
	}
	got := RemoveBlock(conf, "KB=")
	want := strings.Replace(conf, "[Peer]\n# bob\nPublicKey = KB=\nAllowedIPs = 10.0.0.2/32\n\n", "", 1)
	if got != want {
		t.Fatalf("remove bob:\n%s", got)
	}
	if RemoveBlock(conf, "KB") != conf || RemoveBlock(conf, "") != conf {
		t.Fatal("a partial key matched")
	}
	if got := RemoveBlock(conf, "KO="); strings.Contains(got, "192.168") || !strings.Contains(got, "bobby") || !strings.Contains(got, "# bob\n") {
		t.Fatalf("remove office:\n%s", got)
	}
	if got := RenameBlock(conf, "KB=", "rob"); got != strings.Replace(conf, "# bob\n", "# rob\n", 1) {
		t.Fatalf("rename:\n%s", got)
	}
	if got := RenameBlock(conf, "KO=", "hq"); !strings.Contains(got, "[Peer]\n# hq\n  publickey") {
		t.Fatalf("rename without a comment:\n%s", got)
	}
	added := AddBlock(conf, StandardBlock("x", "KX=", "10.0.0.4"))
	if added != conf+"\n[Peer]\n# x\nPublicKey = KX=\nAllowedIPs = 10.0.0.4/32\n" || AddBlock(added, StandardBlock("x", "KX=", "10.0.0.4")) != added {
		t.Fatalf("add:\n%s", added)
	}
}

func TestSetLine(t *testing.T) {
	in := "[Interface]\nPrivateKey = K=\nDNS = 1.1.1.1\nMTU = 1420\n\n[Peer]\nEndpoint = h:1\n"
	if got := setLine(in, "DNS", "9.9.9.9"); got != strings.Replace(in, "1.1.1.1", "9.9.9.9", 1) {
		t.Fatalf("%q", got)
	}
	// Repairs files that an older version damaged.
	broken := strings.Replace(in, "DNS = 1.1.1.1\nMTU = 1420\n", "DNS = 9.9.9.9MTU = 1400\n", 1)
	got := setLine(setLine(broken, "DNS", "9.9.9.9"), "MTU", "1400")
	if got != "[Interface]\nPrivateKey = K=\nDNS = 9.9.9.9\nMTU = 1400\n\n[Peer]\nEndpoint = h:1\n" {
		t.Fatalf("%q", got)
	}
}

func TestLifecycle(t *testing.T) {
	db, f := setup(t, "10.100.0.0/24", "10.100.0.1/24")
	p := create(t, db, "alice", "bob", "bobby", "carol")
	consistent(t, db, f)
	if p[0].IP != "10.100.0.2" {
		t.Fatalf("first address %s", p[0].IP)
	}
	must(t, SetDisabled(db, p[1].ID, true)) // bob: bobby must stay
	consistent(t, db, f)
	must(t, SetDisabled(db, p[1].ID, false))
	consistent(t, db, f)
	must(t, RenamePeer(db, p[3].ID, "carl"))
	consistent(t, db, f)
	if !strings.Contains(read(t, confPath()), "# carl\nPublicKey = "+p[3].PublicKey) {
		t.Error("comment in wg0.conf not renamed")
	}
	before := read(t, clientPath("alice"))
	wantStatus(t, RenamePeer(db, p[3].ID, "alice"), 409)
	wantStatus(t, RenamePeer(db, p[3].ID, "../x"), 400)
	if read(t, clientPath("alice")) != before {
		t.Error("refused rename changed another peer's file")
	}
	must(t, SetDisabled(db, p[2].ID, true))
	must(t, RenamePeer(db, p[2].ID, "robert")) // disabled: marker moves along
	_, err := DeletePeer(db, p[1].ID)
	must(t, err)
	consistent(t, db, f)
	if _, err := DeletePeer(db, p[1].ID); err == nil {
		t.Error("second delete found a peer")
	}
	if again := create(t, db, "bob"); again[0].IP != p[1].IP {
		t.Errorf("free address not reused: %s", again[0].IP)
	}
	consistent(t, db, f)
}

func TestCreateRefusals(t *testing.T) {
	db, f := setup(t, "10.100.0.0/28", "10.100.0.1/28")
	create(t, db, "a")
	for _, c := range []struct {
		req    NewPeer
		status int
	}{
		{NewPeer{Name: ""}, 400}, {NewPeer{Name: "a b"}, 400}, {NewPeer{Name: "-x"}, 400}, {NewPeer{Name: "x\ny"}, 400},
		{NewPeer{Name: strings.Repeat("x", 33)}, 400}, {NewPeer{Name: "a"}, 409},
		{NewPeer{Name: "b", ExpiresInDays: 400}, 400}, {NewPeer{Name: "b", ExpiresInDays: -1}, 400},
		{NewPeer{Name: "b", IP: "10.100.0.1"}, 409}, {NewPeer{Name: "b", IP: "10.100.0.2"}, 409}, {NewPeer{Name: "b", IP: "10.100.0.15"}, 409},
		{NewPeer{Name: "b", IP: "20"}, 409}, {NewPeer{Name: "b", IP: "fd00::1"}, 400},
	} {
		_, err := CreatePeer(db, c.req)
		wantStatus(t, err, c.status)
	}
	for i := 0; i < 12; i++ {
		create(t, db, fmt.Sprintf("p%d", i))
	}
	_, err := CreatePeer(db, NewPeer{Name: "full"})
	wantStatus(t, err, 409)
	consistent(t, db, f)

	must(t, dbExec(db, "DELETE FROM system_config WHERE key='wan_ip'"))
	_, err = CreatePeer(db, NewPeer{Name: "noaddr"}) // never write YOUR_SERVER_IP into a config
	wantStatus(t, err, 409)
}

// A save that fails must change nothing anywhere.
func TestFailedSaveChangesNothing(t *testing.T) {
	db, f := setup(t, "10.100.0.0/24", "10.100.0.1/24")
	p := create(t, db, "a", "b")
	conf := read(t, confPath())
	must(t, dbExec(db, "CREATE TRIGGER no1 BEFORE UPDATE OF disabled ON peers BEGIN SELECT RAISE(ABORT,'disk'); END"))
	must(t, dbExec(db, "CREATE TRIGGER no2 BEFORE DELETE ON peers BEGIN SELECT RAISE(ABORT,'disk'); END"))
	must(t, dbExec(db, "CREATE TRIGGER no3 BEFORE INSERT ON peers BEGIN SELECT RAISE(ABORT,'disk'); END"))
	must(t, dbExec(db, "CREATE TRIGGER no4 BEFORE UPDATE OF name ON peers BEGIN SELECT RAISE(ABORT,'disk'); END"))
	if SetDisabled(db, p[0].ID, true) == nil || RenamePeer(db, p[0].ID, "z") == nil {
		t.Error("failed save reported as success")
	}
	if _, err := DeletePeer(db, p[0].ID); err == nil {
		t.Error("failed delete reported as success")
	}
	if _, err := CreatePeer(db, NewPeer{Name: "c"}); err == nil {
		t.Error("failed create reported as success")
	}
	if _, err := os.Stat(clientPath("c")); err == nil {
		t.Error("client file left behind")
	}
	if read(t, confPath()) != conf {
		t.Error("wg0.conf changed")
	}
	consistent(t, db, f)
}

func TestUsageAndLimits(t *testing.T) {
	db, f := setup(t, "10.100.0.0/24", "10.100.0.1/24")
	p := create(t, db, "a", "b")
	id, key := p[0].ID, p[0].PublicKey
	total := func(rx, tx int64) {
		t.Helper()
		must(t, CollectUsage(db))
		if g := get(t, db, id); g.TotalRx != rx || g.TotalTx != tx {
			t.Fatalf("total %d/%d, want %d/%d", g.TotalRx, g.TotalTx, rx, tx)
		}
	}
	f.traffic(key, 100, 1000)
	total(100, 1000)
	total(100, 1000) // no double count
	f.traffic(key, 150, 1500)
	total(150, 1500)
	f.traffic(key, 10, 20) // wg restarted
	total(160, 1520)
	f.traffic(key, 15, 30)
	must(t, SetDisabled(db, id, true)) // the last bytes are counted
	must(t, SetDisabled(db, id, false))
	total(165, 1530)
	f.traffic(key, 5, 5)
	total(170, 1535)
	f.down = true
	total(170, 1535)
	f.down = false

	must(t, SetLimit(db, id, 1))
	f.traffic(key, 5, 1<<30)
	cut, err := EnforceLimits(db)
	must(t, err)
	if len(cut) != 1 || get(t, db, id).Reason != ReasonLimit {
		t.Fatalf("not cut off: %v", cut)
	}
	consistent(t, db, f)
	wantStatus(t, SetDisabled(db, id, false), 409) // still over its limit
	must(t, SetLimit(db, id, 2))                   // raising the limit brings it back
	if get(t, db, id).Disabled {
		t.Fatal("still disabled")
	}
	consistent(t, db, f)
	must(t, SetLimit(db, id, 1)) // lowering it below the usage cuts it off at once
	must(t, ResetUsage(db, id))
	if g := get(t, db, id); g.Disabled || g.Used() != 0 {
		t.Fatalf("after reset: %+v", g)
	}
	f.traffic(key, 7, 0)
	must(t, ResetUsage(db, id)) // while connected
	total(0, 0)
	f.traffic(key, 9, 0)
	total(2, 0)

	// A manual disable is never lifted by the limit.
	must(t, SetDisabled(db, id, true))
	must(t, SetLimit(db, id, 50))
	must(t, ResetUsage(db, id))
	if !get(t, db, id).Disabled {
		t.Fatal("manual disable was lifted")
	}
	wantStatus(t, SetLimit(db, id, -5), 400)
	wantStatus(t, SetLimit(db, id, 8589934592), 400)
	wantStatus(t, SetLimit(db, 999, 1), 404)
	consistent(t, db, f)
}

func TestExpiry(t *testing.T) {
	db, f := setup(t, "10.100.0.0/24", "10.100.0.1/24")
	p := create(t, db, "keep", "old", "olddis", "clitemp", "clilater")
	f.traffic(p[1].PublicKey, 3, 4)
	must(t, SetDisabled(db, p[2].ID, true))
	must(t, dbExec(db, "UPDATE peers SET expires_at = ? WHERE name IN ('old','olddis')", time.Now().Unix()-10))
	must(t, dbExec(db, "UPDATE peers SET expires_at = datetime('now','-1 day') WHERE name='clitemp'"))
	must(t, dbExec(db, "UPDATE peers SET expires_at = datetime('now','+1 day') WHERE name='clilater'"))
	must(t, Sync(db)) // converts the text dates of old CLI versions
	gone, err := DeleteExpired(db)
	must(t, err)
	if strings.Join(gone, " ") != "old olddis clitemp" {
		t.Fatalf("deleted %v", gone)
	}
	if e := get(t, db, p[4].ID).ExpiresAt; e < time.Now().Unix()+80000 || e > time.Now().Unix()+90000 {
		t.Errorf("text date became %d", e)
	}
	var n, rx, tx int64
	must(t, db.QueryRow("SELECT COUNT(*), SUM(rx_bytes), SUM(tx_bytes) FROM historical_usage WHERE peer_name='old'").Scan(&n, &rx, &tx))
	if n != 1 || rx != 3 || tx != 4 {
		t.Errorf("history: %d rows, %d/%d", n, rx, tx)
	}
	consistent(t, db, f)
}

// Hand-made settings of a peer survive disable and enable.
func TestDisableKeepsPresharedKey(t *testing.T) {
	db, f := setup(t, "10.100.0.0/24", "10.100.0.1/24")
	p := create(t, db, "site")[0]
	conf := strings.Replace(read(t, confPath()), "AllowedIPs = "+p.IP+"/32\n", "PresharedKey = PSK=\nAllowedIPs = "+p.IP+"/32, 192.168.50.0/24\n", 1)
	write(t, confPath(), conf)
	must(t, SetDisabled(db, p.ID, true))
	must(t, RenamePeer(db, p.ID, "branch"))
	must(t, Sync(db))
	must(t, SetDisabled(db, p.ID, false))
	want := strings.Replace(conf, "# site\n", "# branch\n", 1)
	if got := read(t, confPath()); got != want {
		t.Errorf("got\n%s\nwant\n%s", got, want)
	}
	consistent(t, db, f)
}

// Sync must repair what the old versions broke, and leave the rest alone.
func TestSyncRepairs(t *testing.T) {
	db, f := setup(t, "10.100.0.0/24", "10.100.0.1/24")
	p := create(t, db, "a", "b", "cut", "nofile", "nokey")
	must(t, SetDisabled(db, p[2].ID, true))
	conf := RemoveBlock(read(t, confPath()), p[1].PublicKey)             // lost by the old delete bug
	conf = AddBlock(conf, StandardBlock("cut", p[2].PublicKey, p[2].IP)) // left behind by the old limit worker
	conf += "\n[Peer]\n# other site\nPublicKey = OTHER=\nAllowedIPs = 192.168.9.0/24\n"
	cliPriv, cliPub, _ := auth.GenerateWireGuardKeys()
	conf += "\n[Peer]\n# phone (TEMP - Expires: 2030-01-01)\nPublicKey = " + cliPub + "\nAllowedIPs = 10.100.0.50/32\n"
	write(t, confPath(), conf)
	filePriv, filePub, _ := auth.GenerateWireGuardKeys()
	write(t, clientPath("phone"), "[Interface]\nPrivateKey = "+cliPriv+"\nAddress = 10.100.0.50/24\n[Peer]\nAllowedIPs = 0.0.0.0/0\n")
	write(t, clientPath("leftover"), "[Interface]\nPrivateKey = "+filePriv+"\nAddress = 10.100.0.60/24\n[Peer]\nAllowedIPs = 10.100.0.0/24\n")
	delete(f.peers, p[1].PublicKey)
	f.peers[p[2].PublicKey] = &LivePeer{Rx: 5}
	f.peers[cliPub] = &LivePeer{}
	must(t, os.Remove(clientPath("nofile")))
	must(t, dbExec(db, "UPDATE peers SET encrypted_private_key='CLI_MANAGED' WHERE name='nokey'"))

	must(t, Sync(db))
	after := read(t, confPath())
	if !strings.Contains(after, "# other site\nPublicKey = OTHER=\nAllowedIPs = 192.168.9.0/24\n") {
		t.Error("hand-made peer changed")
	}
	write(t, confPath(), RemoveBlock(after, "OTHER="))
	consistent(t, db, f)
	peers, _ := ListPeers(db)
	byName := map[string]Peer{}
	for _, q := range peers {
		byName[q.Name] = q
	}
	if q := byName["phone"]; q.PublicKey != cliPub || q.IP != "10.100.0.50" || q.Disabled {
		t.Errorf("CLI peer adopted wrongly: %+v", q)
	}
	if q := byName["leftover"]; q.PublicKey != filePub || q.IP != "10.100.0.60" || !q.Disabled {
		t.Errorf("leftover file adopted wrongly: %+v", q)
	}
	if decryptKey(byName["nokey"]) == "" {
		t.Error("missing key not filled from the client file")
	}
	must(t, Sync(db)) // nothing left to do
	if read(t, confPath()) != RemoveBlock(after, "OTHER=") {
		t.Error("second sync changed wg0.conf")
	}
}

func TestDatabaseWinsOverForeignKeyInFile(t *testing.T) {
	db, _ := setup(t, "10.100.0.0/24", "10.100.0.1/24")
	p := create(t, db, "a", "b")
	b, _ := os.ReadFile(clientPath("b"))
	write(t, clientPath("a"), string(b)) // what the old rename bug did
	must(t, dbExec(db, "UPDATE peers SET encrypted_private_key='' WHERE id=?", p[0].ID))
	_, err := PrivateKey(get(t, db, p[0].ID))
	wantStatus(t, err, 409)
}

func TestInterfaceDownAsksHost(t *testing.T) {
	db, f := setup(t, "10.100.0.0/24", "10.100.0.1/24")
	trigger := filepath.Join(wgDir(), ".reload_trigger")
	f.down = true
	p := create(t, db, "a")[0]
	for _, step := range []func() error{
		func() error { return nil },
		func() error { return SetDisabled(db, p.ID, true) },
		func() error { return SetDisabled(db, p.ID, false) },
		func() error { _, err := DeletePeer(db, p.ID); return err },
	} {
		must(t, step())
		if os.Remove(trigger) != nil {
			t.Error("no reload trigger written")
		}
	}
}

func TestParallelCreate(t *testing.T) {
	db, f := setup(t, "10.100.0.0/24", "10.100.0.1/24")
	victims := create(t, db, "v1", "v2", "v3", "v4", "v5")
	var wg sync.WaitGroup
	do := func(fn func() error) {
		wg.Add(1)
		go func() {
			defer wg.Done()
			if err := fn(); err != nil {
				t.Error(err)
			}
		}()
	}
	for i := 0; i < 40; i++ {
		do(func() error { _, err := CreatePeer(db, NewPeer{Name: fmt.Sprintf("p%d", i)}); return err })
	}
	for i, v := range victims {
		if i%2 == 0 {
			do(func() error { return SetDisabled(db, v.ID, true) })
		} else {
			do(func() error { _, err := DeletePeer(db, v.ID); return err })
		}
		do(func() error { return CollectUsage(db) })
		do(func() error { return Sync(db) })
	}
	wg.Wait()
	peers, _ := ListPeers(db)
	ips := map[string]bool{}
	for _, p := range peers {
		ips[p.IP] = true
	}
	if len(peers) != 43 || len(ips) != 43 {
		t.Errorf("%d peers, %d addresses, want 43", len(peers), len(ips))
	}
	consistent(t, db, f)

	var ok, conflict int
	var mu sync.Mutex
	for i := 0; i < 8; i++ {
		wg.Add(1)
		go func() {
			defer wg.Done()
			_, err := CreatePeer(db, NewPeer{Name: "same"})
			var e *Error
			mu.Lock()
			defer mu.Unlock()
			if err == nil {
				ok++
			} else if errors.As(err, &e) && e.Status == 409 {
				conflict++
			}
		}()
	}
	wg.Wait()
	if ok != 1 || conflict != 7 {
		t.Errorf("same name: %d created, %d refused", ok, conflict)
	}
}

func TestLockTimesOut(t *testing.T) {
	db, _ := setup(t, "10.100.0.0/24", "10.100.0.1/24")
	old := lockTimeout
	lockTimeout = 100 * time.Millisecond
	defer func() { lockTimeout = old }()
	unlock, err := Lock()
	must(t, err)
	procMu.Unlock() // as if another process held the file lock
	wantStatus(t, CollectUsage(db), 503)
	procMu.Lock()
	unlock()
	must(t, CollectUsage(db))
}

func TestClientConfigAndSettings(t *testing.T) {
	db, _ := setup(t, "10.100.0.0/24", "10.100.0.1/24")
	p := create(t, db, "a")[0]
	priv, err := PrivateKey(p)
	must(t, err)
	want := "[Interface]\nPrivateKey = " + priv + "\nAddress = 10.100.0.2/32\nDNS = 1.1.1.1, 8.8.8.8\nMTU = 1380\n\n[Peer]\nPublicKey = " +
		serverPublicKey() + "\nAllowedIPs = 0.0.0.0/0, ::/0\nEndpoint = 203.0.113.7:51820\nPersistentKeepalive = 25\n"
	if got := read(t, clientPath("a")); got != want {
		t.Fatalf("got\n%s\nwant\n%s", got, want)
	}
	for _, bad := range [][2]string{{"", ""}, {"100", ""}, {"9000", ""}, {"x", ""}, {"", "dns.google"}, {"", "1.1.1.1\nPostUp = id"}, {"1400", "$1"}} {
		wantStatus(t, SetGlobal(db, bad[0], bad[1]), 400)
	}
	if read(t, clientPath("a")) != want {
		t.Fatal("refused settings changed a file")
	}
	must(t, SetGlobal(db, "1400", "9.9.9.9,2620:fe::fe"))
	want = strings.NewReplacer("DNS = 1.1.1.1, 8.8.8.8", "DNS = 9.9.9.9, 2620:fe::fe", "1380", "1400").Replace(want)
	if got := read(t, clientPath("a")); got != want {
		t.Fatalf("got\n%s\nwant\n%s", got, want)
	}
	must(t, SetConfig(db, "endpoint_hostname", "vpn.example.com"))
	s, err := LoadClientSettings(db)
	must(t, err)
	if BuildClient(priv, p, s) != strings.Replace(want, "203.0.113.7", "vpn.example.com", 1) {
		t.Error("download differs from the file, or the hostname is not used")
	}
	for h, ok := range map[string]bool{"vpn.example.com": true, "999.1.1.1": false, "1.2.3.4": true, "YOUR_SERVER_IP": false, "a b": false, "2001:db8::1": true, "x\ny": false, "home": true} {
		if validHost(h) != ok {
			t.Errorf("validHost(%q) = %v", h, !ok)
		}
	}
}

func TestChangeSubnet(t *testing.T) {
	db, f := setup(t, "10.100.0.0/24", "10.100.0.1/24")
	create(t, db, "a", "b")
	for _, bad := range []string{"foo/bar", "8.8.8.0/24", "10.0.0.0/31", "10.0.0.0/8", "fd00::/64", ""} {
		wantStatus(t, ChangeSubnet(db, bad), 400)
	}
	err := ChangeSubnet(db, "10.200.0.0/24")
	wantStatus(t, err, 409)
	if !strings.Contains(err.Error(), "a, b") {
		t.Errorf("message does not name the peers: %v", err)
	}
	f.down = true
	wantStatus(t, ChangeSubnet(db, "10.100.0.0/22"), 409)
	f.down = false
	if !strings.Contains(read(t, confPath()), "Address = 10.100.0.1/24\n") || GetConfig(db, "subnet_cidr") != "10.100.0.0/24" {
		t.Error("refused change was saved")
	}
	must(t, ChangeSubnet(db, "10.100.0.0/22"))
	if !strings.Contains(read(t, confPath()), "Address = 10.100.0.1/22\n") || GetConfig(db, "subnet_cidr") != "10.100.0.0/22" ||
		len(f.addrs) != 1 || !f.addrs["10.100.0.1/22"] {
		t.Errorf("change not applied: %v\n%s", f.addrs, read(t, confPath()))
	}
	consistent(t, db, f)
}

func TestMonthlyLimit(t *testing.T) {
	db, f := setup(t, "10.100.0.0/24", "10.100.0.1/24")
	p, err := CreatePeer(db, NewPeer{Name: "kid", LimitGB: 1, Monthly: true})
	must(t, err)
	total := create(t, db, "total")[0]
	must(t, SetLimit(db, total.ID, 1))
	enforce := func() { t.Helper(); _, err := EnforceLimits(db); must(t, err) }
	f.traffic(p.PublicKey, 1<<30, 5)
	f.traffic(total.PublicKey, 1<<30, 5)
	enforce()
	if a, b := get(t, db, p.ID), get(t, db, total.ID); a.Reason != ReasonLimit || b.Reason != ReasonLimit {
		t.Fatalf("not cut off: %+v %+v", a, b)
	}
	enforce() // same month: stays off
	if !get(t, db, p.ID).Disabled {
		t.Fatal("came back in the same month")
	}
	must(t, dbExec(db, "UPDATE peers SET period_start = CAST(strftime('%s','now','start of month','-1 second') AS INTEGER)"))
	enforce()
	if a := get(t, db, p.ID); a.Disabled || a.Used() != 0 {
		t.Fatalf("new month: %+v", a)
	}
	if b := get(t, db, total.ID); !b.Disabled || b.Used() != 1<<30+5 {
		t.Fatalf("total limit was reset: %+v", b)
	}
	var n, rx int64
	must(t, db.QueryRow("SELECT COUNT(*), SUM(rx_bytes) FROM historical_usage WHERE peer_name='kid'").Scan(&n, &rx))
	if n != 1 || rx != 1<<30 {
		t.Fatalf("history: %d rows, %d bytes", n, rx)
	}
	f.traffic(p.PublicKey, 100, 0)
	enforce() // the month was started once
	if a := get(t, db, p.ID); a.Used() != 100 {
		t.Fatalf("used %d", a.Used())
	}
	// Switching to monthly keeps what was used and does not reset right away.
	must(t, dbExec(db, "UPDATE peers SET period_start = NULL"))
	must(t, SetPeriod(db, total.ID, true))
	enforce()
	if b := get(t, db, total.ID); !b.Disabled || !b.Monthly || b.Used() == 0 {
		t.Fatalf("switch to monthly: %+v", b)
	}
	consistent(t, db, f)
}

func TestSetExpiry(t *testing.T) {
	db, f := setup(t, "10.100.0.0/24", "10.100.0.1/24")
	p := create(t, db, "guest")[0]
	now := time.Now().Unix()
	for _, bad := range []int64{-1, 1, now - 5, now + 11*366*86400} {
		wantStatus(t, SetExpiry(db, p.ID, bad), 400)
	}
	wantStatus(t, SetExpiry(db, 999, now+60), 404)
	write(t, clientPath("guest")+".expiry", "123")
	must(t, SetExpiry(db, p.ID, now+3600))
	if get(t, db, p.ID).ExpiresAt != now+3600 {
		t.Error("not saved")
	}
	if _, err := os.Stat(clientPath("guest") + ".expiry"); err == nil {
		t.Error("old expiry file is still there")
	}
	must(t, SetExpiry(db, p.ID, 0))
	if get(t, db, p.ID).ExpiresAt != 0 {
		t.Error("not cleared")
	}
	consistent(t, db, f)
}

func TestClientRoutes(t *testing.T) {
	for in, want := range map[string]string{
		"": "", " , ": "", "vpn": "vpn", "VPN, 192.168.1.7/24 ,vpn": "vpn,192.168.1.0/24", "10.0.0.1": "10.0.0.1/32",
		"fd00::5/64": "fd00::/64", "10.0.0.0/8,0.0.0.0/0": "",
	} {
		if got, err := NormalizeRoutes(in); err != nil || got != want {
			t.Errorf("%q: got %q, %v, want %q", in, got, err, want)
		}
	}
	for _, bad := range []string{"x", "10.0.0.0/33", "10.0.0", "10.0.0.0/8;reboot", "10.0.0.0/8\nDNS = 1.1.1.1", strings.Repeat("10.0.0.0/8 ", 2)} {
		if got, err := NormalizeRoutes(bad); err == nil {
			t.Errorf("%q was accepted as %q", bad, got)
		}
	}
	db, f := setup(t, "10.100.0.0/24", "10.100.0.1/24")
	p, err := CreatePeer(db, NewPeer{Name: "work", Routes: "vpn, 192.168.1.0/24"})
	must(t, err)
	has := func(line string) {
		t.Helper()
		if !strings.Contains(read(t, clientPath("work")), "\n"+line+"\n") {
			t.Errorf("%q is not in the client file:\n%s", line, read(t, clientPath("work")))
		}
	}
	has("AllowedIPs = 10.100.0.0/24, 192.168.1.0/24")
	must(t, SetRoutes(db, p.ID, ""))
	has("AllowedIPs = 0.0.0.0/0, ::/0")
	must(t, SetRoutes(db, p.ID, "vpn"))
	has("AllowedIPs = 10.100.0.0/24")
	wantStatus(t, SetRoutes(db, p.ID, "nope"), 400)
	s, err := LoadClientSettings(db)
	must(t, err)
	priv, err := PrivateKey(p)
	must(t, err)
	if BuildClient(priv, get(t, db, p.ID), s) != read(t, clientPath("work")) {
		t.Error("download and file differ")
	}
	if !strings.Contains(read(t, confPath()), "AllowedIPs = "+p.IP+"/32\n") {
		t.Error("the server side must stay at one address")
	}
	consistent(t, db, f)
}
