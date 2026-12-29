package wgconf

import (
	"database/sql"
	"encoding/binary"
	"fmt"
	"log/slog"
	"net"
	"os"
	"slices"
	"strconv"
	"strings"
)

const defaultSubnet = "10.100.0.0/24"

func ip2int(ip net.IP) uint32 { return binary.BigEndian.Uint32(ip.To4()) }

func int2ip(n uint32) net.IP {
	ip := make(net.IP, 4)
	binary.BigEndian.PutUint32(ip, n)
	return ip
}

// Subnet returns the VPN network. wg0.conf wins over the DB: it is what runs.
func Subnet(db *sql.DB) *net.IPNet {
	content, _ := os.ReadFile(confPath())
	if _, n := serverNet(string(content)); n != nil {
		return n
	}
	if _, n, err := net.ParseCIDR(GetConfig(db, "subnet_cidr")); err == nil && n.IP.To4() != nil {
		return n
	}
	_, n, _ := net.ParseCIDR(defaultSubnet)
	return n
}

// hostRange returns the first (the server's) and last usable address.
func hostRange(n *net.IPNet) (first, last uint32) {
	ones, bits := n.Mask.Size()
	base := ip2int(n.IP)
	return base + 1, base + 1<<(bits-ones) - 2
}

// SubnetHosts returns the server address and the range left for peers.
func SubnetHosts(n *net.IPNet) (server, firstPeer, lastPeer string) {
	first, last := hostRange(n)
	return int2ip(first).String(), int2ip(first + 1).String(), int2ip(last).String()
}

// allocateIP returns the requested address, or the first free one. Needs the lock.
func allocateIP(db *sql.DB, requested string) (string, error) {
	b, err := os.ReadFile(confPath())
	if err != nil {
		return "", err
	}
	content := string(b)
	subnet := Subnet(db)
	first, last := hostRange(subnet)
	used := map[uint32]bool{first: true}
	use := func(s string) {
		s, _, _ = strings.Cut(strings.TrimSpace(s), "/")
		if ip := net.ParseIP(s).To4(); ip != nil {
			used[ip2int(ip)] = true
		}
	}
	if ip, _ := serverNet(content); ip != nil {
		used[ip2int(ip)] = true
	}
	for _, p := range confPeers(content) {
		for _, ip := range p.ips {
			use(ip)
		}
	}
	peers, err := ListPeers(db)
	if err != nil {
		return "", err
	}
	for _, p := range peers {
		use(p.IP)
	}
	for _, f := range readClientFiles() {
		use(f.ip)
	}

	if requested = strings.TrimSpace(requested); requested != "" {
		ip := net.ParseIP(requested).To4()
		if n, err := strconv.Atoi(requested); err == nil && n > 0 && n < 255 {
			ip = int2ip(ip2int(subnet.IP) + uint32(n))
		}
		switch {
		case ip == nil:
			return "", &Error{400, "'" + requested + "' is not an IPv4 address."}
		case !subnet.Contains(ip) || ip2int(ip) < first || ip2int(ip) > last:
			return "", &Error{409, fmt.Sprintf("%s is not a usable address in %s.", ip, subnet)}
		case used[ip2int(ip)]:
			return "", &Error{409, ip.String() + " is already in use."}
		}
		return ip.String(), nil
	}
	for n := first; n <= last; n++ {
		if !used[n] {
			return int2ip(n).String(), nil
		}
	}
	return "", &Error{409, "No free addresses left in " + subnet.String() + "."}
}

// ParseSubnet accepts a private IPv4 network from /16 to /30.
func ParseSubnet(cidr string) (*net.IPNet, error) {
	ip, n, err := net.ParseCIDR(strings.TrimSpace(cidr))
	if err != nil || ip.To4() == nil {
		return nil, &Error{400, "Subnet must be an IPv4 network like 10.100.0.0/24."}
	}
	ones, _ := n.Mask.Size()
	if ones < 16 || ones > 30 {
		return nil, &Error{400, "Subnet size must be from /16 to /30."}
	}
	if !n.IP.IsPrivate() {
		return nil, &Error{400, "Subnet must be a private range (10.x, 172.16-31.x or 192.168.x)."}
	}
	return n, nil
}

// ChangeSubnet moves the server to a new network. Peers keep their address, so all of them
// must fit in the new one.
func ChangeSubnet(db *sql.DB, cidr string) error {
	target, err := ParseSubnet(cidr)
	if err != nil {
		return err
	}
	unlock, err := Lock()
	if err != nil {
		return err
	}
	defer unlock()
	b, err := os.ReadFile(confPath())
	if err != nil {
		return err
	}
	content := string(b)
	oldIP, oldNet := serverNet(content)
	if oldNet == nil {
		return &Error{409, "wg0.conf has no IPv4 Address line, so the subnet cannot be changed here."}
	}
	first, last := hostRange(target)
	newAddr := (&net.IPNet{IP: int2ip(first), Mask: target.Mask}).String()
	ones, _ := oldNet.Mask.Size()
	oldAddr := fmt.Sprintf("%s/%d", oldIP, ones)
	if newAddr == oldAddr {
		return SetConfig(db, "subnet_cidr", target.String())
	}

	peers, err := ListPeers(db)
	if err != nil {
		return err
	}
	var outside []string
	for _, p := range peers {
		ip := net.ParseIP(p.IP).To4()
		if ip == nil || !target.Contains(ip) || ip2int(ip) <= first || ip2int(ip) > last {
			outside = append(outside, p.Name)
		}
	}
	if len(outside) > 0 {
		list := strings.Join(outside, ", ")
		if len(outside) > 5 {
			list = strings.Join(outside[:5], ", ") + fmt.Sprintf(" and %d more", len(outside)-5)
		}
		return &Error{409, fmt.Sprintf("%d peer(s) have an address that does not fit in %s: %s. Delete them first, or choose a network that contains them.", len(outside), target, list)}
	}

	// Change the interface first: if that is not possible from here, nothing is saved.
	if _, err := run("", "ip", "address", "add", newAddr, "dev", iface); err != nil {
		slog.Warn("Subnet change refused", "error", err)
		return &Error{409, "The subnet cannot be changed from here because wg0 is down or not reachable. Start WireGuard and try again."}
	}
	err = update(db, stmt("INSERT OR REPLACE INTO system_config (key, value) VALUES ('subnet_cidr', ?)", target.String()),
		func(c string) string { return strings.Replace(c, oldAddr, newAddr, 1) })
	drop := oldAddr
	if err != nil {
		drop = newAddr
	} else {
		updateVPNRoutes(peers, target.String())
	}
	if _, rerr := run("", "ip", "address", "del", drop, "dev", iface); rerr != nil {
		slog.Warn("Could not remove an address from wg0", "address", drop, "error", rerr)
	}
	return err
}

// updateVPNRoutes rewrites the client files that name the VPN subnet.
func updateVPNRoutes(peers []Peer, subnet string) {
	for _, p := range peers {
		if !slices.Contains(strings.Split(p.Routes, ","), routeVPN) {
			continue
		}
		b, err := os.ReadFile(clientPath(p.Name))
		if err == nil {
			err = writeAtomic(clientPath(p.Name), setSectionLine(string(b), "[Peer]", "AllowedIPs", clientRoutes(p.Routes, subnet)))
		}
		if err != nil {
			slog.Error("Could not update a client file", "peer", p.Name, "error", err)
		}
	}
}
