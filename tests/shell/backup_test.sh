#!/bin/bash
# Backup and restore: round trip to a fresh machine, pending WAL, damaged and old archives, way back.
. "$(dirname "$0")/lib.sh"; load_samnet; . "$(dirname "$0")/stubs.sh"
declare -F apply_firewall >/dev/null || exit 2
fw_calls=/tmp/fw
apply_firewall() { echo x >> $fw_calls; nft list table inet samnet-ports &>/dev/null || nft 'add table inet samnet-ports; add chain inet samnet-ports input { type filter hook input priority -10; policy accept; }'; }
ensure_system_integration() { :; }
wipe() { api_down; ip link del wg0 2>/dev/null; rm -rf /var/lib/samnet-wg /etc/wireguard /opt/samnet/clients /etc/samnet /etc/samnet-ports.nft /root/samnet-backups /tmp/api-deployed; nft flush ruleset; mkdir -p /etc/wireguard; }
api_down() { [[ -s /tmp/api.pid ]] && kill -9 "$(cat /tmp/api.pid)" 2>/dev/null; rm -f /tmp/api.pid; }
quiet() { "$@" >/dev/null 2>&1; }
state() { q "select name||public_key||allowed_ips||disabled||COALESCE(expires_at,'')||data_limit_gb from peers order by name"; cat /etc/wireguard/privatekey; cat $CLIENT_DIR/*.conf | sha256sum; ls $CLIENT_DIR; }
restore() { restore_backup "$1" >/tmp/r.out 2>&1; }

fresh 10.44.0.0/24; db_set_config listen_port 443; db_set_config firewall_mode samnet; write_wg_conf; restart_wg
head -c 32 /dev/urandom > /var/lib/samnet-wg/master.key; cp /var/lib/samnet-wg/master.key /tmp/mk
apply_firewall; add_firewall_port 9443 tcp my-app >/dev/null; fw_ports_commit <<< "$(fw_user_rules)"$'\n''tcp dport 2222 accept comment "ssh"' 
for i in 1 2 3; do peer_add_core p$i; done; peer_set_enabled p2 0; peer_set_limit p3 5
psk=$(wg genpsk); hp=$(wg genkey | wg pubkey); printf '\n[Peer]\n# office\nPublicKey = %s\nPresharedKey = %s\nAllowedIPs = 10.44.0.50/32\n' "$hp" "$psk" >> $WG_CONF; wg_apply
api_deploy
yes_ "backup" backup_create; B=$BACKUP_FILE; S1=$(state); cp $B /tmp/good.tar.gz
is "archive mode" "$(stat -c '%a %a' $B)" "600 600"; is "folder mode" "$(stat -c %a /root/samnet-backups)" 700
is "contents" "$(tar -tzf $B | grep -v '/$' | sort | tr '\n' ' ')" "./VERSION ./clients/p1.conf ./clients/p2.conf ./clients/p2.conf.disabled ./clients/p3.conf ./data/master.key ./data/samnet.db ./firewall/samnet-ports.nft ./wireguard/privatekey ./wireguard/publickey ./wireguard/wg0.conf "

# --- go back on the same machine while the API has later changes in the WAL
for i in $(seq 1 40); do echo "insert into peers(name,public_key,encrypted_private_key,allowed_ips) values('n$i','K$i=','','10.44.1.$i/32');"; done | sqlite3 $DB_PATH
peer_set_enabled p1 0; db_set_config listen_port 9999; yes_ "WAL is pending" test -s $DB_PATH-wal
yes_ "restore" restore $B; is "state is back" "$(state)" "$S1"; is "port is back" "$(db_get_config listen_port)" 443
is "integrity" "$(q 'pragma integrity_check')" ok
is "live port" "$(wg show wg0 listen-port)" 443; is "hand-made peer" "$(wg show wg0 preshared-keys | grep -c "$psk")" 1
is "API runs again" "$(docker ps)" samnet-wg-api
is "safety copy" "$(ls /root/samnet-backups | grep -c '^before-restore-')" 1
is "no temp files" "$(ls -d /var/tmp/samnet-restore.* /root/samnet-backups/.tmp* 2>/dev/null | wc -l)" 0

# --- fresh machine with its own settings
wipe; fresh 10.100.0.0/24; db_set_config wan_ip 198.51.100.7; db_set_config firewall_mode samnet; db_set_config api_port 8770
nft add table ip other_app; apply_firewall
yes_ "restore on a new machine" restore /tmp/good.tar.gz; is "same state" "$(state)" "$S1"
is "own address kept" "$(db_get_config wan_ip)$(db_get_config api_port)" 198.51.100.78770
is "master key" "$(sha256sum < /var/lib/samnet-wg/master.key)" "$(sha256sum < /tmp/mk)"
is "live peers" "$(wg show wg0 peers | wc -l)" 3; is "address" "$(ip -4 -o addr show wg0 | awk '{print $4}')" 10.44.0.1/24
yes_ "custom port open" grep -q 'tcp dport 9443 accept' <(nft list ruleset); no_ "old ssh rule not copied" grep -q 'dport 2222 ' <(nft list ruleset)
yes_ "other firewall rules untouched" quiet nft list table ip other_app
yes_ "tells about the endpoint" grep -q '203.0.113.9:443' <(restore_report)
is "modes" "$(stat -c %a $DB_PATH $WG_CONF /var/lib/samnet-wg/master.key $CLIENT_DIR/p1.conf | tr '\n' ' ')" "600 600 600 600 "

# --- machine where nothing was installed
wipe; yes_ "restore without an install" restore /tmp/good.tar.gz; is "same state" "$(state)" "$S1"; S2=$(state)

# --- archives that must be refused; nothing may change, WireGuard keeps running
bad_archive() { : > /tmp/calls; no_ "refuses $1" restore "$2"; is "$1: unchanged" "$(state)" "$S2"; is "$1: nothing stopped" "$(grep -c stop /tmp/calls)" 0; yes_ "$1: says so" grep -q 'Nothing was changed' /tmp/r.out; }
sz=$(stat -c %s /tmp/good.tar.gz); head -c $((sz*2/3)) /tmp/good.tar.gz > /tmp/cut.tar.gz; bad_archive truncated /tmp/cut.tar.gz
echo hello > /tmp/text.tar.gz; bad_archive "text file" /tmp/text.tar.gz; bad_archive "missing file" /tmp/none.tar.gz
mk() { rm -rf /tmp/x; mkdir /tmp/x; tar -xzf /tmp/good.tar.gz -C /tmp/x; }
mk; rm /tmp/x/data/samnet.db; tar -czf /tmp/a.tar.gz -C /tmp/x .; bad_archive "no database" /tmp/a.tar.gz
mk; : > /tmp/x/data/samnet.db; tar -czf /tmp/a.tar.gz -C /tmp/x .; bad_archive "empty database" /tmp/a.tar.gz
mk; dd if=/dev/urandom of=/tmp/x/data/samnet.db bs=1000 seek=9 count=20 conv=notrunc 2>/dev/null; tar -czf /tmp/a.tar.gz -C /tmp/x .; bad_archive "damaged database" /tmp/a.tar.gz
mk; rm /tmp/x/wireguard/*; tar -czf /tmp/a.tar.gz -C /tmp/x .; bad_archive "no server key" /tmp/a.tar.gz
mk; echo short > /tmp/x/data/master.key; tar -czf /tmp/a.tar.gz -C /tmp/x .; bad_archive "bad master key" /tmp/a.tar.gz
mk; rm -r /tmp/x/clients; ln -s /etc /tmp/x/clients; tar -czf /tmp/a.tar.gz -C /tmp/x .; bad_archive "symlink" /tmp/a.tar.gz

# --- WireGuard does not start with the restored state: the old state comes back
peer_add_core extra; S3=$(state)
eval "real_$(declare -f ensure_wg_up)"
ensure_wg_up() { [[ -f $CLIENT_DIR/extra.conf ]] && systemctl start wg-quick@wg0; }
no_ "failed restore: rc" restore /tmp/good.tar.gz; is "old state is back" "$(state)" "$S3"; yes_ "old VPN runs" wg_is_up
yes_ "failed restore: honest" grep -q 'previous state is active again' /tmp/r.out
ensure_wg_up() { real_ensure_wg_up; }

# --- a damaged current database does not block the restore
dd if=/dev/urandom of=$DB_PATH bs=1000 seek=9 count=20 conv=notrunc 2>/dev/null; rm -f $DB_PATH-*
yes_ "restore over a damaged database" restore /tmp/good.tar.gz; is "state" "$(state)" "$S1"; yes_ "raw copy kept" quiet ls /root/samnet-backups/before-restore-raw-*.tar.gz

# --- layouts of older versions
mk; mkdir /tmp/old; cp /tmp/x/data/* /tmp/x/wireguard/* /tmp/old/; cp -r /tmp/x/clients /tmp/old/; rm -f /tmp/old/clients/*.disabled
sed -i 's|^PostUp.*|PostUp = nft -f /etc/samnet/samnet.nft; [[ -f /etc/samnet-ports.nft ]] \&\& nft -f /etc/samnet-ports.nft \|\| true|' /tmp/old/wg0.conf
tar -czf /tmp/flat.tar.gz -C /tmp/old .; rm -r /tmp/old/clients; tar -czf /tmp/web.tar.gz -C /tmp/old samnet.db master.key wg0.conf privatekey publickey
mk; rm -r /tmp/x/firewall; echo 'flush ruleset' > /tmp/x/nftables.conf; date > /tmp/x/DATE; tar -czf /tmp/v104.tar.gz -C /tmp/x .
for l in flat web v104; do
    wipe; echo mine > /etc/nftables.conf; yes_ "layout $l" restore /tmp/$l.tar.gz; is "layout $l peers" "$(q 'select count(*) from peers')" 3; is "layout $l live" "$(wg show wg0 peers | wc -l)" 3
    is "layout $l: nftables.conf not touched" "$(cat /etc/nftables.conf)" mine
    yes_ "layout $l: PostUp is current" grep -q "PostUp = $FW_UP_SCRIPT up" $WG_CONF
done

# --- failing backups are reported and leave nothing behind
rm -rf /root/samnet-backups; tar() { return 2; }; no_ "tar fails" backup_create; unset -f tar
is "no half archive" "$(ls -A /root/samnet-backups | wc -l)" 0
( sqlite3 $DB_PATH "PRAGMA locking_mode=EXCLUSIVE; BEGIN EXCLUSIVE; SELECT 1;" ".shell sleep 22" "COMMIT;" >/dev/null ) & sleep 0.5
no_ "locked database" backup_create; is "reason" "$(grep -ciE 'locked|busy' <<< "$BACKUP_ERR")" 1; wait $!
# --- command line and menu
is "cli backup prints the path" "$(cli_backup /tmp/bk 2>/dev/null | xargs ls | wc -l)" 1
is "cli restore asks" "$(cli_restore /tmp/good.tar.gz </dev/null >/dev/null 2>&1; echo $?)" 1
declare -F pick_index >/dev/null || pick_index() { local c; read -r c; [[ "$c" =~ ^[1-9][0-9]*$ ]] && (( c <= $1 )) && echo $((c - 1)); }
mkdir -p /root/samnet-backups; cp /tmp/good.tar.gz /root/samnet-backups/a.tar.gz; peer_add_core extra; restore_backup() { echo "GO $1"; }
for c in b q 0 2 abc ''; do is "menu: '$c' restores nothing" "$(printf '%s\nyy' "$c" | restore_backup_wizard 2>&1 | grep -c '^GO')" 0; done
is "menu: 1 restores" "$(printf '1\nyy' | restore_backup_wizard 2>&1 | grep '^GO')" "GO /root/samnet-backups/a.tar.gz"
api_down; finish
