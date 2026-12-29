#!/bin/bash
# Peer engine: database, client file, wg0.conf and live interface stay in step.
. "$(dirname "$0")/lib.sh"; load_samnet
fresh
# add, prefix names, removal in the middle
for n in bob bobby phone phone2 last; do yes_ "add $n" peer_add_core $n; done
consistent "after add"
yes_ "remove bob" remove_peer_core bob true; consistent "after remove bob"
is "bobby stays" "$(q "select count(*) from peers where name='bobby'")" 1
is "history once" "$(q "select count(*) from historical_usage where peer_name='bob'")" 1
no_ "remove unknown" remove_peer_core nobody true
restart_wg; consistent "after restart"
# disable / enable / marker leftovers
peer_set_enabled phone 0; consistent "disabled"; yes_ marker test -f $CLIENT_DIR/phone.conf.disabled
reconcile_db_with_files; restart_wg; consistent "disabled + restart"
peer_set_enabled phone 1; consistent "enabled"; restart_wg; consistent "enabled + restart"
peer_set_enabled phone 0; remove_peer_core phone true; peer_add_core phone; reconcile_db_with_files
is "re-added peer is enabled" "$(q "select disabled from peers where name='phone'")" 0
# rename
no_ "rename onto other" peer_rename_core phone last; yes_ "rename" peer_rename_core phone tablet
yes_ "comment" grep -q '^# tablet$' $WG_CONF; no_ "old comment" grep -q '^# phone$' $WG_CONF; consistent rename
no_ "bad names" valid_peer_name "a b"; no_ "bad names" valid_peer_name '$(x)'; no_ "bad names" valid_peer_name "-x"
# rotate
ip1=$(q "select allowed_ips from peers where name='tablet'"); q "update peers set data_limit_gb=7 where name='tablet'"
old=$(peer_pubkey tablet); peer_rotate_core tablet; consistent rotate
no_ "key changed" test "$old" = "$(peer_pubkey tablet)"
is "ip and limit kept" "$(q "select allowed_ips||data_limit_gb from peers where name='tablet'")" "${ip1}7"
is "file has new key" "$(conf_get $CLIENT_DIR/tablet.conf PrivateKey | wg pubkey)" "$(peer_pubkey tablet)"
peer_set_enabled tablet 0; peer_rotate_core tablet; consistent "rotate disabled"
# hand-made peer with PSK survives everything
hp=$(wg genkey | wg pubkey); psk=$(wg genpsk)
printf '\n[Peer]\n# office router\nPublicKey = %s\nPresharedKey = %s\nAllowedIPs = 10.100.0.50/32, 192.168.7.0/24\nEndpoint = 198.51.100.1:51820\n' "$hp" "$psk" >> $WG_CONF
wg_apply; block=$(grep -A3 "PublicKey = $hp" $WG_CONF)
peer_add_core x1; peer_set_enabled x1 0; remove_peer_core x1 true; write_wg_conf
is "hand-made block" "$(grep -A3 "PublicKey = $hp" $WG_CONF)" "$block"
yes_ "psk live" grep -q "$psk" <(wg show wg0 preshared-keys)
no_ "its ip is taken" with_lock db_allocate_ip 50; wg_conf_edit remove "$hp"; wg_apply
# allocation
is "suffix 5"  "$(db_allocate_ip 5)" ""; is "suffix .77" "$(db_allocate_ip .77)" 10.100.0.77
for b in 0 1 255 256 10.100.0.300 10.100.0.077 10.100.1.5 abc '1;2'; do is "reject $b" "$(db_allocate_ip "$b")" ""; done
fresh 10.9.8.16/28
is "server ip /28" "$(conf_get $WG_CONF Address)" 10.9.8.17/28
c=0; for i in $(seq 1 20); do peer_add_core p$i && c=$((c+1)); done; is "/28 capacity" $c 13; consistent "/28 full"
fresh 10.20.0.0/16; is "/16 suffix" "$(db_allocate_ip 300)" 10.20.1.44; is "/16 bcast" "$(db_allocate_ip 10.20.255.255)" ""
# parallel creates never share an address
for i in $(seq 1 24); do ( peer_add_core par$i ) & done; wait
is "parallel count" "$(q "select count(*)||'/'||count(distinct allowed_ips) from peers")" 24/24; consistent parallel
# damaged files from v1.0.4 are healed, nothing is deleted
python3 - <<P
import re;p='$WG_CONF';t=open(p).read();b=t.split('\n[Peer]\n');open(p,'w').write('\n[Peer]\n'.join(b[:5])+'\n[Peer]\n\n')
P
reconcile_db_with_files; consistent "healed"
ip link del wg0; rm -f $CLIENT_DIR/par1.conf; reconcile_db_with_files; is "no peer lost" "$(q "select count(*) from peers")" 24; up
printf '[Interface]\nprivatekey = %s\nAddress = fd00::2/128\n' "$(wg genkey)" > $CLIENT_DIR/v6.conf; reconcile_db_with_files >/dev/null
yes_ "odd file kept" test -f $CLIENT_DIR/v6.conf
# lost database: peers come back from client files
rm -f $CLIENT_DIR/v6.conf; n=$(ls $CLIENT_DIR/*.conf | wc -l); rm -f $DB_PATH*; ensure_db_init >/dev/null; reconcile_db_with_files
is "adopted after DB loss" "$(q "select count(*) from peers")" "$n"
# expiry backfill only for future dates
f=$(( $(date +%s) + 86400 )); echo $f > $CLIENT_DIR/par2.conf.expiry; echo 1700000000 > $CLIENT_DIR/par3.conf.expiry; reconcile_db_with_files
is "expiry backfill" "$(q "select group_concat(name||expires_at) from peers where expires_at is not null")" "par2$f"
# locked database: the operation fails and says so
( sqlite3 $DB_PATH "BEGIN EXCLUSIVE; SELECT 1;" ".shell sleep 7" "COMMIT;" >/dev/null ) & sleep 0.5
no_ "add with locked DB" peer_add_core locked1; wait; no_ "no leftovers" test -f $CLIENT_DIR/locked1.conf
finish
