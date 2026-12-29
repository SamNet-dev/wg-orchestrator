#!/bin/bash
# Uninstall removes what SamNet-WG made and keeps everything else.
. "$(dirname "$0")/lib.sh"; load_samnet; . "$(dirname "$0")/stubs.sh"
S="bash $SRC/samnet.sh --uninstall"
quiet() { "$@" >/dev/null 2>&1; }
foreign() { # things of the user and of other products
    mkdir -p /var/lib/samnet /var/log/samnet /opt/samnet/other-app /etc/docker /etc/cron.d /etc/iptables
    echo d > /var/lib/samnet/customers.db; echo x > /opt/samnet/other-app/run; echo k > /etc/wireguard/office.conf; echo '1 1 1 1 1 root x' > /etc/cron.d/other
    printf '#!/usr/sbin/nft -f\ntable inet mine { }\n' > /etc/nftables.conf; nft add table inet mine
    iptables -N MYCHAIN; iptables -A FORWARD -i eth9 -j ACCEPT; iptables -A FORWARD -i wg0 -m comment --comment "samnet-wg-other" -j ACCEPT
    printf '*filter\n-A FORWARD -i wg0 -o eth0 -m comment --comment samnet-wg -j ACCEPT\n-A FORWARD -i eth9 -j ACCEPT\nCOMMIT\n' > /etc/iptables/rules.v4
}
foreign_ok() {
    for f in /var/lib/samnet/customers.db /opt/samnet/other-app/run /etc/wireguard/office.conf /etc/cron.d/other /etc/nftables.conf /var/log/samnet; do yes_ "$1: kept $f" test -e $f; done
    yes_ "$1: own nft table" quiet nft list table inet mine; yes_ "$1: own iptables rules" test "$(iptables -S | grep -cE 'MYCHAIN|eth9|samnet-wg-other')" = 3
    is "$1: saved iptables rules" "$(grep -c '^-A' /etc/iptables/rules.v4)" 1
}
# --- SamNet was never installed: a hand-made wg0 stays
mkdir -p /etc/wireguard; foreign
printf '[Interface]\nPrivateKey = %s\nListenPort = 1234\n' "$(wg genkey)" > $WG_CONF; echo mine > /etc/wireguard/privatekey; sed -i 1,2d /etc/iptables/rules.v4
no_ "not installed: rc" quiet $S; yes_ "own wg0.conf kept" test -f $WG_CONF; yes_ "own key kept" test -f /etc/wireguard/privatekey; foreign_ok "not installed"
iptables -F; iptables -X MYCHAIN; nft delete table inet mine

# --- a full install
install_state() {
    fresh; foreign; ip link del wg0; systemctl start wg-quick@wg0
    printf '#!/bin/bash\necho "fw $*" >> /tmp/calls\n' > /tmp/fw.sh; mkdir -p /etc/samnet; install -m 700 /tmp/fw.sh /etc/samnet/firewall.sh; touch /etc/samnet/samnet.nft /etc/samnet-ports.nft
    for t in "inet samnet-filter" "ip samnet-nat" "ip6 samnet-nat6" "inet samnet-ports"; do nft add table $t; done
    iptables -A FORWARD -i wg0 -o eth0 -m comment --comment "samnet-wg" -j ACCEPT; iptables -A FORWARD -i wg0 -o eth0 -m comment --comment "samnet-wg" -j ACCEPT
    iptables -t nat -A POSTROUTING -s 10.0.0.0/8 -o eth0 -m comment --comment "samnet-wg" -j MASQUERADE
    printf '\n# SamNet-WG VPN rules (added by samnet installer)\ninclude "/etc/samnet/samnet.nft"\n' >> /etc/nftables.conf
    touch /etc/systemd/system/samnet-wg-sync.path /etc/cron.d/samnet-wg-certbot /etc/systemd/system/samnet-wg-sync.service /etc/systemd/system/samnet-firewall.service /etc/cron.d/samnet-wg /etc/sysctl.d/99-samnet.conf $CRED_FILE
    echo '{"dns": ["8.8.8.8", "1.1.1.1"]}' > /etc/docker/daemon.json; echo '{"log-driver":"journald"}' > /etc/docker/daemon.json.bak
    cp "$SRC/samnet.sh" /opt/samnet/samnet.sh; mkdir -p /opt/samnet/services /opt/samnet/.git; ln -sf /opt/samnet/samnet.sh /usr/local/bin/samnet
    peer_add_core a; api_deploy; : > /tmp/calls
}
mkdir -p /etc/systemd/system; install_state
no_ "end of input cancels" quiet $S </dev/null; yes_ "still there" test -f $DB_PATH
printf 'n\nyes\n' | quiet $S; yes_ "wrong word cancels" test -f $DB_PATH; yes_ "still running" wg_is_up
printf '\nUNINSTALL\n' | $S >/tmp/u.out 2>&1; is "rc" $? 0
for f in /var/lib/samnet-wg $WG_CONF /etc/wireguard/privatekey /etc/wireguard/publickey $WG_LOCK /etc/samnet /etc/samnet-ports.nft /etc/sysctl.d/99-samnet.conf /etc/cron.d/samnet-wg \
         /etc/systemd/system/samnet-wg-sync.path /etc/cron.d/samnet-wg-certbot /etc/systemd/system/samnet-wg-sync.service /etc/systemd/system/samnet-firewall.service /usr/local/bin/samnet /opt/samnet/samnet.sh /opt/samnet/clients /opt/samnet/.git $CRED_FILE /etc/docker/daemon.json.bak; do no_ "left behind: $f" test -e $f; done
no_ "wg0 is gone" wg_is_up; is "nft tables" "$(nft list tables | grep -c samnet)" 0; is "iptables" "$( (iptables -S; iptables -t nat -S) | grep -c 'comment samnet-wg ')" 0
no_ "include line" grep -q samnet /etc/nftables.conf; is "docker settings back" "$(cat /etc/docker/daemon.json)" '{"log-driver":"journald"}'
foreign_ok installed
yes_ "only labelled containers" grep -q -- '--filter label=project=samnet-wg' /tmp/calls; no_ "other product's containers" grep -qE 'rm.* samnet-(api|ui)' /tmp/calls
B=$(ls /root/samnet-backups/*.gz); yes_ "backup was made" test -s "$B"
apply_firewall() { :; }; ensure_system_integration() { :; }
yes_ "that backup restores" quiet restore_backup "$B"; is "peer is back" "$(q 'select name from peers')" a

# --- the server had its own wg0 before SamNet
iptables -F; iptables -X MYCHAIN; nft flush ruleset; ip link del wg0; install_state
printf '[Interface]\nPrivateKey = %s\n# my own\n' "$(cat /etc/wireguard/privatekey)" > $WG_CONF.before-samnet
printf 'n\nUNINSTALL\n' | quiet $S; yes_ "old config is back" grep -q '# my own' $WG_CONF; yes_ "its key stays" test -f /etc/wireguard/privatekey; no_ "stopped" wg_is_up

# --- a container that cannot be removed is reported, the rest still goes
iptables -F; iptables -X MYCHAIN; nft flush ruleset; install_state; touch /tmp/docker-stuck
printf 'n\nUNINSTALL\n' | $S >/tmp/u.out 2>&1; is "leftovers: rc" $? 2; yes_ "leftovers are named" grep -q 'Not everything.*container' /tmp/u.out; no_ "database is gone" test -e $DB_PATH
api=$(cat /tmp/api.pid); kill -9 "$api" 2>/dev/null
finish
