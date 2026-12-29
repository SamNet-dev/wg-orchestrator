#!/bin/bash
# The install wizard and the firewall screens, driven like a user does (expect).
. "$(dirname "$0")/lib.sh"; load_samnet
. "$(dirname "$0")/fake_host.sh"
mkdir -p /etc/ssh; echo "Port 2222" > /etc/ssh/sshd_config
cat > /tmp/run.sh <<'R'
. /src/tests/shell/lib.sh; load_samnet; . /src/tests/shell/fake_host.sh
mkdir -p /tmp/project; [[ -d /tmp/project/services ]] || cp -r /src/services /tmp/project/; DIR=/tmp/project
detect_public_ip() { echo 203.0.113.9; }
declare -F install_self >/dev/null || install_self() { mkdir -p "$INSTALL_DIR"; cp /src/samnet.sh "$INSTALL_DIR/samnet.sh"; }
export TERM=xterm; stty -echo; "$@"; echo "RC=$?"
R
# drive COMMAND "wait text|keys" ...
drive() {
    local cmd="$1" s; shift
    { echo 'fconfigure stdout -buffering none; log_user 1; set timeout 8; set stty_init "rows 60 columns 120"'; echo "spawn bash /tmp/run.sh $cmd"
      for s in "$@"; do printf 'expect -ex {%s} {} timeout { puts "TIMEOUT waiting for: %s"; exit 1 } eof { puts "EOF waiting for: %s"; exit 1 }\n' "${s%|*}" "${s%|*}" "${s%|*}"; [[ -z "${s##*|}" ]] || printf 'sleep 0.15; send -- "%s"\n' "${s##*|}"; done
      echo 'expect eof'; } > /tmp/x.exp
    if expect /tmp/x.exp > /tmp/tty 2>&1; then ok; else bad "$cmd: $(grep -aE 'TIMEOUT|EOF' /tmp/tty)"; sed 's/\x1b\[[0-9;?]*[A-Za-z]//g' /tmp/tty | tail -30; fi
}
seen() { if sed 's/\x1b\[[0-9;?]*[A-Za-z]//g' /tmp/tty | grep -aqF -- "$1"; then ok; else bad "not on screen: $1"; fi; }
live() { nft list ruleset; iptables -S; ip -o addr; ls -R /etc/wireguard /etc/samnet /var/lib/samnet-wg /opt/samnet /etc/cron.d /etc/systemd/system 2>&1; }
open_() { nft list ruleset | grep -q "$1 accept"; }
I='run_i'; echo 'run_i() { INTERACTIVE=true; do_install; }' | cat - /tmp/run.sh > /tmp/r2 && mv /tmp/r2 /tmp/run.sh

# ── walk through everything, with mistakes, then stop: nothing changed ──
clean_host; listen tcp 0.0.0.0 3306; listen_as apache2 tcp 0.0.0.0 80; ip link add wgx type wireguard; wg set wgx listen-port 41194; ip link set wgx up; b=$(live)
drive $I "Address or domain|vpn_x\r" "not an IPv4 address|x" "Address or domain|vpn.example.com\r" \
    "UDP port|70000\r" "from 1 to 65535|x" "UDP port|41194\r" "used by the WireGuard interface wgx|x" "UDP port|b\r" "Address or domain|\r" "UDP port|5555\r" \
    "Number or subnet|999\r" "Enter a number from the list|8.8.8.0/24\r" "Use a private subnet|10.30.0.77/24\r" \
    "Web UI|2\r" "Port 80 is used by apache2|22x\r" "from 1 to 65535|x" "Web UI|2\r" "Web UI port|2222\r" "is used by SSH|x" "Web UI|2\r" "Web UI port|\r" \
    "No Firewall|z" "No Firewall|1" "Keep these ports open?|n" "Nothing was changed so far|" "will be closed:|x"
seen "5555/udp"; seen "10.30.0.0/24"; seen "yes, port 8080"; seen "SSH stays open: port 2222"; seen "3306/tcp (listener)"; seen "Installation cancelled"
is "nothing changed" "$(diff <(echo "$b") <(live))" ""; no_ "no database" test -e $DB_PATH
drive $I "Address or domain|q\r"; is "quit" "$(diff <(echo "$b") <(live))" ""

# ── apply: SSH open, declined port closed; no choice is made by waiting ──
drive $I "Address or domain|\r" "UDP port|5555\r" "Number or subnet|\r" "Web UI|2\r" "Web UI port|\r" "No Firewall|" "[B] Back|"
drive $I "Address or domain|\r" "UDP port|5555\r" "Number or subnet|3\r" "Web UI|2\r" "Web UI port|\r" "No Firewall|1" "Keep these ports open?|n" "Apply|b" "No Firewall|1" "Keep these ports open?|n" "Apply|a" "RC=0|"
is "settings" "$(q "select group_concat(value,' ') from (select value from system_config where key in ('listen_port','subnet_cidr','firewall_mode','web_ui_enabled','web_ui_port','wan_ip') order by key)")" "samnet 5555 10.50.0.0/24 203.0.113.9 true 8080"
yes_ "ssh" open_ "tcp dport 2222"; yes_ "vpn" open_ "udp dport 5555"; yes_ "ui" open_ "tcp dport 8080"; no_ "3306 closed" open_ "tcp dport 3306"; no_ "80 closed" open_ "tcp dport 80"
yes_ "loopback" open_ 'iifname "lo"'; yes_ "replies" open_ "ct state established,related"; seen ":8080"

# ── on an installed system: repair or leave ──
b=$(live); drive $I "Repair it now?|n" "cancelled|"; is "declined repair" "$(diff <(echo "$b") <(live))" ""
drive $I "Repair it now?|y" "SamNet-WG is ready|" "RC=0|"; is "repair keeps the closed port" "$(open_ 'tcp dport 3306'; echo $?)" 1

# ── firewall screens ──
S=screen_firewall_ports
drive $S "Change Mode|a" "Port number|9000\r" "Protocol|\r" "Label|my server\r" "to everybody?|y" "Opened port 9000/tcp|x" "Change Mode|b"; yes_ "added" open_ 'tcp dport 9000'; seen "9000"
drive $S "Change Mode|r" "Port number to close|2222\r" "Protocol|\r" "cannot lock yourself out|x" "Change Mode|r" "Port number to close|9000\r" "Protocol|\r" "Closed port 9000/tcp|x" "Change Mode|b"; no_ "closed" open_ 'tcp dport 9000'; yes_ "ssh" open_ "tcp dport 2222"
for p in 1 2 3 4; do drive $S "Change Mode|p" "Development|$p" "Apply this preset?|y" "Preset applied|x" "Change Mode|b"; yes_ "preset $p: ssh" open_ "tcp dport 2222"; yes_ "preset $p: replies" open_ "ct state established,related"; yes_ "preset $p: vpn" open_ "udp dport 5555"; done
drive $S "Change Mode|m" "No Firewall|2" "Change the firewall mode|n" "Cancelled|x" "Change Mode|b"; yes_ "declined: still there" nft list table inet samnet-ports >/dev/null
drive $S "Change Mode|m" "No Firewall|2" "Change the firewall mode|y" "firewall mode: external|x" "Change Mode|b"; no_ "external" nft list table inet samnet-ports 2>/dev/null
drive $S "Change Mode|m" "No Firewall|1" "Keep these ports open?|\r" "Change the firewall mode|y" "Firewall active|x" "Change Mode|v" "PORT IN USE|q" "Change Mode|b"; yes_ "back to samnet: ssh" open_ "tcp dport 2222"; yes_ "kept" open_ "tcp dport 3306"
drive $S "Change Mode|m" "No Firewall|3" "Continue?|y" "Change the firewall mode|y" "firewall mode: none|x" "Change Mode|b"; no_ "none" nft list table inet samnet-ports 2>/dev/null
db_set_config firewall_mode samnet; apply_firewall >/dev/null
drive firewall_diff_viewer "loaded as planned|" "Save snapshot|b"
nft add rule inet samnet-ports input tcp dport 3306 accept comment '"listener"'; nft delete rule inet samnet-ports input handle "$(nft -a list chain inet samnet-ports input | sed -n 's/.*sshd-port.*handle //p')"
drive firewall_diff_viewer "+ tcp dport 3306 accept|" "Save snapshot|a" "Firewall active|x"; seen '- tcp dport 2222 accept comment "sshd-port"'; yes_ "repaired" open_ "tcp dport 2222"
finish
