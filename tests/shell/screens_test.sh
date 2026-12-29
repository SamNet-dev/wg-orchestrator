#!/bin/bash
# Peer wizards, status, palette and diagnostics, driven on a terminal.
. "$(dirname "$0")/lib.sh"; load_samnet; . "$(dirname "$0")/screens_lib.sh"
K="Press any key"
fresh

# pick_index
for i in 1:0 3:2 03:2 08: 0: 4: x: '1;id': '': 99999999999:; do is "pick ${i%%:*}" "$(sleep() { :; }; pick_index 3 <<< "${i%:*}" 2>/dev/null)" "${i##*:}"; done

# add
scr add_peer_wizard "Peer name" 'phone\r' "Address in" '\r' "show the config" ' ' "press Q" 'q' "$K" ' '
has "add: config" "[Interface]"; has "add: qr" "█"; has "add: ip" "10.100.0.2"; consistent add
scr add_peer_wizard "Peer name" 'laptop\r' "Address in" '.300\r' "Address in" '.2\r' "Address in" '.5\r' "show the config" ' ' "press Q" 'q' "$K" ' '
is "add: chosen ip" "$(q "select allowed_ips from peers where name='laptop'")" 10.100.0.5/32; consistent "add 2"
key=$(peer_pubkey phone); s=$(snap)
scr add_peer_wizard "Peer name" 'phone\r' "$K" ' '; has "used name" "already exists"
scr add_peer_wizard "Peer name" 'a b;id\r' "$K" ' '; has "bad name" "Invalid name"
is "refused adds change nothing" "$(snap)" "$s"
q "update system_config set value='' where key='wan_ip'"
scr add_peer_wizard "Peer name" 'tv\r' "Public IPv4 address" 'not valid!\r' "$K" ' '; is "no peer without address" "$(q "select count(*) from peers")" 2
scr add_peer_wizard "Peer name" 'tv\r' "Public IPv4 address" 'vpn.example.com\r' "Address in" '\r' "show the config" ' ' "press Q" 'q' "$K" ' '
is "endpoint" "$(conf_get $CLIENT_DIR/tv.conf Endpoint)" vpn.example.com:51820; q "delete from system_config where key='endpoint_hostname'"; db_set_config wan_ip 203.0.113.9

# rename
s=$(snap)
scr rename_peer_wizard "Number" '1\r' "New name" 'tv\r' "[y/N]" y "$K" ' '; has "collision" "Not renamed"
scr rename_peer_wizard "Number" '9\r' "from 1 to 3" 'b'; has "bad number" "from 1 to 3"
scr rename_peer_wizard "Number" '1\r' "New name" 'x y\r' "[y/N]" y "$K" ' '; scr rename_peer_wizard "Number" '1\r' "New name" 'zz\r' "[y/N]" n "$K" ' '
is "refused renames change nothing" "$(snap)" "$s"
n=$(scan_peers | cut -d'|' -f1 | grep -nx phone | cut -d: -f1)
scr rename_peer_wizard "Number" "$n\r" "New name" 'mobile\r' "[y/N]" y "$K" ' '
is "renamed" "$(peer_pubkey mobile)" "$key"; yes_ "file moved" test -f $CLIENT_DIR/mobile.conf; no_ "old file gone" test -f $CLIENT_DIR/phone.conf; consistent rename

# disable, enable, over limit
at() { scan_peers | cut -d'|' -f1 | grep -nx "$1" | cut -d: -f1; }
scr toggle_peer_status_wizard "Number" "$(at mobile)\r" "Disable 'mobile'" y "$K" ' '; is off "$(q "select disabled from peers where name='mobile'")" 1; consistent off
scr toggle_peer_status_wizard "Number" "$(at mobile)\r" "Enable 'mobile'" y "$K" ' '; is on "$(q "select disabled from peers where name='mobile'")" 0; consistent on
q "update peers set data_limit_gb=1,total_rx_bytes=2000000000 where name='mobile'"; check_limits >/dev/null 2>&1
is "limit reached" "$(q "select disabled from peers where name='mobile'")" 1
scr toggle_peer_status_wizard "Number" "$(at mobile)\r" "back to zero" n "$K" ' '; is "usage kept" "$(q "select disabled||total_rx_bytes from peers where name='mobile'")" 12000000000
scr toggle_peer_status_wizard "Number" "$(at mobile)\r" "back to zero" y "$K" ' '; check_limits >/dev/null 2>&1
is "stays enabled" "$(q "select disabled||'/'||(total_rx_bytes+total_tx_bytes)||'/'||data_limit_gb from peers where name='mobile'")" 0/0/1; consistent "limit reset"

# rotate
ip=$(q "select allowed_ips from peers where name='mobile'"); key=$(peer_pubkey mobile); s=$(snap)
scr rotate_peer_keys_wizard "Number" "$(at mobile)\r" "Make new keys" n "$K" ' '; is "declined" "$(snap)" "$s"
scr rotate_peer_keys_wizard "Number" "$(at mobile)\r" "Make new keys" y "show the new config" ' ' "press Q" 'q' "$K" ' '
no_ "new key" test "$key" = "$(peer_pubkey mobile)"; is "same ip, limit" "$(q "select allowed_ips||data_limit_gb from peers where name='mobile'")" "${ip}1"; consistent rotate
has "shown key is the new one" "$(conf_get $CLIENT_DIR/mobile.conf PrivateKey)"
peer_set_enabled mobile 0; scr rotate_peer_keys_wizard "Number" "$(at mobile)\r" "Make new keys" y "show the new config" ' ' "press Q" 'q' "$K" ' '; has "still off" "still disabled"; consistent "rotate disabled"
peer_set_enabled mobile 1

echo 'peer_set_enabled() { PEER_ERR="disk full"; return 1; }; peer_rotate_core() { PEER_ERR=""; return 1; }' >> /tmp/fakes.sh
scr toggle_peer_status_wizard "Number" "$(at mobile)\r" "Disable 'mobile'" y "$K" ' '; has "engine error shown" "Disabling failed: disk full"
scr rotate_peer_keys_wizard "Number" "$(at mobile)\r" "Make new keys" y "$K" ' '; has "engine error shown" "Key rotation failed: wg0.conf"
sed -i '$d' /tmp/fakes.sh

# many peers: filter
for i in $(seq 1 26); do peer_add_core "bulk$i"; done
scr toggle_peer_status_wizard "Number" '/MOBI\r' "with" '\r' "Disable 'mobile'" n "$K" ' '
scr toggle_peer_status_wizard "Number" '/nothing\r' "No peer matches" 'b'; has "no match" "No peer matches"

# status and watch
scr screen_status "[R] Refresh" 'b'; has "count" "29 in total"; hasnt "no key" "$(conf_get $WG_CONF PrivateKey)"
scr run_watch_mode "Press any key" 'x'; has watch "0 online of 29"

# palette: nothing runs by accident
s=$(snap)
scr show_command_palette "Type to filter" 'in' "Install Menu" '\r'; called palette screen_install; uncalled palette do_install
scr show_command_palette "Type to filter" '\033'; scr show_command_palette "Type to filter" 'zzz' "No match" '\r' "No match" '\033'
scr show_command_palette "Type to filter" 'repair' "Repair Wizard" '\r' "Proceed with repair" n "$K" ' '; is "palette calls" "$(cat $CALLS)" ""
is "palette changed nothing" "$(snap)" "$s"
for a in "${PALETTE_ACTIONS[@]}"; do f="${a##*|}"; yes_ "palette: ${f%% *} exists" declare -F "${f%% *}"; done >/dev/null

# audit log and logs
q "insert into audit_logs(action,target) values('LOGIN_FAILED',char(27)||'[2Jevil')"
scr view_audit "$K" ' '; has audit "LOGIN_FAILED"; no_ "no escape codes" grep -q "$(printf '\033\[2J')evil" <<< "$OUT"
printf 'samnet-wg-api\n' > $S/containers; scr tail_logs "$K" ' '; has logs "journal line"; hasnt logs supersecret
scr quick_bench "$K" ' '; has bench "API:      not running"

# diagnostics
export HOME=/root; nft add table ip t; nft add chain ip t c; nft add rule ip t c ip saddr 198.51.100.23 accept
wg set wg0 peer "$(peer_pubkey laptop)" endpoint 198.51.100.44:999 preshared-key <(wg genpsk)
rm -f /root/samnet-diag-*; scr export_diagnostics_bundle "$K" ' '
b=$(ls /root/samnet-diag-*.tar.gz); is "private file" "$(stat -c %a "$b")" 600
mkdir /tmp/d; tar xzf "$b" -C /tmp/d; is "files" "$(ls /tmp/d | wc -l)" 8
for k in $(cat /etc/wireguard/privatekey /etc/wireguard/publickey; wg show wg0 dump | tr '\t' '\n' | grep '=$'; q "select encrypted_private_key from peers"; echo 198.51.100. 203.0.113.9 supersecret); do no_ "bundle leaks ${k:0:12}" grep -rqF -- "$k" /tmp/d; done
yes_ "private addresses stay" grep -rq "10.100.0.5" /tmp/d
finish
