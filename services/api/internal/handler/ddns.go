package handler

import (
	"database/sql"
	"net/http"

	"github.com/SamNet-dev/wg-orchestrator/services/api/internal/worker"
)

// GetDDNSConfig returns the DDNS settings; the token itself is never sent back
func GetDDNSConfig(db *sql.DB) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		c, err := worker.LoadDDNS(db)
		if err != nil {
			fail(w, err)
			return
		}
		reply(w, http.StatusOK, map[string]any{"enabled": c.Enabled, "provider": c.Provider, "domain": c.Domain,
			"webhook_url": c.WebhookURL, "has_token": c.Token != ""})
	}
}

// UpdateDDNSConfig saves the settings; a blank token keeps the saved one
func UpdateDDNSConfig(db *sql.DB) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		var req struct {
			Enabled    bool   `json:"enabled"`
			Provider   string `json:"provider"`
			Domain     string `json:"domain"`
			Token      string `json:"token"`
			WebhookURL string `json:"webhook_url"`
			HasToken   bool   `json:"has_token"` // sent back by clients that post what they got
		}
		if !readBody(w, r, &req) {
			return
		}
		err := worker.SaveDDNS(db, worker.DDNSConfig{Enabled: req.Enabled, Provider: req.Provider, Domain: req.Domain,
			Token: req.Token, WebhookURL: req.WebhookURL})
		if err != nil {
			fail(w, err)
			return
		}
		logAction(db, r, "DDNS_SETTINGS", req.Domain, "Provider "+req.Provider)
		reply(w, http.StatusOK, map[string]string{"status": "saved"})
	}
}

// ForceDDNSUpdate publishes the current address and reports the real result
func ForceDDNSUpdate(db *sql.DB) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		if err := worker.ForceUpdate(db); err != nil {
			fail(w, err)
			return
		}
		reply(w, http.StatusOK, map[string]string{"status": "updated"})
	}
}

func GetDDNSStatus(db *sql.DB) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		s, err := worker.GetDDNSStatus(db)
		if err != nil {
			fail(w, err)
			return
		}
		reply(w, http.StatusOK, s)
	}
}
