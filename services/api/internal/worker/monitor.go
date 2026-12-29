package worker

import (
	"database/sql"
	"log/slog"
	"time"

	"github.com/SamNet-dev/wg-orchestrator/services/api/internal/wgconf"
)

// every runs a job now and then at each interval, and logs its errors.
func every(d time.Duration, job string, f func() error) {
	for ; ; time.Sleep(d) {
		if err := f(); err != nil {
			slog.Error("Background job failed", "job", job, "error", err)
		}
	}
}

// MonitorWorker keeps the DB, wg0.conf, wg0 and the client files in step.
func MonitorWorker(db *sql.DB) {
	every(time.Minute, "sync", func() error { return wgconf.Sync(db) })
}

// LimitWorker counts usage and cuts off peers that used up their data limit.
func LimitWorker(db *sql.DB) {
	every(10*time.Second, "limits", func() error {
		cut, err := wgconf.EnforceLimits(db)
		if len(cut) > 0 {
			slog.Info("Data limit reached, peers disabled", "peers", cut)
		}
		return err
	})
}

// ExpiryWorker deletes temporary peers when their time is up.
func ExpiryWorker(db *sql.DB) {
	every(time.Minute, "expiry", func() error {
		gone, err := wgconf.DeleteExpired(db)
		if len(gone) > 0 {
			slog.Info("Expired peers deleted", "peers", gone)
		}
		return err
	})
}
