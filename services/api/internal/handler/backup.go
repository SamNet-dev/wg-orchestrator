package handler

import (
	"archive/tar"
	"compress/gzip"
	"database/sql"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"log/slog"
	"net/http"
	"os"
	"path/filepath"
	"syscall"
	"time"

	"github.com/SamNet-dev/wg-orchestrator/services/api/internal/config"
	"github.com/SamNet-dev/wg-orchestrator/services/api/internal/middleware"
)

// backupVersion goes into the archive's VERSION file. Keep equal to SAMNET_VERSION in samnet.sh.
const backupVersion = "1.1.0"

const (
	stateLockFile = "/etc/wireguard/.samnet.lock"
	firewallRules = "/etc/samnet-ports.nft"
)

// CreateBackup sends a complete backup. The layout is the same as in samnet.sh:
// wireguard/, data/, clients/, firewall/, VERSION.
func CreateBackup(db *sql.DB) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		// Private (0700), and removed again: the archive holds every key
		dir, err := os.MkdirTemp("", "samnet-backup-")
		if err != nil {
			backupFailed(w, err)
			return
		}
		defer os.RemoveAll(dir)

		archive := filepath.Join(dir, "backup.tar.gz")
		if err := writeBackup(db, dir, archive); err != nil {
			backupFailed(w, err)
			return
		}
		file, err := os.Open(archive)
		if err != nil {
			backupFailed(w, err)
			return
		}
		defer file.Close()

		audit(db, r, middleware.GetUserID(r), "BACKUP_DOWNLOAD", "system", "Full backup downloaded")

		// The server's normal write timeout is too short for a slow line
		http.NewResponseController(w).SetWriteDeadline(time.Now().Add(10 * time.Minute))
		name := fmt.Sprintf("samnet-backup-%s.tar.gz", time.Now().Format("20060102-150405"))
		w.Header().Set("Content-Disposition", fmt.Sprintf("attachment; filename=%q", name))
		w.Header().Set("Content-Type", "application/gzip")
		w.Header().Set("Cache-Control", "no-store")
		http.ServeContent(w, r, name, time.Time{}, file)
	}
}

func backupFailed(w http.ResponseWriter, err error) {
	apiErrors.Add(1)
	slog.Error("Backup failed", "error", err)
	http.Error(w, "Backup failed: "+err.Error(), http.StatusInternalServerError)
}

func writeBackup(db *sql.DB, dir, archive string) error {
	// Keep the CLI from changing peers between the database copy and the file copies
	if lock, err := os.OpenFile(stateLockFile, os.O_CREATE|os.O_RDWR, 0600); err == nil {
		defer lock.Close()
		if err := syscall.Flock(int(lock.Fd()), syscall.LOCK_SH); err != nil {
			return fmt.Errorf("state lock: %w", err)
		}
	}

	// Let SQLite make the copy. Opening the live file ourselves would miss the data in
	// the WAL, and closing it would drop SQLite's locks and corrupt the database.
	dbCopy := filepath.Join(dir, "samnet.db")
	if _, err := db.Exec("VACUUM INTO ?", dbCopy); err != nil {
		return fmt.Errorf("database copy: %w", err)
	}

	out, err := os.OpenFile(archive, os.O_CREATE|os.O_EXCL|os.O_WRONLY, 0600)
	if err != nil {
		return err
	}
	defer out.Close()
	gz := gzip.NewWriter(out)
	tw := tar.NewWriter(gz)

	cfg := config.Get()
	wgDir := filepath.Dir(cfg.WGConfigPath)
	for _, f := range []struct {
		src, name string
		optional  bool
	}{
		{dbCopy, "data/samnet.db", false},
		{cfg.MasterKeyPath, "data/master.key", false},
		{cfg.WGConfigPath, "wireguard/wg0.conf", false},
		{filepath.Join(wgDir, "privatekey"), "wireguard/privatekey", false},
		{filepath.Join(wgDir, "publickey"), "wireguard/publickey", true}, // follows from the private key
		{firewallRules, "firewall/samnet-ports.nft", true},               // not mounted in the container
	} {
		err := addFileToTar(tw, f.src, f.name)
		if err != nil && !(f.optional && errors.Is(err, fs.ErrNotExist)) {
			return err
		}
	}

	clients, err := os.ReadDir(cfg.ClientsDir)
	if err != nil && !errors.Is(err, fs.ErrNotExist) {
		return err
	}
	for _, c := range clients {
		if !c.Type().IsRegular() {
			continue
		}
		if err := addFileToTar(tw, filepath.Join(cfg.ClientsDir, c.Name()), "clients/"+c.Name()); err != nil {
			return err
		}
	}

	version := []byte(backupVersion + "\n")
	if err := tw.WriteHeader(&tar.Header{Name: "VERSION", Mode: 0600, Size: int64(len(version)), ModTime: time.Now()}); err != nil {
		return err
	}
	if _, err := tw.Write(version); err != nil {
		return err
	}

	if err := tw.Close(); err != nil {
		return err
	}
	if err := gz.Close(); err != nil {
		return err
	}
	return out.Close()
}

func addFileToTar(tw *tar.Writer, srcPath, destName string) error {
	file, err := os.Open(srcPath)
	if err != nil {
		return err
	}
	defer file.Close()

	info, err := file.Stat()
	if err != nil {
		return err
	}
	header, err := tar.FileInfoHeader(info, "")
	if err != nil {
		return err
	}
	header.Name = destName
	if err := tw.WriteHeader(header); err != nil {
		return err
	}
	_, err = io.Copy(tw, file)
	return err
}
