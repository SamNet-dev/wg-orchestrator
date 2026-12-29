package wgconf

import (
	"net"
	"strings"
)

// split cuts a wg config into sections ("[X]" line up to the next one). Joined together
// the sections are byte-identical to the input.
func split(content string) []string {
	sections := []string{""}
	for _, line := range strings.SplitAfter(content, "\n") {
		if strings.HasPrefix(strings.TrimSpace(line), "[") {
			sections = append(sections, "")
		}
		sections[len(sections)-1] += line
	}
	return sections
}

func isPeer(section string) bool {
	head, _, _ := strings.Cut(section, "\n")
	return strings.EqualFold(strings.TrimSpace(head), "[Peer]")
}

// values returns every value of key in a section, without comments.
func values(section, key string) []string {
	var out []string
	for _, line := range strings.Split(section, "\n") {
		line, _, _ = strings.Cut(line, "#")
		k, v, ok := strings.Cut(line, "=")
		if ok && strings.EqualFold(strings.TrimSpace(k), key) {
			out = append(out, strings.TrimSpace(v))
		}
	}
	return out
}

func value(section, key string) string {
	if v := values(section, key); len(v) > 0 {
		return v[0]
	}
	return ""
}

func hasKey(section, pub string) bool {
	return pub != "" && isPeer(section) && value(section, "PublicKey") == pub
}

// StandardBlock is the wg0.conf entry SamNet writes for a peer.
func StandardBlock(name, pub, ip string) string {
	return "[Peer]\n# " + name + "\nPublicKey = " + pub + "\nAllowedIPs = " + ip + "/32\n"
}

// Block returns the peer's section, or "" if it is not in the config.
func Block(content, pub string) string {
	for _, s := range split(content) {
		if hasKey(s, pub) {
			return s
		}
	}
	return ""
}

// RemoveBlock drops the peer with exactly this key.
func RemoveBlock(content, pub string) string {
	var out strings.Builder
	for _, s := range split(content) {
		if hasKey(s, pub) {
			s = nextComment(s)
		}
		out.WriteString(s)
	}
	return out.String()
}

// nextComment returns comment lines at the end of a section that follow a blank line:
// they describe the next, hand-made block and must survive.
func nextComment(section string) string {
	lines := strings.SplitAfter(section, "\n")
	i := len(lines)
	for i > 0 && (strings.TrimSpace(lines[i-1]) == "" || strings.HasPrefix(strings.TrimSpace(lines[i-1]), "#")) {
		i--
	}
	for i < len(lines) && strings.TrimSpace(lines[i]) != "" { // still attached to this block
		i++
	}
	tail := strings.Join(lines[i:], "")
	if !strings.Contains(tail, "#") {
		return ""
	}
	return strings.TrimLeft(tail, "\r\n")
}

// AddBlock appends a peer section unless its key is already there.
func AddBlock(content, block string) string {
	if Block(content, value(block, "PublicKey")) != "" {
		return content
	}
	if content != "" && !strings.HasSuffix(content, "\n") {
		content += "\n"
	}
	if content != "" && !strings.HasSuffix(content, "\n\n") {
		content += "\n"
	}
	return content + strings.TrimRight(block, "\r\n") + "\n"
}

// RenameBlock changes the "# name" comment of the peer with this key.
func RenameBlock(content, pub, name string) string {
	var out strings.Builder
	for _, s := range split(content) {
		if hasKey(s, pub) {
			lines := strings.SplitAfter(s, "\n")
			at := -1
			for i := 1; i < len(lines) && strings.TrimSpace(lines[i]) != ""; i++ {
				if strings.HasPrefix(strings.TrimSpace(lines[i]), "#") {
					at = i
					break
				}
			}
			if at > 0 {
				lines[at] = "# " + name + "\n"
			} else {
				lines[0] = strings.TrimRight(lines[0], "\r\n") + "\n# " + name + "\n"
			}
			s = strings.Join(lines, "")
		}
		out.WriteString(s)
	}
	return out.String()
}

// setLine sets key in the [Interface] section, adding the line when it is missing.
func setLine(content, key, val string) string {
	return setSectionLine(content, "[Interface]", key, val)
}

// setSectionLine is setLine for the first section with this header.
func setSectionLine(content, header, key, val string) string {
	sections := split(content)
	for i, s := range sections {
		head, _, _ := strings.Cut(s, "\n")
		if !strings.EqualFold(strings.TrimSpace(head), header) {
			continue
		}
		lines := strings.SplitAfter(s, "\n")
		out, last, done := []string{}, 0, false
		for _, l := range lines {
			k, _, ok := strings.Cut(l, "=")
			if ok && strings.EqualFold(strings.TrimSpace(k), key) {
				if done {
					continue
				}
				l, done = key+" = "+val+"\n", true
			}
			out = append(out, l)
			if strings.TrimSpace(l) != "" {
				last = len(out)
			}
		}
		if !done {
			if !strings.HasSuffix(out[last-1], "\n") {
				out[last-1] += "\n"
			}
			out = append(out[:last], append([]string{key + " = " + val + "\n"}, out[last:]...)...)
		}
		sections[i] = strings.Join(out, "")
		break
	}
	return strings.Join(sections, "")
}

type confPeer struct {
	name, pub string
	ips       []string // AllowedIPs entries
}

func confPeers(content string) []confPeer {
	var out []confPeer
	for _, s := range split(content) {
		pub := value(s, "PublicKey")
		if !isPeer(s) || pub == "" {
			continue
		}
		p := confPeer{pub: pub}
		for _, v := range values(s, "AllowedIPs") {
			for _, ip := range strings.Split(v, ",") {
				p.ips = append(p.ips, strings.TrimSpace(ip))
			}
		}
		for _, l := range strings.Split(s, "\n")[1:] {
			l = strings.TrimSpace(l)
			if l == "" {
				break
			}
			if strings.HasPrefix(l, "#") {
				p.name = strings.TrimSpace(strings.TrimLeft(l, "# "))
				break
			}
		}
		out = append(out, p)
	}
	return out
}

// serverNet returns the server's IPv4 address and network from the Address line.
func serverNet(content string) (net.IP, *net.IPNet) {
	for _, s := range split(content) {
		for _, v := range values(s, "Address") {
			for _, a := range strings.Split(v, ",") {
				if ip, n, err := net.ParseCIDR(strings.TrimSpace(a)); err == nil && ip.To4() != nil {
					return ip.To4(), n
				}
			}
		}
	}
	return nil, nil
}
