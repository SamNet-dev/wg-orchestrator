package handler

import (
	"database/sql"
	"net/http"

	"github.com/SamNet-dev/wg-orchestrator/services/api/internal/wgconf"
)

// GetGlobalSettings returns the MTU and DNS that client configs use
func GetGlobalSettings(db *sql.DB) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		mtu, dns := wgconf.GetConfig(db, "mtu"), wgconf.GetConfig(db, "dns_server")
		if mtu == "" {
			mtu = wgconf.DefaultMTU
		}
		if dns == "" {
			dns = wgconf.DefaultDNS
		}
		reply(w, http.StatusOK, map[string]string{"mtu": mtu, "dns_server": dns})
	}
}

// UpdateGlobalSettings saves MTU and/or DNS and updates every client file
func UpdateGlobalSettings(db *sql.DB) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		var req struct {
			MTU       string `json:"mtu"`
			DNSServer string `json:"dns_server"`
		}
		if !readBody(w, r, &req) {
			return
		}
		if err := wgconf.SetGlobal(db, req.MTU, req.DNSServer); err != nil {
			fail(w, err)
			return
		}
		logAction(db, r, "CLIENT_SETTINGS", "system", "MTU "+req.MTU+", DNS "+req.DNSServer)
		reply(w, http.StatusOK, map[string]string{"status": "updated"})
	}
}
