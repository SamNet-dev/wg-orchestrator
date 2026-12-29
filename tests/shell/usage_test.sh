#!/bin/bash
# Usage counters survive restarts, disabling and upgrades. Uses a stubbed `wg show transfer`.
. "$(dirname "$0")/lib.sh"; load_samnet; fresh
declare -A T
wg() { if [[ "$*" == "show wg0 transfer" ]]; then for k in "${!T[@]}"; do printf '%s\t%s\n' "$k" "${T[$k]}"; done; else command wg "$@"; fi; }
use() { q "select total_rx_bytes||','||total_tx_bytes from peers where name='$1'"; }
peer_add_core a; peer_add_core b; A=$(peer_pubkey a); B=$(peer_pubkey b)
T[$A]=$'100\t10'; T[$B]=$'5\t5'; usage_collect; usage_collect; is "counted once" "$(use a)" 100,10
T[$A]=$'150\t30'; usage_collect; is "grows" "$(use a)" 150,30
T[$A]=$'20\t1'; usage_collect; is "restart adds" "$(use a)" 170,31
is "b not mixed" "$(use b)" 5,5
peer_set_enabled a 0; is "disable keeps" "$(use a)" 170,31; unset "T[$A]"
peer_set_enabled a 1; T[$A]=$'500\t0'; usage_collect; is "after enable" "$(use a)" 670,31
# limits
GB=1073741824; T[$A]=$"$((2*GB))"$'\t0'; peer_set_limit a 1; check_limits >/dev/null
is "blocked" "$(q "select disabled||disabled_reason from peers where name='a'")" 1limit; consistent "blocked"
unset "T[$A]"; peer_set_limit a 1; is "still blocked" "$(q "select disabled from peers where name='a'")" 1
peer_set_limit a 50; is "raised limit unblocks" "$(q "select disabled from peers where name='a'")" 0; consistent unblocked
peer_set_enabled a 0; peer_set_limit a 0; is "manual stays off" "$(q "select disabled from peers where name='a'")" 1
no_ "bad limit" peer_set_limit a 99999999999; no_ "bad limit" peer_set_limit a 0.5
peer_usage_reset b; is reset "$(use b)" 0,0; usage_collect; is "reset stays" "$(use b)" 0,0
T[$B]=$'15\t5'; usage_collect; is "reset then use" "$(use b)" 10,0
# expiry
now=$(date +%s); peer_add_core old1 "" $((now-5)); peer_add_core new1 "" $((now+500)); check_expiry >/dev/null
is "expired" "$(q "select group_concat(name) from peers where name like '%1'")" new1; consistent expiry
# upgrade from the v1.0.4 meaning
q "delete from system_config where key='usage_v2'; update peers set total_rx_bytes=1000, rx_bytes=15, total_tx_bytes=0, tx_bytes=5 where name='b'"
ensure_db_init >/dev/null; is "converted" "$(use b)" 1015,5; ensure_db_init >/dev/null; is "converted once" "$(use b)" 1015,5
usage_collect; is "no double count" "$(use b)" 1015,5
finish
