// Package wgconf is the only place that changes peers. It keeps the DB, wg0.conf,
// the live interface and the client files in step, under the lock shared with samnet.sh.
package wgconf

import (
	"fmt"
	"os"
	"path/filepath"
	"sync"
	"syscall"
	"time"

	"github.com/SamNet-dev/wg-orchestrator/services/api/internal/config"
)

const iface = "wg0"

// Error is a problem the user can act on; Status is the HTTP status to use.
type Error struct {
	Status int
	Msg    string
}

func (e *Error) Error() string { return e.Msg }

func confPath() string           { return config.Get().WGConfigPath }
func wgDir() string              { return filepath.Dir(confPath()) }
func clientPath(n string) string { return filepath.Join(config.Get().ClientsDir, n+".conf") }

var (
	procMu      sync.Mutex
	lockTimeout = 15 * time.Second
)

// Lock takes the lock shared with the CLI. It covers wg0.conf, IP allocation and usage
// counters. Never hold it during network calls.
func Lock() (unlock func(), err error) {
	procMu.Lock()
	f, err := os.OpenFile(filepath.Join(wgDir(), ".samnet.lock"), os.O_CREATE|os.O_RDWR, 0600)
	if err != nil {
		procMu.Unlock()
		return nil, fmt.Errorf("open lock file: %w", err)
	}
	for deadline := time.Now().Add(lockTimeout); ; time.Sleep(50 * time.Millisecond) {
		err = syscall.Flock(int(f.Fd()), syscall.LOCK_EX|syscall.LOCK_NB)
		if err == nil {
			return func() { f.Close(); procMu.Unlock() }, nil
		}
		if time.Now().After(deadline) {
			f.Close()
			procMu.Unlock()
			return nil, &Error{503, "Another SamNet operation is still running. Try again in a moment."}
		}
	}
}

// writeAtomic replaces path in one step, so a crash never leaves half a file.
func writeAtomic(path, content string) error {
	f, err := os.CreateTemp(filepath.Dir(path), ".samnet-tmp-*") // created 0600
	if err != nil {
		return err
	}
	defer os.Remove(f.Name())
	if _, err = f.WriteString(content); err == nil {
		err = f.Sync()
	}
	if cerr := f.Close(); err == nil {
		err = cerr
	}
	if err != nil {
		return err
	}
	return os.Rename(f.Name(), path)
}
