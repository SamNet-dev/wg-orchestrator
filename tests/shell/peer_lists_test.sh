#!/bin/bash
# The same screens on a real terminal, with 240 peers.
. "$(dirname "$0")/lib.sh"; load_samnet; fresh 10.100.0.0/22
wg_keys() { python3 - <<P
import os,base64
for i in range(1,241):
    k=base64.b64encode(os.urandom(32)).decode()
    print("p%03d|%s|10.100.%d.%d"%(i,k,i//250,i%250+2))
P
}
wg_keys | while IFS='|' read -r n k ip; do
    echo "INSERT INTO peers(name,public_key,encrypted_private_key,allowed_ips,total_rx_bytes) VALUES('$n','$k','','$ip/32',${n#p}*1000);"
    printf '[Interface]\nPrivateKey = %s\nAddress = %s/32\n' "$k" "$ip" > "$CLIENT_DIR/$n.conf"
done | sqlite3 "$DB_PATH"
write_wg_conf; wg_apply; is "240 live" "$(wg show wg0 peers | wc -l)" 240
timed() { local t0 t1 max=$1; shift; t0=$(date +%s%N); "$@" >/dev/null 2>&1; t1=$(( ($(date +%s%N) - t0) / 1000000 )); if (( t1 < max )); then ok; else bad "$* took ${t1} ms (max $max)"; fi; }
ui_prompt() { echo q; }
for f in list_peers_screen set_data_limit_wizard remove_bulk_peers_wizard; do timed 3000 $f < <(printf q); done; timed 3000 view_usage_screen < <(printf q)
cat > /tmp/scr.sh <<E
source $SRC/samnet.sh; trap - INT TERM EXIT ERR; init_colors; export TERM=xterm
\$1; echo SCREEN_END
E
cat > /tmp/t.exp <<'E'
set timeout 10; log_user 0; match_max 60000; set stty_init "rows 24 cols 80"
# need WHAT TEXT...: the texts must appear in this order
proc need {what args} { foreach t $args { expect -ex $t {} timeout { puts "MISSING $what: $t"; exit 1 } eof { puts "CLOSED at $what: $t"; exit 1 } } }
proc scr {f} { global spawn_id; spawn bash /tmp/scr.sh $f }
# 14 rows per page on 24 lines
scr list_peers_screen
need first "page 1 of 18" p014 "Number" ": "; send "1 2\r"
need typo "page 1 of 18" "Invalid selection" "Number" ": "; send "08\r"
need details "Peer: p008" 10.100.0.10 "Delete" "in brackets"; send "b"
need back "page 1 of 18" "Number" ": "; send "n"
need next "page 2 of 18" p015 "Number" ": "; send "p"
need prev "page 1 of 18" "Number" ": "; send "240\r"
need far "Peer: p240" "in brackets"; send "1"
need qr "█" "Q to close"; send "q"
need afterqr "Peer: p240" "in brackets"; send "b"
# arrows: mark, wrap to the end, open; search; Esc clears the line first
need list "page 1 of 18" "Number" ": "; send "\r\033\[B\033\[B\r"
need arrow "Peer: p002" "in brackets"; send "\033\[B\033\[B\033\[B"; sleep 0.3; send "\r"
need submenu "Expires" ": "; send "\r"
need back2 "Peer: p002" "in brackets"; send "b"
need list "page 1 of 18" "Number" ": "; send "/P23\r"
need search "(10 of 240 with 'P23', page 1 of 1)" p230 p239 "Number" ": "; send "/\r"
need all "(240, page 1 of 18)" "Number" ": "; send "7\033"; sleep 0.4; send "9\r"
need esc "Peer: p009" "in brackets"; send "b"
need list "page 1 of 18" "Number" ": "; send "b"
need end SCREEN_END; catch { expect eof }; catch { wait }
scr view_usage_screen
need table "page 1 of 20" p001 "Back"; send "g"
need graph "most used first" p240 234.4KB "█" "Back"; send "\033\[C"
need arrow "page 2 of 20" "Back"; send "h"
need hist "Deleted Peers" "Action" ": "; send "q\r"
need usage "Usage per Peer" "Back"; send "\033"
need end SCREEN_END; catch { expect eof }; catch { wait }
# all 40 matches are shown over several pages before the question
scr remove_peers_regex_wizard
need intro "regular expression, not a wildcard" "Pattern" ": "; send "^p0\[1-4\]\r"
need page1 "Delete 40" p010 p024 "25 more"; send " "
need page2 p025 p039 "10 more"; send " "
need page3 p040 p049 permanently "\[y/N\]"; send "y"
need sure "Really delete all 40" "\[y/N\]"; send "y"
need done "Deleted 40 peer" continue; send "x"
need end SCREEN_END; catch { expect eof }; catch { wait }
scr remove_bulk_peers_wizard
need list "(200, page 1" "Numbers" ": "; send "/p23\r"
need search "(10 of 200" "Numbers" ": "; send "all\r"
need only "Delete 10" p230 p239 "y/N"; send "n"
need end SCREEN_END; catch { expect eof }; catch { wait }
scr remove_bulk_peers_wizard
need list "(200, page 1" "Numbers" ": "; send "\033\[B \033\[B "
need marked "2 marked" "Numbers" ": "; send "9\r"
need three "Delete 3" p001 p003 p009 "y/N"; send "n"
need end SCREEN_END; catch { expect eof }; catch { wait }
puts EXPECT_OK
E
is "terminal session" "$(expect /tmp/t.exp 2>&1 | tail -1)" EXPECT_OK
is "200 left" "$(q 'select count(*) from peers')" 200; consistent "after pattern delete"
finish
