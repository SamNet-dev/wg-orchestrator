package handler

import (
	"database/sql"
	"fmt"
	"net/http"

	"github.com/skip2/go-qrcode"
)

// GetPeerQR returns the same config as the download, as a QR image
func GetPeerQR(db *sql.DB) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		id, ok := peerID(w, r.URL.Query().Get("id"))
		if !ok {
			return
		}
		name, config, err := peerConfig(db, id)
		if err != nil {
			fail(w, err)
			return
		}
		png, err := qrcode.Encode(config, qrcode.Medium, 512)
		if err != nil {
			fail(w, err)
			return
		}
		w.Header().Set("Content-Type", "image/png")
		w.Header().Set("Cache-Control", "no-store")
		w.Header().Set("Content-Disposition", fmt.Sprintf("inline; filename=%q", name+".png"))
		w.Write(png)
	}
}
