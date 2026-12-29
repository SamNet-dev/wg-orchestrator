package handler

import (
	"database/sql"
	"net"
	"net/http"

	"github.com/SamNet-dev/wg-orchestrator/services/api/internal/middleware"
	"github.com/SamNet-dev/wg-orchestrator/services/api/internal/wgconf"
)

// SubnetPreset represents a predefined subnet option
type SubnetPreset struct {
	ID          string `json:"id"`
	Name        string `json:"name"`
	CIDR        string `json:"cidr"`
	MaxPeers    int    `json:"max_peers"`
	Description string `json:"description"`
	Category    string `json:"category"`
}

// SubnetConfig represents the current subnet configuration
type SubnetConfig struct {
	Subnet         string `json:"subnet"`
	CurrentCIDR    string `json:"current_cidr"`
	CurrentPreset  string `json:"current_preset,omitempty"`
	MaxPeers       int    `json:"max_peers"`
	UsedPeers      int    `json:"used_peers"`
	AvailablePeers int    `json:"available_peers"`
	GatewayIP      string `json:"gateway_ip"`
	ServerIP       string `json:"server_ip"`
	FirstPeerIP    string `json:"first_peer_ip"`
	LastPeerIP     string `json:"last_peer_ip"`
}

// SubnetHelp provides explanations for subnet selection
var SubnetHelp = map[string]string{
	"overview": `WireGuard uses private IP addresses to create a secure virtual network. 
You need to choose a subnet (IP range) that doesn't conflict with your existing network.

Common private IP ranges:
• 10.0.0.0/8      - Class A (10.x.x.x) - 16 million addresses
• 172.16.0.0/12   - Class B (172.16-31.x.x) - 1 million addresses  
• 192.168.0.0/16  - Class C (192.168.x.x) - 65,000 addresses`,

	"sizing": `Choose a size based on how many devices you'll connect:

/28 = 14 devices   → Home lab, personal use
/25 = 126 devices  → Small business
/24 = 254 devices  → Medium organization (most common)
/22 = 1,022 devices → Large enterprise
/20 = 4,094 devices → Service provider`,

	"conflicts": `IMPORTANT: Avoid subnets that conflict with:
• Your home/office LAN (commonly 192.168.1.0/24 or 192.168.0.0/24)
• Docker default (172.17.0.0/16)
• Cloud provider VPCs (often 10.0.0.0/8 ranges)

We provide 5 different IP pools to avoid conflicts.`,

	"pools": `IP POOLS EXPLAINED:

• Pool A (10.100.x.x) - Default, works for most setups
• Pool B (10.200.x.x) - Alternative if 10.100 conflicts
• Pool C (10.50.x.x)  - Lower range, avoids common VPCs
• Pool D (172.30.x.x) - Class B, good for Docker environments
• Pool E (192.168.100.x) - Class C, familiar format`,
}

var SubnetPresetsBySize = []SubnetPreset{
	{
		ID:          "small",
		Name:        "Small Office",
		CIDR:        "10.100.0.0/28",
		MaxPeers:    14,
		Description: "Home lab or small team (up to 14 devices)",
		Category:    "size",
	},
	{
		ID:          "medium",
		Name:        "Medium Team",
		CIDR:        "10.100.0.0/25",
		MaxPeers:    126,
		Description: "Small business (up to 126 devices)",
		Category:    "size",
	},
	{
		ID:          "large",
		Name:        "Large Organization",
		CIDR:        "10.100.0.0/24",
		MaxPeers:    254,
		Description: "Standard deployment (up to 254 devices) [DEFAULT]",
		Category:    "size",
	},
	{
		ID:          "enterprise",
		Name:        "Enterprise",
		CIDR:        "10.100.0.0/22",
		MaxPeers:    1022,
		Description: "Large enterprise (up to 1,022 devices)",
		Category:    "size",
	},
	{
		ID:          "huge",
		Name:        "Huge",
		CIDR:        "10.100.0.0/19",
		MaxPeers:    8190,
		Description: "Multi-site (up to 8,190 devices)",
		Category:    "size",
	},
	{
		ID:          "massive",
		Name:        "Massive",
		CIDR:        "10.100.0.0/18",
		MaxPeers:    16382,
		Description: "Campus (up to 16,382 devices)",
		Category:    "size",
	},
	{
		ID:          "colossal",
		Name:        "Colossal",
		CIDR:        "10.100.0.0/17",
		MaxPeers:    32766,
		Description: "Regional (up to 32,766 devices)",
		Category:    "size",
	},
	{
		ID:          "carrier",
		Name:        "Service Provider",
		CIDR:        "10.100.0.0/20",
		MaxPeers:    4094,
		Description: "ISP/Carrier-grade (up to 4,094 devices)",
		Category:    "size",
	},
}

var IPPoolPresets = []SubnetPreset{
	{
		ID:          "pool_a",
		Name:        "Pool A - Standard",
		CIDR:        "10.100.0.0/24",
		MaxPeers:    254,
		Description: "10.100.0.x - Default range, works for most networks",
		Category:    "pool",
	},
	{
		ID:          "pool_b",
		Name:        "Pool B - Alternate",
		CIDR:        "10.200.0.0/24",
		MaxPeers:    254,
		Description: "10.200.0.x - Use if 10.100 conflicts with your network",
		Category:    "pool",
	},
	{
		ID:          "pool_c",
		Name:        "Pool C - Low Range",
		CIDR:        "10.50.0.0/24",
		MaxPeers:    254,
		Description: "10.50.0.x - Lower range, avoids common cloud VPCs",
		Category:    "pool",
	},
	{
		ID:          "pool_d",
		Name:        "Pool D - Docker-Safe",
		CIDR:        "172.30.0.0/24",
		MaxPeers:    254,
		Description: "172.30.0.x - Class B range, avoids Docker default",
		Category:    "pool",
	},
	{
		ID:          "pool_e",
		Name:        "Pool E - Classic",
		CIDR:        "192.168.100.0/24",
		MaxPeers:    254,
		Description: "192.168.100.x - Familiar format, easy to remember",
		Category:    "pool",
	},
	{
		ID:          "pool_f",
		Name:        "Pool F - Specific",
		CIDR:        "10.7.0.0/24",
		MaxPeers:    254,
		Description: "10.7.0.x - User requested range",
		Category:    "pool",
	},
}

// Combine all presets for legacy compatibility
var SubnetPresets = append(SubnetPresetsBySize, IPPoolPresets...)

// Standard CIDR options for advanced users
var StandardCIDROptions = []string{"/20", "/21", "/22", "/23", "/24", "/25", "/26", "/27", "/28"}

// GetSubnetPresets returns available subnet presets with help
func GetSubnetPresets(db *sql.DB) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		reply(w, http.StatusOK, map[string]any{
			"size_presets":   SubnetPresetsBySize,
			"pool_presets":   IPPoolPresets,
			"standard_cidrs": StandardCIDROptions,
			"custom_allowed": true,
			"custom_pattern": "^(10|172\\.(1[6-9]|2[0-9]|3[01])|192\\.168)\\.[0-9]+\\.[0-9]+/[0-9]+$",
			"help":           SubnetHelp,
		})
	}
}

// GetCurrentSubnet returns the current subnet configuration
func GetCurrentSubnet(db *sql.DB) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		cfg, err := currentSubnet(db)
		if err != nil {
			fail(w, err)
			return
		}
		reply(w, http.StatusOK, cfg)
	}
}

func currentSubnet(db *sql.DB) (SubnetConfig, error) {
	subnet := wgconf.Subnet(db)
	cidr := subnet.String()
	preset := "custom"
	for _, p := range SubnetPresets {
		if p.CIDR == cidr {
			preset = p.ID
			break
		}
	}
	var used int
	if err := db.QueryRow("SELECT COUNT(*) FROM peers").Scan(&used); err != nil {
		return SubnetConfig{}, err
	}
	server, first, last := wgconf.SubnetHosts(subnet)
	size := CalculateMaxPeers(cidr)
	return SubnetConfig{
		Subnet:         cidr,
		CurrentCIDR:    cidr,
		CurrentPreset:  preset,
		MaxPeers:       size,
		UsedPeers:      used,
		AvailablePeers: max(0, size-used-1), // the server uses one address
		GatewayIP:      server,
		ServerIP:       server,
		FirstPeerIP:    first,
		LastPeerIP:     last,
	}, nil
}

// ConfigureSubnet changes the VPN subnet (admin only)
func ConfigureSubnet(db *sql.DB) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		if middleware.GetUserRole(r) != "admin" {
			fail(w, &wgconf.Error{Status: http.StatusForbidden, Msg: "Admin access required."})
			return
		}
		var req struct {
			Preset     string `json:"preset"`
			CustomCIDR string `json:"custom_cidr"`
			Subnet     string `json:"subnet"` // same as custom_cidr
		}
		if !readBody(w, r, &req) {
			return
		}
		cidr := req.CustomCIDR
		if cidr == "" {
			cidr = req.Subnet
		}
		if cidr == "" {
			for _, p := range SubnetPresets {
				if p.ID == req.Preset {
					cidr = p.CIDR
				}
			}
		}
		if cidr == "" {
			badRequest(w, "Choose a preset or enter a subnet like 10.100.0.0/24.")
			return
		}
		if err := wgconf.ChangeSubnet(db, cidr); err != nil {
			fail(w, err)
			return
		}
		logAction(db, r, "CONFIGURE_SUBNET", "system", "Subnet "+cidr)
		cfg, err := currentSubnet(db)
		if err != nil {
			fail(w, err)
			return
		}
		reply(w, http.StatusOK, cfg)
	}
}

// CalculateMaxPeers returns the number of usable addresses, the server's included
func CalculateMaxPeers(cidr string) int {
	_, ipNet, err := net.ParseCIDR(cidr)
	if err != nil {
		return 254 // Default /24
	}
	ones, bits := ipNet.Mask.Size()
	return max(1, 1<<(bits-ones)-2)
}

// SubnetStats returns subnet usage statistics
func SubnetStats(db *sql.DB) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		c, err := currentSubnet(db)
		if err != nil {
			fail(w, err)
			return
		}
		usage := float64(c.UsedPeers) / float64(max(1, c.MaxPeers-1)) * 100
		reply(w, http.StatusOK, map[string]any{
			"subnet":          c.CurrentCIDR,
			"current_cidr":    c.CurrentCIDR,
			"preset":          c.CurrentPreset,
			"total_capacity":  c.MaxPeers,
			"used":            c.UsedPeers,
			"available":       c.AvailablePeers,
			"usage_percent":   usage,
			"near_exhaustion": usage > 80,
			"exhausted":       c.AvailablePeers == 0,
		})
	}
}
