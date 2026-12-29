#!/bin/bash
# Peer screens: every input must be handled, and the engine result must match.
. "$(dirname "$0")/lib.sh"; load_samnet
# pick_index is part of the shared input helpers; keep this only as a fallback.
PICK='pick_index() { local n; n=$(ui_prompt "Select #"); [[ "$n" =~ ^[0-9]{1,6}$ ]] && (( 10#$n >= 1 && 10#$n <= $1 )) || { [[ -n "$n" ]] && log_error "Invalid selection"; return 1; }; echo $((10#$n - 1)); }'
declare -F pick_index >/dev/null || eval "$PICK"
cat > /tmp/scr.sh <<E
source $SRC/samnet.sh; trap - INT TERM EXIT ERR; init_colors
declare -F pick_index >/dev/null || { $PICK; }
sleep() { command sleep 0.05; }
less() { cat; read -rsn1 _ </dev/tty; }
"\$@"; echo; echo "SCREEN_END"
E
# run FUNCTION INPUT: piped keys, then end of input. Must end by itself.
run() { local f="$1"; OUT=$(printf '%b' "$2" | timeout 20 bash /tmp/scr.sh $f 2>&1 | sed 's/\x1b\[[0-9;?]*[A-Za-z]//g'); has "$f ends on $(printf '%q' "$2")" SCREEN_END; }
has() { if grep -qF -- "$2" <<< "$OUT"; then ok; else bad "$1: no [$2]"; tail -8 <<< "$OUT"; fi; }
hasnt() { if grep -qF -- "$2" <<< "$OUT"; then bad "$1: unexpected [$2]"; else ok; fi; }
names() { q "select coalesce(group_concat(name),'') from (select name from peers order by name)"; }

# selection parser
sel() { parse_selection "$1" 12 | paste -sd,; }
is "one" "$(sel 3)" 2; is "leading zero" "$(sel 08)" 7; is "list" "$(sel '1,4 1  2')" 0,1,3; is "range" "$(sel 9-11)" 8,9,10
is "all" "$(sel all | tr , '\n' | wc -l)" 12
for b in 0 13 '1 x' '1 99' '5-2' '1-' '-1' '$(id)' 'x[$(id)]' ' ' '9999999999' '1-13'; do is "reject [$b]" "$(sel "$b")" ""; done

fresh
for f in list_peers_screen show_qr_wizard remove_peer_selector_wizard remove_bulk_peers_wizard set_data_limit_wizard view_usage_screen show_historical_usage_deleted_peers remove_peer_wizard remove_peers_regex_wizard add_temp_peer_wizard add_bulk_peers_wizard; do run $f ''; done
run list_peers_screen 'x'; has "empty list" "No peers"

# bulk add: permanent, temporary, bad numbers
run add_bulk_peers_wizard 'user\n12\n1\nyx'; is "12 made" "$(q 'select count(*) from peers')" 12; consistent "bulk add"
run add_bulk_peers_wizard 'a,user, b\n1\n2\n08\nyx'; is "temporary" "$(q "select count(*) from peers where name in ('a','user','b') and abs(expires_at-strftime('%s','now')-8*86400)<60")" 3
run add_bulk_peers_wizard 'user,c\n1\n1\nyx'; has "skip existing" "Skipped 'user'"; has "count" "Created 1 of 2 peer(s), 1 skipped"
n=$(names)
for i in 'bad name!\n1\n1\nyx' 'ok,$(id)\n1\n1\nyx' 'z\n51\n1\nyx' 'z\n0\n1\nyx' 'z\nx\n1\nyx' 'z\n1\n3\nyx' 'z\n1\n\nyx' 'z\n1\n2\n0\nx' 'z\n1\n2\n366\nx' 'z\n1\n1\nnx' ' , \n'; do run add_bulk_peers_wizard "$i"; is "nothing made by $i" "$(names)" "$n"; done

# temporary peer: stored as epoch, expires for real
run add_temp_peer_wizard 'guest\n1\nxx'; has "config shown" "[Interface]"; has "date shown" "deleted automatically"
is "epoch" "$(q "select typeof(expires_at) from peers where name='guest'")" integer
n=$(names); for i in 'guest\n1\nx' 'new\n0\nx' 'new\n1 2\nx' 'new\n400\nx' 'a b\n1\nx'; do run add_temp_peer_wizard "$i"; is "nothing made by $i" "$(names)" "$n"; done
q "update peers set expires_at=strftime('%s','now')-1 where name in ('guest','a')"; check_expiry >/dev/null
is "expired" "$(q "select count(*) from peers where name in ('guest','a')")" 0; consistent "after expiry"
q "delete from system_config where key='wan_ip'"
run add_temp_peer_wizard 'noaddr\n1\nvpn.example.com\nxx'; is "asks for the address" "$(conf_get $CLIENT_DIR/noaddr.conf Endpoint)" vpn.example.com:51820
q "delete from system_config where key='endpoint_hostname'"; run add_temp_peer_wizard 'noaddr2\n1\nnot ok\nx'; no_ "bad address" peer_exists noaddr2
db_set_config wan_ip 203.0.113.9

# lists: typos never close the program
for f in list_peers_screen show_qr_wizard remove_peer_selector_wizard set_data_limit_wizard; do for i in '1 2\nq\n' '08x\nq\n' 'a b\nq\n' '99\nq\n' 'x[$(touch /tmp/pwn)]\nq\n' 'P\nP\nN\nN\nN\nq\n'; do run $f "$i"; done; done
no_ "no command run from input" test -e /tmp/pwn
run list_peers_screen '1\nzq'; has "details" "Public key:"

# removal
p=$(q "select name from peers order by name limit 1"); all=$(q 'select count(*) from peers')
run remove_peer_selector_wizard '1\nnx'; is "cancelled" "$(q 'select count(*) from peers')" $all
run remove_peer_wizard '1\n1\nyx\nq\n'; no_ "removed $p" peer_exists "$p"; consistent "one removed"
run remove_bulk_peers_wizard '1 1 3-4\nyx'; has "each once" "Deleted 3 peer(s)"; is "three fewer" "$(q 'select count(*) from peers')" $((all-4)); consistent "bulk removed"
run remove_bulk_peers_wizard '1 500\nyx'; has "bad number rejects all" "Invalid selection"; is "none removed" "$(q 'select count(*) from peers')" $((all-4))
for n in test-1 test-2 contest latest old-phone; do peer_add_core $n; done
run remove_peers_regex_wizard '^test-\nyx'; is "anchored" "$(q "select group_concat(name) from (select name from peers where name like '%test%' order by name)")" contest,latest; hasnt "no false FAIL" "Not deleted"
run remove_peers_regex_wizard '[\nx'; has "bad regex" "not a valid regular expression"
run remove_peers_regex_wizard 'zzz\nx'; has "no match" "No peer name matches"; consistent "regex removed"

# limits
GB=1073741824; peer_add_core heavy; row() { q "select disabled||'/'||data_limit_gb||'/'||(total_rx_bytes+total_tx_bytes) from peers where name='heavy'"; }
num=$(scan_peers | cut -d'|' -f1 | grep -nx heavy | cut -d: -f1)
run set_data_limit_wizard "$num\n15\n\nxq\n"; is "limit" "$(row)" 0/5/0
q "update peers set total_rx_bytes=$((3*GB)) where name='heavy'"
run set_data_limit_wizard "$num\n102\n\nxq\n"; is "too low blocks now" "$(row)" 1/2/$((3*GB)); consistent "limit reached"
run view_usage_screen 'q'; has "blocked peer is listed" "OVER LIMIT"
run set_data_limit_wizard "$num\n110\n\nxq\n"; is "raised" "$(row)" 0/10/$((3*GB)); has "says so" "can connect again"; consistent "limit raised"
for v in 0 abc 1.5 9999999 ''; do run set_data_limit_wizard "$num\n1$v\nxq\n"; is "limit kept after [$v]" "$(row)" 0/10/$((3*GB)); done
peer_set_limit heavy 1; check_limits >/dev/null; run set_data_limit_wizard "$num\n3yxq\n"; is "reset" "$(row)" 0/1/0; consistent "usage reset"
peer_set_enabled heavy 0; run set_data_limit_wizard "$num\n2xq\n"; is "manual stays" "$(row)" 1/0/0; has "explained" "still disabled"
( sqlite3 $DB_PATH "BEGIN IMMEDIATE;" ".shell sleep 14" "COMMIT;" >/dev/null ) & sleep 0.5
run set_data_limit_wizard "$num\n15\n\nxq\n"; wait; has "busy database is reported" "was not saved"

# monthly, expiry, routes
run set_data_limit_wizard "$num\n17\nm\nxq\n"; is "monthly" "$(q "select data_limit_gb||limit_period from peers where name='heavy'")" 7monthly
run set_data_limit_wizard "$num\n18\nz\nxq\n"; is "bad period" "$(q "select data_limit_gb||limit_period from peers where name='heavy'")" 7monthly
ex() { q "select coalesce(expires_at-strftime('%s','now'),'never') from peers where name='heavy'"; }
run list_peers_screen "$num\n330\nx\nq\n"; yes_ "30 days" test "$(ex)" -gt $((30*86400-60)); run list_peers_screen "$num\n32020-01-01\nx\nq\n"; has "past date" "Not changed"
for v in x 2027-13-01 -1; do run list_peers_screen "$num\n3$v\nx\nq\n"; has "bad expiry $v" "Nothing was changed"; done
run list_peers_screen "$num\n30\nx\nq\n"; is "never" "$(ex)" never
run list_peers_screen "$num\n4vpn, 192.168.7.0/24\nx\nq\n"; is "routes" "$(conf_get $CLIENT_DIR/heavy.conf AllowedIPs)" "10.100.0.0/24, 192.168.7.0/24"; has "shown" "VPN traffic:"
run list_peers_screen "$num\n4foo\nx\nq\n"; has "bad routes" "is not a network"; run list_peers_screen "$num\n4all\nx\nq\n"; is "routes all" "$(conf_get $CLIENT_DIR/heavy.conf AllowedIPs)" "0.0.0.0/0, ::/0"
run daily_backup_wizard '5\nx'; is "daily on" "$(db_get_config backup_auto)$(db_get_config backup_keep)" true5; run daily_backup_wizard 'nx'; is "still on" "$(db_get_config backup_auto)" true
run daily_backup_wizard 'yx'; is "daily off" "$(db_get_config backup_auto)" false; run daily_backup_wizard '0\nx'; has "bad number" "Nothing was changed"

# usage and history
run view_usage_screen 'gnpg'; has graph "most used first"; has total "Deleted peers (last 90 days)"
run view_usage_screen 'h\nq'; has "history opens" "Usage of Deleted Peers"
run show_historical_usage_deleted_peers 'n\np\nc\nnq\n'; no_ "clear cancelled" test "$(q 'select count(*) from historical_usage')" = 0
run show_historical_usage_deleted_peers 'c\nyq\n'; is cleared "$(q 'select count(*) from historical_usage')" 0
finish
