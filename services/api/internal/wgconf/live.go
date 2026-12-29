package wgconf

import (
	"bytes"
	"fmt"
	"log/slog"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"strings"
	"time"
)

// run executes a host command. Tests replace it.
var run = func(stdin, name string, args ...string) (string, error) {
	cmd := exec.Command(name, args...)
	cmd.Stdin = strings.NewReader(stdin)
	var stderr bytes.Buffer
	cmd.Stderr = &stderr
	out, err := cmd.Output()
	if err != nil {
		return "", fmt.Errorf("%s: %w: %s", name, err, strings.TrimSpace(stderr.String()))
	}
	return string(out), nil
}

// LivePeer is one peer as `wg show wg0 dump` prints it. Rx is what the server received.
type LivePeer struct {
	Rx, Tx    int64
	Handshake int64 // unix seconds, 0 = never
}

// Live reads the interface. An error means wg0 is down or not visible.
func Live() (map[string]LivePeer, error) {
	out, err := run("", "wg", "show", iface, "dump")
	if err != nil {
		return nil, err
	}
	peers := map[string]LivePeer{}
	for _, line := range strings.Split(out, "\n") {
		f := strings.Split(line, "\t")
		if len(f) < 8 { // the first line describes the interface itself
			continue
		}
		var p LivePeer
		p.Handshake, _ = strconv.ParseInt(f[4], 10, 64)
		p.Rx, _ = strconv.ParseInt(f[5], 10, 64)
		p.Tx, _ = strconv.ParseInt(f[6], 10, 64)
		peers[f[0]] = p
	}
	return peers, nil
}

// addLive and removeLive change the running interface. If that fails (wg0 not visible from
// here), the host service samnet-wg-sync applies wg0.conf instead.
func addLive(block string) {
	if _, err := run(block, "wg", "addconf", iface, "/dev/stdin"); err != nil {
		askHostReload(err)
	}
}

func removeLive(pub string) {
	if _, err := run("", "wg", "set", iface, "peer", pub, "remove"); err != nil {
		askHostReload(err)
	}
}

func askHostReload(cause error) {
	slog.Warn("wg0 could not be changed directly, asking the host to reload it", "error", cause)
	path := filepath.Join(wgDir(), ".reload_trigger")
	if err := os.WriteFile(path, []byte(strconv.FormatInt(time.Now().Unix(), 10)), 0600); err != nil {
		slog.Error("Could not write the reload trigger", "error", err)
	}
}
