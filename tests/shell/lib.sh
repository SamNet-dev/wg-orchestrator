# Shared helpers. These tests change WireGuard and /etc, so they only run in a container.
[[ -f /.dockerenv ]] || { echo "Run through tests/run.sh (needs a container)"; exit 2; }
SRC="${SRC:-/src}"
PASS=0 FAIL=0
ok()   { PASS=$((PASS+1)); }
bad()  { FAIL=$((FAIL+1)); echo "  FAIL: $1"; }
is()   { if [[ "$2" == "$3" ]]; then ok; else bad "$1: expected [$3], got [$2]"; fi; }
yes_() { local m="$1"; shift; if "$@"; then ok; else bad "$m"; fi; }
no_()  { local m="$1"; shift; if "$@"; then bad "$m"; else ok; fi; }
finish() { echo "$(basename "$0"): $PASS passed, $FAIL failed"; [[ $FAIL -eq 0 ]]; }

load_samnet() {
    # shellcheck disable=SC1090
    source "$SRC/samnet.sh"; init_colors >/dev/null 2>&1; trap - INT TERM EXIT ERR
}
# fresh CIDR: empty system with wg0 up
fresh() {
    ip link del wg0 2>/dev/null
    rm -rf /var/lib/samnet-wg /etc/wireguard /opt/samnet/clients /etc/samnet
    mkdir -p /etc/wireguard /opt/samnet/clients
    ensure_db_init >/dev/null
    db_set_config subnet_cidr "${1:-10.100.0.0/24}"; db_set_config listen_port 51820; db_set_config wan_ip 203.0.113.9
    gen_server_keys >/dev/null; write_wg_conf
    up
}
up() { ip link add wg0 type wireguard; wg setconf wg0 <(wg-quick strip wg0); ip addr add "$(conf_get "$WG_CONF" Address)" dev wg0; ip link set wg0 up; }
restart_wg() { ip link del wg0; up; }
q() { sqlite3 "$DB_PATH" "$1"; }
# every enabled DB peer, and nothing else, must be in wg0.conf and on the interface
consistent() {
    local want conf live
    want=$(q "select public_key from peers where disabled=0" | sort)
    conf=$(awk '/^PublicKey/{print $3}' "$WG_CONF" | sort); live=$(wg show wg0 peers | sort)
    is "$1: wg0.conf" "$conf" "$want"; is "$1: live" "$live" "$want"
    wg-quick strip wg0 >/tmp/s && yes_ "$1: conf parses" wg setconf wg0 /tmp/s
}
