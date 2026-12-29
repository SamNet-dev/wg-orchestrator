package main

import (
	"context"
	"database/sql"
	"encoding/json"
	"flag"
	"fmt"
	"log/slog"
	"net"
	"net/http"
	"os"
	"os/signal"
	"path/filepath"
	"runtime/debug"
	"strings"
	"syscall"
	"time"

	"github.com/SamNet-dev/wg-orchestrator/services/api/internal/auth"
	"github.com/SamNet-dev/wg-orchestrator/services/api/internal/config"
	"github.com/SamNet-dev/wg-orchestrator/services/api/internal/db"
	"github.com/SamNet-dev/wg-orchestrator/services/api/internal/handler"
	"github.com/SamNet-dev/wg-orchestrator/services/api/internal/middleware"
	"github.com/SamNet-dev/wg-orchestrator/services/api/internal/worker"
)

func main() {
	// Early logging to stderr for container troubleshooting
	fmt.Fprintf(os.Stderr, "[BOOT] API starting... (Time: %s)\n", time.Now().Format(time.RFC3339))

	createAdmin := flag.String("create-admin", "", "Create admin user with this username")
	adminPass := flag.String("password", "", "Password for the admin user")
	decryptFlag := flag.String("decrypt", "", "Decrypt a base64 string using the master key")
	encryptFlag := flag.String("encrypt", "", "Encrypt a plaintext string using the master key")
	flag.Parse()

	// Without this check a missing password would start a second server
	if *createAdmin != "" && len(*adminPass) < auth.MinPasswordLen {
		fmt.Fprintf(os.Stderr, "-create-admin needs -password with at least %d characters\n", auth.MinPasswordLen)
		os.Exit(2)
	}

	// CLI Mode: Crypt utility (for samnet.sh integration)
	if *decryptFlag != "" || *encryptFlag != "" {
		// Initialize config just to get paths (don't validate full stack)
		_ = config.Load()

		if *decryptFlag != "" {
			fmt.Fprintf(os.Stderr, "[BOOT] Running in decrypt mode\n")
			plaintext, err := auth.Decrypt(*decryptFlag)
			if err != nil {
				fmt.Fprintf(os.Stderr, "Decryption failed: %v\n", err)
				os.Exit(1)
			}
			fmt.Print(plaintext)
		} else {
			fmt.Fprintf(os.Stderr, "[BOOT] Running in encrypt mode\n")
			ciphertext, err := auth.Encrypt(*encryptFlag)
			if err != nil {
				fmt.Fprintf(os.Stderr, "Encryption failed: %v\n", err)
				os.Exit(1)
			}
			fmt.Print(ciphertext)
		}
		os.Exit(0)
	}

	fmt.Fprintf(os.Stderr, "[BOOT] Loading configuration...\n")
	cfg := config.Load()
	if err := cfg.Validate(); err != nil {
		slog.Error("Invalid config", "error", err)
		os.Exit(1)
	}

	fmt.Fprintf(os.Stderr, "[BOOT] Opening database at %s...\n", cfg.DBPath)
	if err := db.RunMigrations(cfg.DBPath); err != nil {
		slog.Error("Failed to run migrations", "error", err)
		os.Exit(1)
	}
	database, err := db.Connect(cfg.DBPath)
	if err != nil {
		slog.Error("Failed to connect to DB", "error", err)
		os.Exit(1)
	}
	defer database.Close()
	if err := db.ValidateSchema(database); err != nil {
		slog.Error("Database schema validation failed", "error", err)
		os.Exit(1)
	}

	// CLI Mode: Create admin user, or reset an existing one
	if *createAdmin != "" {
		if err := auth.SetAdmin(database, *createAdmin, *adminPass); err != nil {
			slog.Error("Failed to create user", "error", err)
			os.Exit(1)
		}
		slog.Info("User created successfully", "username", *createAdmin)
		return
	}

	slog.SetDefault(slog.New(slog.NewJSONHandler(os.Stdout, nil)))

	// Created now, so that every backup has it. A damaged key must be fixed by hand,
	// but it is no reason to keep the whole panel down.
	if _, err := auth.GetMasterKey(); err != nil {
		slog.Error("Master key problem: stored peer keys cannot be read", "error", err)
	}

	// Start background workers with panic recovery
	var safeWorker func(name string, workerFunc func(*sql.DB))
	safeWorker = func(name string, workerFunc func(*sql.DB)) {
		go func() {
			defer func() {
				if r := recover(); r != nil {
					slog.Error("Worker crashed - restarting", "worker", name, "panic", r, "stack", string(debug.Stack()))
					time.Sleep(10 * time.Second)
					safeWorker(name, workerFunc) // Restart with backoff
				}
			}()
			workerFunc(database)
		}()
	}

	safeWorker("limits", worker.LimitWorker)
	safeWorker("expiry", worker.ExpiryWorker)
	safeWorker("ddns", worker.DDNSWorker)
	safeWorker("monitor", worker.MonitorWorker)

	// Start System Stats Worker (1s ticker, no database needed)
	go worker.StatsWorker()

	// Run DB maintenance every hour
	go func() {
		ticker := time.NewTicker(1 * time.Hour)
		defer ticker.Stop()
		for range ticker.C {
			db.RunMaintenance(database)
		}
	}()

	srv := &http.Server{
		Addr:              net.JoinHostPort(cfg.ListenAddr, cfg.Port),
		Handler:           newRouter(database),
		ReadHeaderTimeout: 5 * time.Second,
		ReadTimeout:       15 * time.Second,
		WriteTimeout:      30 * time.Second,
		IdleTimeout:       120 * time.Second,
	}

	go func() {
		slog.Info("Starting API", "address", srv.Addr)
		if err := srv.ListenAndServe(); err != nil && err != http.ErrServerClosed {
			slog.Error("Server failure", "error", err)
			os.Exit(1)
		}
	}()

	quit := make(chan os.Signal, 1)
	signal.Notify(quit, syscall.SIGINT, syscall.SIGTERM)
	<-quit
	slog.Info("Shutting down server...")

	// Stop rate limiter cleanup goroutine
	middleware.StopGlobalLimiter()

	ctx, cancel := context.WithTimeout(context.Background(), 30*time.Second)
	defer cancel()

	if err := srv.Shutdown(ctx); err != nil {
		slog.Error("Server forced to shutdown", "error", err)
		os.Exit(1)
	}

	slog.Info("Server stopped gracefully")
}

// newRouter wires all routes. Every /api/v1 route needs a login except /login, and
// admin rights unless it is registered with "anyUser".
func newRouter(database *sql.DB) http.Handler {
	mux := http.NewServeMux()

	// Public: liveness only, no data
	mux.HandleFunc("/health/live", handler.HealthLive)
	mux.HandleFunc("/health/ready", handler.HealthReady(database))

	// These name the peers: local programs or a logged-in admin
	mux.Handle("/metrics", middleware.LocalOrAdmin(database, handler.Metrics(database)))
	mux.Handle("/health/sync", middleware.LocalOrAdmin(database, healthSync(database)))

	publicAPI := http.NewServeMux()
	publicAPI.HandleFunc("POST /login", handler.Login(database))

	protectedAPI := http.NewServeMux()
	anyUser := protectedAPI.HandleFunc
	admin := func(pattern string, h http.HandlerFunc) {
		protectedAPI.Handle(pattern, middleware.RequireAdmin(h))
	}

	// Account
	anyUser("POST /logout", handler.Logout(database))
	anyUser("POST /users/password", handler.ChangePassword(database))

	// Peers
	anyUser("GET /peers", handler.ListPeers(database))
	admin("POST /peers", handler.CreatePeer(database))
	admin("GET /peers/config", handler.DownloadPeerConfig(database))
	admin("GET /peers/qr", handler.GetPeerQR(database))
	admin("GET /peers/export", handler.ExportAllPeers(database))
	admin("DELETE /peers/{id}", handler.DeletePeer(database))
	admin("PUT /peers/{id}", handler.UpdatePeer(database))
	admin("POST /peers/{id}/reset-usage", handler.ResetPeerUsage(database))

	admin("GET /backup", handler.CreateBackup(database))
	admin("GET /audit-logs", handler.AuditLogs(database))

	// Subnet
	anyUser("GET /network/subnet", handler.GetCurrentSubnet(database))
	admin("POST /network/subnet", handler.ConfigureSubnet(database))
	anyUser("GET /subnets/presets", handler.GetSubnetPresets(database))
	anyUser("GET /subnets/current", handler.GetCurrentSubnet(database))
	admin("POST /subnets/configure", handler.ConfigureSubnet(database))
	anyUser("GET /network/stats", handler.SubnetStats(database))

	// Network settings
	anyUser("GET /network/global", handler.GetGlobalSettings(database))
	admin("POST /network/global", handler.UpdateGlobalSettings(database))

	// DDNS
	admin("GET /ddns/config", handler.GetDDNSConfig(database))
	admin("POST /ddns/config", handler.UpdateDDNSConfig(database))
	admin("POST /ddns/force-update", handler.ForceDDNSUpdate(database))
	anyUser("GET /ddns/status", handler.GetDDNSStatus(database))

	// Dashboard
	anyUser("GET /system/stats", func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		json.NewEncoder(w).Encode(worker.GetSystemStats())
	})
	anyUser("GET /system/alerts", systemAlerts(database))

	// Order: RateLimit -> CSRF -> Auth -> route
	protected := middleware.RateLimitMiddleware(middleware.CSRF(middleware.Auth(database, protectedAPI)))
	api := func(h http.Handler) http.Handler {
		return http.StripPrefix("/api/v1", middleware.JSONErrors(middleware.MaxBody(maxRequestBody, h)))
	}
	mux.Handle("/api/v1/login", api(middleware.LoginRateLimitMiddleware(publicAPI)))
	mux.Handle("/api/v1/", api(protected))

	return middleware.SecurityHeaders(middleware.RequestID(middleware.Logger(mux)))
}

const maxRequestBody = 1 << 20

// healthSync compares the peers in the database with the client files
func healthSync(database *sql.DB) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		rows, err := database.Query("SELECT name FROM peers")
		if err != nil {
			http.Error(w, "Failed to read peers", http.StatusInternalServerError)
			return
		}
		defer rows.Close()
		dbPeers := make(map[string]bool)
		for rows.Next() {
			var name string
			if rows.Scan(&name) == nil {
				dbPeers[name] = true
			}
		}

		files, _ := filepath.Glob(filepath.Join(config.Get().ClientsDir, "*.conf"))
		filePeers := make(map[string]bool)
		missingDB := []string{}
		for _, f := range files {
			name := strings.TrimSuffix(filepath.Base(f), ".conf")
			filePeers[name] = true
			if !dbPeers[name] {
				missingDB = append(missingDB, name)
			}
		}
		missingFiles := []string{}
		for name := range dbPeers {
			if !filePeers[name] {
				missingFiles = append(missingFiles, name)
			}
		}

		status := "OK"
		if len(missingFiles) > 0 || len(missingDB) > 0 {
			status = "DESYNC"
		}
		w.Header().Set("Content-Type", "application/json")
		json.NewEncoder(w).Encode(map[string]interface{}{
			"status":           status,
			"database_peers":   len(dbPeers),
			"filesystem_peers": len(filePeers),
			"missing_files":    missingFiles,
			"missing_database": missingDB,
			"timestamp":        time.Now().Unix(),
		})
	}
}

// systemAlerts returns actionable system warnings
func systemAlerts(database *sql.DB) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		alerts := []map[string]interface{}{}

		// 1. Stale handshake check (>5 minutes without handshake = potential issue)
		rows, err := database.Query("SELECT name, public_key FROM peers WHERE disabled = 0 OR disabled IS NULL")
		if err == nil {
			defer rows.Close()
			wgStats := handler.GetWireGuardStats()
			for rows.Next() {
				var name, pubKey string
				if rows.Scan(&name, &pubKey) == nil {
					if stats, ok := wgStats[pubKey]; ok {
						if stats.LastHandshake == "never" || stats.LastHandshake == "" {
							alerts = append(alerts, map[string]interface{}{
								"type":    "stale_handshake",
								"level":   "warning",
								"peer":    name,
								"message": "Peer has never established connection",
							})
						}
					}
				}
			}
		}

		// 2. Subnet capacity check (warn at 80%)
		var subnetCIDR string
		database.QueryRow("SELECT value FROM system_config WHERE key='subnet_cidr'").Scan(&subnetCIDR)
		if subnetCIDR == "" {
			subnetCIDR = "10.100.0.0/24"
		}
		var peerCount, maxPeers int
		database.QueryRow("SELECT COUNT(*) FROM peers").Scan(&peerCount)
		maxPeers = handler.CalculateMaxPeers(subnetCIDR)
		usagePercent := float64(peerCount) / float64(maxPeers) * 100
		if usagePercent >= 80 {
			level := "warning"
			if usagePercent >= 95 {
				level = "critical"
			}
			alerts = append(alerts, map[string]interface{}{
				"type":    "subnet_capacity",
				"level":   level,
				"message": fmt.Sprintf("Subnet at %.0f%% capacity (%d/%d peers)", usagePercent, peerCount, maxPeers),
			})
		}

		// 3. Disabled peers count (informational)
		var disabledCount int
		database.QueryRow("SELECT COUNT(*) FROM peers WHERE disabled = 1").Scan(&disabledCount)
		if disabledCount > 0 {
			alerts = append(alerts, map[string]interface{}{
				"type":    "disabled_peers",
				"level":   "info",
				"message": fmt.Sprintf("%d peer(s) are currently disabled", disabledCount),
			})
		}

		w.Header().Set("Content-Type", "application/json")
		json.NewEncoder(w).Encode(map[string]interface{}{
			"alerts":      alerts,
			"alert_count": len(alerts),
			"timestamp":   time.Now().Unix(),
		})
	}
}
