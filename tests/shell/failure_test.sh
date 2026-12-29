#!/bin/bash
# When a step fails, a peer operation changes nothing and says why.
. "$(dirname "$0")/lib.sh"; load_samnet
fresh; for n in ann ben cat; do peer_add_core $n; done; peer_set_enabled cat 0

# everything that belongs to the peers, in one string
state() { q "select name,public_key,disabled,encrypted_private_key from peers order by name"; cat "$WG_CONF" $CLIENT_DIR/*; ls $CLIENT_DIR; wg show wg0 peers | sort; }
fails() { # fails WHAT COMMAND...
    local what="$1" before; before=$(state); shift
    no_ "$what fails" "$@"; yes_ "$what says why" test -n "$PEER_ERR"; is "$what changes nothing" "$(state)" "$before"
}
each() { # each PREFIX
    fails "$1: add" peer_add_core dan;               fails "$1: remove" remove_peer_core ann true
    fails "$1: disable" peer_set_enabled ann 0;      fails "$1: enable" peer_set_enabled cat 1
    fails "$1: rename" peer_rename_core ann eve;     fails "$1: rotate" peer_rotate_core ann
}
mktemp() { [[ "$1" == /etc/wireguard/* ]] && return 1; command mktemp "$@"; }
each "wg0.conf not writable"; unset -f mktemp
eval "real_$(declare -f db_exec)"
db_exec() { [[ "$1" == *"UPDATE peers SET total_rx"* ]] || [[ "$1" == *audit_logs* ]] || return 1; }
each "db busy"; eval "$(declare -f real_db_exec | sed '1s/real_//')"
mv() { [[ "${*: -1}" == "$CLIENT_DIR/ann.conf" ]] && return 1; command mv "$@"; }
fails "client file: rotate" peer_rotate_core ann; unset -f mv
consistent "after failures"

# preshared key and extra routes survive off and on
pub=$(peer_pubkey ben); psk=$(wg genpsk)
wg_conf_add ben "$pub" "" "$(printf '[Peer]\n# ben\nPublicKey = %s\nPresharedKey = %s\nAllowedIPs = 10.100.0.3/32, 192.168.9.0/24' "$pub" "$psk")"; wg_apply
block=$(wg_conf_block "$pub"); yes_ "psk in block" grep -q "$psk" <<< "$block"; yes_ "route in block" grep -q 192.168.9 <<< "$block"
peer_set_enabled ben 0; reconcile_db_with_files; consistent "psk peer off"; peer_set_enabled ben 1
is "block is back" "$(wg_conf_block "$pub")" "$block"; yes_ "psk live" grep -q "$psk" <(wg show wg0 preshared-keys); consistent "psk peer on"
peer_set_enabled ben 0; peer_rename_core ben bea; peer_rotate_core bea; peer_set_enabled bea 1; consistent "off, rename, rotate, on"
yes_ "psk kept" grep -q "$psk" <(wg show wg0 preshared-keys); yes_ "new name" grep -q '^# bea$' "$WG_CONF"

# rotate hands out the current address of the server
db_set_config endpoint_hostname vpn.example.com; db_set_config listen_port 4500; peer_rotate_core ann
is "endpoint" "$(conf_get $CLIENT_DIR/ann.conf Endpoint)" vpn.example.com:4500

# settings that cannot be right are never written
db_set_config listen_port abc; is "port from file" "$(get_listen_port)" 51820; db_set_config listen_port 99999; is "port range" "$(get_listen_port)" 51820
db_set_config listen_port 51820
sed -i 's/^Address.*/Address = .1\//' "$WG_CONF"; db_set_config subnet_cidr ""; before=$(cat "$WG_CONF")
no_ "unknown subnet refused" write_wg_conf; is "file untouched" "$(cat "$WG_CONF")" "$before"
db_set_config subnet_cidr 10.100.0.0/24; sed -i 's/^Address.*/Address = fd00::1\/64, 10.100.0.1\/24\nTable = off/' "$WG_CONF"; write_wg_conf
is "v6 kept" "$(conf_get "$WG_CONF" Address)" "10.100.0.1/24, fd00::1/64"; is "table kept" "$(conf_get "$WG_CONF" Table)" off
db_set_config subnet_cidr ""; is "v4 of dual stack" "$(get_subnet_cidr)" 10.100.0.0/24; db_set_config subnet_cidr 10.100.0.0/24

# lower-case headers are fine and need no repair
sed -i 's/^\[Peer\]/[peer]/' "$WG_CONF"; rm -f "$WG_CONF.bak"; reconcile_db_with_files; no_ "no repair" test -f "$WG_CONF.bak"

# an old client file does not give access again, unless nothing else is left
write_client_conf old "$(wg genkey)" 10.100.0.90 203.0.113.9; reconcile_db_with_files
is "old file" "$(q "select disabled from peers where name='old'")" 1; consistent "old file"
rm -f $DB_PATH*; ensure_db_init >/dev/null; db_set_config subnet_cidr 10.100.0.0/24; reconcile_db_with_files
is "lost db" "$(q "select name||disabled from peers order by name" | xargs)" "ann0 bea0 cat1 old1"; consistent "lost db"
rm -f $DB_PATH* $CLIENT_DIR/*.disabled; sed -i '/^\[peer\]/I,$d' "$WG_CONF"; ensure_db_init >/dev/null; db_set_config subnet_cidr 10.100.0.0/24; reconcile_db_with_files
is "lost db and peers" "$(q "select sum(disabled)||'/'||count(*) from peers")" 0/4; consistent "lost db and peers"
# wg0.conf cut off at any place (full disk, power cut): the next reconcile writes it again
fresh; for n in cut1 cut2 cut3; do peer_add_core $n; done
psk=$(wg genpsk); awk -v p="$psk" -v k="$(peer_pubkey cut2)" '{ print } index($0, k) { print "PresharedKey = " p }' "$WG_CONF" > /tmp/w && cat /tmp/w > "$WG_CONF"; wg_apply
want=$(wg show wg0 dump | cut -f1-2,4 | sort); size=$(stat -c %s "$WG_CONF"); first=$(grep -bo '\[Peer\]' "$WG_CONF" | head -1 | cut -d: -f1); hurt=0
for (( at = 0; at < size; at += 13 )); do
    head -c $at /tmp/w > "$WG_CONF"; reconcile_db_with_files >/dev/null 2>&1
    # A preshared key that was cut away cannot be known; everything else must be back.
    got=$(wg show wg0 dump | cut -f1-2,4 | sort); (( at > $(grep -bo "$psk" /tmp/w | cut -d: -f1) + 44 )) || { got=$(cut -f1,3 <<< "$got"); }
    [[ "$got" == "$want" || "$got" == "$(cut -f1,3 <<< "$want")" ]] || { hurt=$((hurt+1)); echo "cut at $at"; }
done
is "cut wg0.conf" $hurt 0; consistent "after the cuts"
finish
