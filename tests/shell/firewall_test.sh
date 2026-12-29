#!/bin/bash
# Firewall rules: nothing doubles, nothing is lost, SSH stays open in every path.
. "$(dirname "$0")/lib.sh"; load_samnet
. "$(dirname "$0")/fake_host.sh"
rules() { nft list chain inet samnet-ports input 2>/dev/null | sed 's/^[ \t]*//' | grep -E ' (accept|drop|reject)( |$)'; }
count() { rules | grep -cE "^$1( |\$)"; }
ipt_count() { iptables -S FORWARD | grep -c samnet-wg; }
once() { is "$1: no rule twice" "$(rules | sort | uniq -d)" ""; is "$1: forward rules" "$(ipt_count)" 2
         is "$1: nat" "$(nft list table ip samnet-nat | grep -c masquerade)" 2; }
base() { for r in 'iifname "lo" accept' 'ct state established,related accept' 'iifname "wg0" accept' 'iifname "docker0" accept' \
                  'meta l4proto icmp accept' 'meta l4proto ipv6-icmp accept' 'udp dport 51820 accept' 'tcp dport 2222 accept' 'tcp dport 22022 accept'; do
             yes_ "$1: $r" test "$(count "$r")" -ge 1; done; }

# sshd on 2222 and 22022, not on 22
mkdir -p /etc/ssh/sshd_config.d; echo "Port 2222" > /etc/ssh/sshd_config; echo "Port 22022" > /etc/ssh/sshd_config.d/x.conf
listen tcp 0.0.0.0 8080; listen tcp 127.0.0.1 5432; listen udp 0.0.0.0 5000; listen udp 0.0.0.0 41000; listen_as tailscaled udp 0.0.0.0 41641
fresh
is "ssh ports" "$(fw_ssh_ports | xargs)" "2222 22022"
is "SSH_CONNECTION" "$(SSH_CONNECTION='1.1.1.1 5 2.2.2.2 2200' bash -c '. /src/samnet.sh; fw_ssh_ports' | xargs)" "2200 2222 22022"
is "listeners" "$(fw_listeners | awk '{print $1 "/" $2}' | xargs)" "5000/udp 8080/tcp 41641/udp"
is "mode default" "$(get_firewall_mode)" samnet

# ── apply, up, down, repeated ──
for i in 1 2 3; do yes_ "apply $i" apply_firewall; done >/dev/null
once "3x apply"; base "3x apply"
is "in-use port kept" "$(count 'tcp dport 8080 accept')" 1; is "tailscale port kept" "$(count 'udp dport 41641 accept')" 1
is "local port not opened" "$(count 'tcp dport 5432 accept')" 0; is "client socket not opened" "$(count 'udp dport 41000 accept')" 0
is "forwarding on" "$(cat /proc/sys/net/ipv4/ip_forward)" 1
for i in 1 2 3; do "$FW_UP_SCRIPT" down; "$FW_UP_SCRIPT" up || bad "up $i"; done; once "3x down+up"
"$FW_UP_SCRIPT" up; "$FW_UP_SCRIPT" up; once "3x up"
"$FW_UP_SCRIPT" down; is "down: forward rules gone" "$(ipt_count)" 0; no_ "down: nat gone" nft list table ip samnet-nat 2>/dev/null
yes_ "down: ports table stays" nft list table inet samnet-ports >/dev/null; "$FW_UP_SCRIPT" up
is "file mode" "$(stat -c %a $FW_PORTS_FILE)" 600; is "script mode" "$(stat -c %a $FW_UP_SCRIPT)" 700
nft flush ruleset; iptables -F FORWARD; "$FW_UP_SCRIPT" up; once "after flush"; base "after flush"; is "own ports after flush" "$(count 'tcp dport 8080 accept')" 1

# ── add / remove ──
yes_ "add" add_firewall_port 9000 tcp 'Bob "x" $(id) server' >/dev/null
is "added" "$(count 'tcp dport 9000 accept')" 1; add_firewall_port 9000 >/dev/null; is "added once" "$(count 'tcp dport 9000 accept')" 1
yes_ "add udp" add_firewall_port 9000 udp web-ui >/dev/null
apply_firewall >/dev/null; is "label like a base rule survives" "$(count 'udp dport 9000 accept')" 1
yes_ "remove" remove_firewall_port 9000 >/dev/null; is "really closed" "$(count 'tcp dport 9000 accept')" 0
"$FW_UP_SCRIPT" down; "$FW_UP_SCRIPT" up; apply_firewall >/dev/null
is "closed after reload" "$(count 'tcp dport 9000 accept')" 0; is "udp untouched" "$(count 'udp dport 9000 accept')" 1
for p in 0 65536 08 010 abc '22;x' '' -5; do no_ "bad port '$p'" add_firewall_port "$p" >/dev/null 2>&1; no_ "bad remove '$p'" remove_firewall_port "$p" >/dev/null 2>&1; done
no_ "bad proto" add_firewall_port 90 icmp 2>/dev/null
no_ "ssh cannot be closed" remove_firewall_port 2222 2>/dev/null; no_ "vpn cannot be closed" remove_firewall_port 51820 udp 2>/dev/null
no_ "closing a closed port fails" remove_firewall_port 9999 >/dev/null
base "after refused removals"

# ── tables of older versions: doubled rules, no reset lines, base rules missing ──
nft delete table inet samnet-ports
printf 'table inet samnet-ports {\n chain input {\n  type filter hook input priority -10; policy drop;\n  ip protocol icmp accept\n  udp dport 51820 accept comment "wireguard-vpn"\n  tcp dport 22 accept comment "ssh"\n  tcp dport 7777 accept comment "game"\n  tcp dport { 81, 82 } accept\n  ip saddr 198.51.100.7 drop\n }\n}\n' > $FW_PORTS_FILE
nft -f $FW_PORTS_FILE; nft -f $FW_PORTS_FILE
apply_firewall >/dev/null; once "old table"; base "old table"
is "own port kept" "$(count 'tcp dport 7777 accept')" 1; is "set kept" "$(count 'tcp dport { 81, 82 } accept')" 1
is "old fixed 22 removed" "$(count 'tcp dport 22 accept')" 0
is "own drop before the ports" "$(rules | sed -n 3p)" "ip saddr 198.51.100.7 drop"
no_ "port inside a set is reported" remove_firewall_port 81 >/dev/null
remove_firewall_port 7777 >/dev/null; is "doubled port closed" "$(count 'tcp dport 7777 accept')" 0

# ── VPN and Web UI ports follow the settings ──
db_set_config listen_port 443; db_set_config web_ui_enabled true; db_set_config web_ui_port 8081; apply_firewall >/dev/null
is "new vpn port" "$(count 'udp dport 443 accept')" 1; is "old vpn port closed" "$(count 'udp dport 51820 accept')" 0
is "ui port" "$(count 'tcp dport 8081 accept')" 1; is "80 stays closed" "$(count 'tcp dport 80 accept')" 0
db_set_config web_ui_mode https; apply_firewall >/dev/null
is "https ports" "$(count 'tcp dport 80 accept')$(count 'tcp dport 443 accept')$(count 'tcp dport 8081 accept')" 110
db_set_config web_ui_mode lan; db_set_config web_ui_enabled false; db_set_config listen_port 51820; apply_firewall >/dev/null
is "ui port closed again" "$(count 'tcp dport 8081 accept')" 0

# ── a rule set that nft refuses changes nothing ──
before=$(rules); cp $FW_PORTS_FILE /tmp/f; fw_ports_commit <<< "nonsense here" 2>/dev/null; is "refused: rc" $? 1
is "refused: live" "$(rules)" "$before"; yes_ "refused: file" cmp -s $FW_PORTS_FILE /tmp/f

# ── presets ──
for p in minimal webserver webhoneypot development; do
    apply_firewall_preset $p <<< "yy" >/dev/null; base "preset $p"; is "preset $p: no doubles" "$(rules | sort | uniq -d)" ""
done
is "preset ports" "$(count 'tcp dport 3000 accept')$(count 'tcp dport 8080 accept')$(count 'tcp dport 80 accept')" 110
b=$(rules); apply_firewall_preset minimal <<< "nn" >/dev/null; is "declined preset" "$(rules)" "$b"
grep -q "listener listens on 8080/tcp and can no longer" <(apply_firewall_preset minimal <<< "nn") && ok || bad "preset names the closed program: $(apply_firewall_preset minimal <<< nn)"

# ── modes ──
db_set_config firewall_mode external; apply_firewall >/dev/null
no_ "external: no ports table" nft list table inet samnet-ports 2>/dev/null; no_ "external: no file" test -e $FW_PORTS_FILE
"$FW_UP_SCRIPT" down; "$FW_UP_SCRIPT" up; no_ "external: stays away" nft list table inet samnet-ports 2>/dev/null; once external 
no_ "external: add refused" add_firewall_port 99 2>/dev/null
db_set_config firewall_mode none; apply_firewall >/dev/null; is "none: nothing filters" "$(nft list ruleset | grep -c 'hook input')" 0

# ── what counts as a firewall ──
db_set_config firewall_mode ""
is "nothing" "$(fw_detect_external)" ""
iptables -N DOCKER-USER; iptables -P FORWARD DROP; is "docker is no firewall" "$(fw_detect_external)" ""; iptables -P FORWARD ACCEPT
nft -f - <<N
table inet f2b-table {
    chain f2b-chain {
        type filter hook input priority filter - 1; policy accept;
        tcp dport 22 ip saddr 203.0.113.5 reject
    }
}
N
iptables -N f2b-sshd; iptables -A INPUT -p tcp --dport 22 -j f2b-sshd; iptables -N ts-input; iptables -A INPUT -j ts-input
is "fail2ban and tailscale are no firewall" "$(fw_detect_external)" ""
f2b=$(nft list table inet f2b-table); apply_firewall >/dev/null; is "fail2ban table untouched" "$(nft list table inet f2b-table)" "$f2b"
is "fail2ban jump untouched" "$(iptables -S INPUT | grep -c f2b-sshd)" 1
iptables -A INPUT -p tcp --dport 80 -j ACCEPT; is "iptables rules" "$(fw_detect_external)" iptables; iptables -F INPUT
iptables -P INPUT DROP; is "iptables policy" "$(fw_detect_external)" iptables; iptables -P INPUT ACCEPT; iptables -F; nft delete table ip filter
nft -f - <<N
table inet mine {
    chain in {
        type filter hook input priority 0; policy accept;
        tcp dport 25 drop
    }
}
N
rm -f $FW_PORTS_FILE; nft delete table inet samnet-ports 2>/dev/null
is "own nft rules" "$(fw_detect_external)" nftables; is "-> external" "$(get_firewall_mode)" external
mine=$(nft list table inet mine); apply_firewall >/dev/null; "$FW_UP_SCRIPT" down; is "own table untouched" "$(nft list table inet mine)" "$mine"; nft delete table inet mine
stub ufw 'case "$1" in status) echo "Status: active" ;; *) echo "$*" >> /tmp/ufw ;; esac'
is "ufw" "$(get_firewall_mode)" external; apply_firewall >/dev/null; is "ufw rule" "$(cat /tmp/ufw)" "allow 51820/udp comment samnet-wg"; rm /usr/local/bin/ufw
stub firewall-cmd 'echo "$*" >> /tmp/fwd'; is "firewalld" "$(fw_detect_external)" firewalld; apply_firewall >/dev/null
yes_ "firewalld port" grep -q -- '--permanent --add-port=51820/udp' /tmp/fwd; yes_ "firewalld zone" grep -q -- '--permanent --zone=trusted --change-interface=wg0' /tmp/fwd; rm /usr/local/bin/firewall-cmd

# ── leftovers of older versions ──
fresh; db_set_config firewall_mode external
nft add table inet samnet-filter; nft add table ip6 samnet-nat6
iptables -I FORWARD -i wg0 -o eth0 -j ACCEPT -m comment --comment samnet-wg; iptables -I FORWARD -i eth0 -o wg0 -m state --state ESTABLISHED,RELATED -j ACCEPT -m comment --comment samnet-wg
iptables -t nat -A POSTROUTING -s 10.0.0.0/8 -o eth0 -j MASQUERADE -m comment --comment samnet-wg
printf '#!/usr/sbin/nft -f\nflush ruleset\ntable inet keep {\n\tchain input {\n\t\ttype filter hook input priority 0;\n\t}\n}\n\n# SamNet-WG VPN rules (added by samnet installer)\ninclude "/etc/samnet/samnet.nft"\n' > /etc/nftables.conf
: > /tmp/systemctl; apply_firewall >/dev/null
is "old tables gone" "$(nft list tables | grep -cE 'samnet-(filter|nat6)')" 0; is "old iptables rules replaced" "$(ipt_count)/$(iptables -t nat -S | grep -c samnet-wg)" 2/0
is "include removed" "$(grep -c -i samnet /etc/nftables.conf)" 0; yes_ "user's nftables.conf kept" grep -q 'table inet keep' /etc/nftables.conf
yes_ "stock nftables.service off again" grep -q "disable nftables" /tmp/systemctl
printf 'table inet x {\n chain input {\n  type filter hook input priority 0;\n  tcp dport 1 drop\n }\n}\ninclude "/etc/samnet/samnet.nft"\n' > /etc/nftables.conf; : > /tmp/systemctl; apply_firewall >/dev/null
no_ "real nftables.conf keeps its service" grep -q "disable nftables" /tmp/systemctl

# ── subnet changed by the API: sync refreshes NAT ──
db_set_config subnet_cidr 10.77.0.0/22; write_wg_conf; touch /etc/wireguard/.reload_trigger; "$FW_UP_SCRIPT" sync || bad sync
yes_ "nat follows the subnet" grep -q '10.77.0.0/22' <(nft list table ip samnet-nat); no_ "trigger removed" test -e /etc/wireguard/.reload_trigger
finish
