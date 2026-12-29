#!/bin/bash
# Status screens: names in the traffic list, health check, main menu entries, end of input.
. "$(dirname "$0")/lib.sh"; load_samnet; . "$(dirname "$0")/stubs.sh"
fresh; peer_add_core alice; peer_add_core "bob-with-a-long-name-of-32-char"; hp=$(wg genkey | wg pubkey); wg set wg0 peer "$hp" allowed-ips 10.100.0.77/32
A=$(peer_pubkey alice); now=$(date +%s)
wg() { if [[ "$*" == "show wg0 dump" ]]; then printf 'priv\tpub\t51820\toff\n%s\t(none)\t(none)\t10.100.0.2/32\t%s\t2048\t3221225472\t25\n%s\t(none)\t(none)\t10.100.0.77/32\t0\t5\t0\toff\n' "$A" "$((now-61))" "$hp"
       for i in $(seq "${MANY:-0}"); do printf 'K%s=\t(none)\t(none)\t10.1.0.1/32\t0\t1\t1\toff\n' "$i"; done; else command wg "$@"; fi; }
out=$(show_traffic_stats </dev/null)
is "name and sizes" "$(grep -oE 'alice.*' <<< "$out" | tr -s ' ')" "alice 2.0 KiB 3.0 GiB 1m ago"
is "unknown peer" "$(grep -c "${hp:0:10}\.\.\." <<< "$out")" 1; is "total" "$(grep -c 'TOTAL (2 peers)' <<< "$out")" 1
is "stops at end of input" "$(grep -c 'PEER  ' <<< "$out")" 1
MANY=300 out=$(MANY=300 show_traffic_stats </dev/null); yes_ "long list is cut" grep -q 'and 292 more' <<< "$out"; is "busiest first" "$(grep -A1 'PEER  ' <<< "$out" | tail -1 | awk '{print $1}')" alice
unset -f wg
# health check: all good, then broken
{ echo 1 > /proc/sys/net/ipv4/ip_forward; } 2>/dev/null; fwd=$(cat /proc/sys/net/ipv4/ip_forward)
nft 'add table ip samnet-nat; add chain ip samnet-nat postrouting { type nat hook postrouting priority 100; }; add rule ip samnet-nat postrouting oifname "eth0" masquerade'
api_deploy; out=$(echo | check_health)
is "healthy: checks failed" "$(grep -c '✗' <<< "$out")" $((1 - fwd)); yes_ "healthy: API" grep -q '✓.*API' <<< "$out"; yes_ "healthy: NAT" grep -q '✓.*NAT' <<< "$out"
nft delete table ip samnet-nat; rm /tmp/api-deployed; ip link del wg0; out=$(echo | check_health)
yes_ "down: wg" grep -q '✗.*wg0 is down' <<< "$out"; yes_ "down: NAT" grep -q '✗.*NAT' <<< "$out"; yes_ "API missing is a warning" grep -q '⚠.*API' <<< "$out"; up
kill -9 "$(cat /tmp/api.pid)"
# every function named in a menu exists
for f in $(sed -nE 's/^ +[^ ]+\) +([a-z_]+)( ?;.*)?$/\1/p' "$SRC/samnet.sh" | grep _ | sort -u); do yes_ "menu target $f" declare -F "$f" >/dev/null; done
# the real program in a terminal
cat > /tmp/m.exp <<'X'
set timeout 15
log_user 0
spawn -noecho env TERM=xterm bash $env(SRC)/samnet.sh
proc want {p what} { expect { 
 -re $p { puts "ok $what" }
 timeout { puts "MISSING $what"; exit 1 }
 eof { puts "ENDED at $what"; exit 1 } } ; sleep 0.3 }
want "Press any key" start; send " "
want "SUBNET:.*10.100.0.0/24.*PEERS.*2.*SHORTCUTS" menu
send "4"; want "Audit Log" security; send "b"; want SHORTCUTS back
send "5"; want "Health Check" observability; send "2"; want "alice" traffic; send "b"; want "Health Check" "traffic back"; send "b"; want SHORTCUTS back
send "7"; want "samnet.db" about; send "b"; want SHORTCUTS back
send "h"; want "reset-password" help; send "b"; want SHORTCUTS back
send "9"; want "platform" guide; send "\033"; want SHORTCUTS "guide back"
send "8"; want "backup first" uninstall; send "n\r"; want "Type UNINSTALL" confirm; send "no\r"; want "Nothing was removed" cancel; send " "; want SHORTCUTS back
send "\033\[A"; sleep 0.2; send "\033\[A\r"; want "Create a backup first" "arrow up twice opens 8"; send "n\r"; want "Type UNINSTALL" confirm; send "no\r"; want "Nothing was removed" cancel; send " "; want SHORTCUTS back
send "r"; sleep 0.3; send "\r\033\[C\033\[D4"; want "Audit Log" "Enter and side arrows do nothing"; send "b"; want SHORTCUTS back
send "q"; expect eof; puts "ok quit"
X
export SRC; out=$(expect /tmp/m.exp); is "menu walk" "$(grep -v '^ok' <<< "$out")" ""; yes_ "quit reached" grep -q 'ok quit' <<< "$out"
no_ "no author placeholder" grep -qE '\$\{?(AUTHOR|WEBSITE)' <(declare -f main_menu show_about_screen)
finish
