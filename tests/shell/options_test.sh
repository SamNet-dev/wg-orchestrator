#!/bin/bash
# Monthly limits, expiry changes and split tunnel.
. "$(dirname "$0")/lib.sh"; load_samnet
fresh
aip() { conf_get "$CLIENT_DIR/$1.conf" AllowedIPs; }
yes_ "add with options" peer_add_core kid "" 0 1 monthly "vpn, 192.168.1.9/24"
is "routes in file" "$(aip kid)" "10.100.0.0/24, 192.168.1.0/24"
is "row" "$(q "select data_limit_gb||limit_period||client_routes||(period_start>0) from peers")" "1monthlyvpn,192.168.1.0/241"
peer_add_core plain; is "default routes" "$(aip plain)" "0.0.0.0/0, ::/0"; is "default period" "$(q "select limit_period from peers where name='plain'")" total
no_ "bad period" peer_add_core x "" 0 1 weekly; no_ "bad routes" peer_add_core x "" 0 1 total "10.0.0.0/33"; yes_ "says why" test -n "$PEER_ERR"
no_ "nothing left" peer_exists x

# routes
for c in "vpn|vpn" "10.1.2.3|10.1.2.3/32" "10.1.2.3/8 10.0.0.0/8|10.0.0.0/8" "10.0.0.0/8,0.0.0.0/0|" "FD00::/64|fd00::/64" "::1|::1/128" "|"; do is "normalize ${c%|*}" "$(normalize_routes "${c%|*}")" "${c#*|}"; done
for b in "a" "10.0.0.0/33" "10.0.0/8" "1.1.1.1/" "'; DROP" ":" "fd00::/129" "10.0.0.0/8/8" "*"; do no_ "refuse $b" normalize_routes "$b"; done
echo "# my note" >> "$CLIENT_DIR/plain.conf"; yes_ "set routes" peer_set_routes plain "vpn"; is "file" "$(aip plain)" 10.100.0.0/24; yes_ "rest of file kept" grep -q "# my note" "$CLIENT_DIR/plain.conf"
no_ "bad change" peer_set_routes plain "nope"; is "unchanged" "$(aip plain)" 10.100.0.0/24; yes_ "says why" test -n "$PEER_ERR"
db_set_config subnet_cidr 10.100.0.0/23; reconcile_db_with_files; is "follows the subnet" "$(aip plain)" 10.100.0.0/23
peer_rotate_core plain; is "rotate keeps routes" "$(aip plain)" 10.100.0.0/23
peer_set_routes plain ""; is "back to all" "$(aip plain)" "0.0.0.0/0, ::/0"; consistent routes

# expiry
now=$(date +%s); f=$((now+5000)); echo $f > "$CLIENT_DIR/plain.conf.expiry"
yes_ "expiry" peer_set_expiry plain $((now+90)); is "saved" "$(q "select expires_at from peers where name='plain'")" $((now+90))
yes_ "never" peer_set_expiry plain 0; reconcile_db_with_files; is "stays never" "$(q "select coalesce(expires_at,'-') from peers where name='plain'")" -
for b in 5 -1 abc "" $((now+4000*86400)); do no_ "refuse expiry $b" peer_set_expiry plain "$b"; done

# months
peer_add_core cap "" 0 1; q "update peers set total_rx_bytes=1073741824 where name in ('kid','cap')"
check_limits >/dev/null; is "both cut" "$(q "select group_concat(disabled_reason) from peers where disabled=1")" limit,limit; consistent cut
check_limits >/dev/null; is "same month" "$(q "select count(*) from peers where disabled=1")" 2
q "update peers set period_start=strftime('%s','now','start of month')-1"; check_limits >/dev/null
is "new month" "$(q "select name||disabled||total_rx_bytes from peers where name in ('kid','cap') order by name" | xargs)" "cap11073741824 kid00"; consistent "new month"
is "history" "$(q "select peer_name||rx_bytes from historical_usage")" kid1073741824
q "update peers set total_rx_bytes=5 where name='kid'"; check_limits >/dev/null; is "once a month" "$(q "select total_rx_bytes from peers where name='kid'")" 5
peer_set_limit cap 1 monthly; check_limits >/dev/null; is "switch keeps usage" "$(q "select disabled||total_rx_bytes from peers where name='cap'")" 11073741824
yes_ "limit only" peer_set_limit cap 2; is "period kept, back on" "$(q "select limit_period||disabled from peers where name='cap'")" monthly0; no_ "bad period" peer_set_limit cap 2 daily

# a v1.0.4 database gets the columns
rm -f $DB_PATH*; sqlite3 $DB_PATH "CREATE TABLE peers (id INTEGER PRIMARY KEY, name TEXT UNIQUE NOT NULL, public_key TEXT UNIQUE NOT NULL, encrypted_private_key TEXT NOT NULL, allowed_ips TEXT NOT NULL); INSERT INTO peers VALUES (1,'old','K','','10.100.0.9/32');"
ensure_db_init >/dev/null; is "old row" "$(q "select limit_period||coalesce(client_routes,'-') from peers")" total-
finish
