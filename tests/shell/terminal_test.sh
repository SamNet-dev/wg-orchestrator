#!/bin/bash
# Keys, Ctrl-C, signals, closed input, and the state of the terminal afterwards.
. "$(dirname "$0")/lib.sh"
export TERM=xterm; mkdir -p /opt/samnet; S=/opt/samnet/samnet.sh
printf '#!/bin/bash\nexit 0\n' | tee /usr/local/bin/systemctl > /usr/local/bin/modprobe; chmod +x /usr/local/bin/*
# The program itself, with the parts that need a real system replaced
sed '/^# Tests source this file/i ensure_system_integration() { :; }\ncheck_for_updates_silent() { :; }\ncurl() { return 7; }' "$SRC/samnet.sh" > $S; chmod +x $S
( load_samnet; fresh; ip link del wg0 ) >/dev/null 2>&1

cat > /tmp/t.exp <<'X'
set timeout 15
log_user 0
proc shell {} { global spawn_id; spawn bash --norc --noprofile; send "stty rows 45 cols 120; PS1='SH>'; echo RE''ADY\r"; expect READY; expect "SH>" }
proc echo_state {} { global spawn_id; send "stty -a | tr ' ;' '\\n' | grep -x -- '-*echo' | sed 's/^/ST_/'; echo DO''NE\r"; expect -re {ST_(-?echo)} ; set r $expect_out(1,string); expect DONE; return $r }
proc menu {} { global spawn_id; send "$::S\r"; expect "Press any key"; send "x"; expect "CLIENT GUIDE"; expect "Quit"; sleep 0.5 }
proc check {name got want} { if {$got eq $want} { puts "OK" } else { puts "BAD $name: expected $want, got $got" } }
# after the program should have ended: right exit code, and typing is visible again
proc ended {name want} {
    global spawn_id
    expect -brace { "SH>" {} timeout { puts "BAD $name: still running"; return } }
    sleep 0.2; send "echo RC''=\$?\r"
    expect -re {RC=(\d+)} {} timeout { puts "BAD $name: the first key typed afterwards was lost"; return }
    check $name $expect_out(1,string) $want; expect "SH>"
    check "echo after $name" [echo_state] echo; expect "SH>"
}
set S [lindex $argv 0]
shell; menu; send "\003"; ended "Ctrl-C at the menu" 130
foreach {sig rc} {TERM 143 HUP 129} { menu; exec sh -c "kill -$sig \$(cat /var/run/samnet-cli.lock)"; ended "SIG$sig at the menu" $rc }
# a second session is refused, a dead one does not block
menu; set first $spawn_id
shell; send "$S\r"; expect -brace { "Another session" { puts OK } "Press any key" { puts "BAD second session allowed" } timeout { puts "BAD second session: no answer" } }
set spawn_id $first; exec sh -c {kill -KILL $(cat /var/run/samnet-cli.lock)}; expect "SH>"; send "\r"; sleep 0.3; send "stty sane\r"; expect "SH>"; sleep 0.3
menu; puts OK
# arrows do nothing at the menu ("B" would go back, "D" and "A" are commands elsewhere)
send "3"; expect "Peer Management"; sleep 0.5
foreach k {"\033\[A" "\033\[B" "\033\[C" "\033\[D" "\033OD" "\033\[1;5D" "\033\[3~"} { send $k; sleep 0.4 }
expect -brace { "CLIENT GUIDE" { puts "BAD an arrow key left the screen" } "Enable/Disable Peer" { puts "BAD left arrow opened Enable/Disable" } -timeout 1 timeout { puts OK } }
send "\033"; expect -brace { "CLIENT GUIDE" { puts OK } timeout { puts "BAD Esc does not go back" } }
# Ctrl-C inside a text prompt
send "3"; expect "Peer Management"; sleep 0.5; send "7"; expect "Option"; sleep 0.3; send "\003"
ended "Ctrl-C in a prompt" 130
menu; send "q"; ended "q" 0
X
while IFS= read -r l; do if [[ "$l" == OK* ]]; then ok; else bad "${l#BAD }"; fi; done < <(timeout 150 expect /tmp/t.exp $S 2>&1)
is "all terminal checks ran" "$PASS" 14

# closed input must end the program instead of looping
sed -i 's/if \[\[ ! -t 0 \]\]; then/if false; then/' $S    # main refuses a pipe; here it stands for a lost terminal
for keys in "" "x" "x3" "x37" "x2"; do
    rc=$( { printf "$keys" | timeout 20 $S >/tmp/o 2>&1; echo ${PIPESTATUS[1]}; } 2>/dev/null )
    is "input ends after '$keys'" $rc 129; yes_ "no redraw loop after '$keys'" test "$(stat -c %s /tmp/o)" -lt 200000
done
ls /tmp/samnet-syntax.tmp 2>/dev/null && bad "fixed name in /tmp"

load_samnet
g() { printf "$1" | { ui_get_key "${2:-}"; echo "$?:$KEY"; }; }
is "key" "$(g a)" 0:a; is "enter" "$(g '\n')" 0:; is "end" "$(g '')" 2:; is "esc" "$(g '\033')" $'0:\e'
is "up" "$(g '\033[A')" 0:UP; is "left ss3" "$(g '\033OD')" 0:LEFT; is "delete" "$(g '\033[3~')" 0:OTHER; is "ctrl-left" "$(g '\033[1;5D')" 0:LEFT; is "alt-b" "$(g '\033b')" 0:OTHER
is "nothing is left behind" "$(printf '\033[Ay' | { ui_get_key; ui_get_key; echo "$KEY"; })" y
is "timeout" "$(sleep 2 | { ui_get_key 0.2; echo $?; })" 1
is "prompt" "$(printf 'ab\n' | ui_prompt L def 2>/dev/null)" ab; is "prompt default" "$(echo | ui_prompt L def 2>/dev/null)" def
is "prompt without newline" "$(printf 'ab' | ui_prompt L 2>/dev/null)" ab; is "prompt with arrows" "$(printf 'a\033[Db\n' | ui_prompt L 2>/dev/null)" ab
yes_ "confirm y" ui_confirm q >/dev/null <<< y; no_ "confirm n" ui_confirm q >/dev/null <<< n; no_ "confirm arrow" ui_confirm q >/dev/null <<< $'\e[A'; no_ "confirm end" ui_confirm q >/dev/null </dev/null
sed 's/^main() {/if then/' $S > /tmp/cut.sh; no_ "damaged script stops" bash /tmp/cut.sh --version
finish
