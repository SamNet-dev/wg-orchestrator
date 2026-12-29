# Drives samnet.sh screens on a real terminal (expect). Docker, systemd and the
# functions that need them are replaced; every call to them is written to $CALLS.
CALLS=/tmp/calls; S=/tmp/state; mkdir -p $S
cat > /tmp/fakes.sh <<'E'
call() { echo "$*" >> /tmp/calls; }
docker() {
    case "$1 ${2:-}" in
        "ps "*) cat /tmp/state/containers 2>/dev/null; return 0 ;;
        "info "*) [[ ! -e /tmp/state/no_docker ]]; return ;;
        "image "*) [[ -e /tmp/state/images ]]; return ;;
        "inspect "*) echo PORT=8766; return ;;
    esac
    call "docker $*"
    case "$1" in
        stop) sed -i "/^$2\$/d" /tmp/state/containers; return 0 ;;
        restart) grep -qx "$2" /tmp/state/containers ;;
        logs) echo "api log token=supersecret peer from 198.51.100.77" ;;
    esac
}
systemctl() { call "systemctl $*"; }
journalctl() { echo "journal line"; }
sysctl() { echo 1; }
curl() { [[ "$*" == *github.com* ]] && return 0; [[ -e /tmp/state/api_up ]] || return 7; [[ "$*" == *time_total* ]] && echo 0.001; return 0; }
hostname() { echo 192.168.1.5; }
build_images() { call build_images; [[ ! -e /tmp/state/build_fails ]] && touch /tmp/state/images; }
build_image() { call "build_image $1"; [[ ! -e /tmp/state/build_fails ]] && touch /tmp/state/images; }
ensure_docker() { :; }
start_api_container() { call start_api_container; echo samnet-wg-api >> /tmp/state/containers; touch /tmp/state/api_up; }
start_ui_container() { call "start_ui_container $(db_get_config web_ui_enabled) $(db_get_config web_ui_mode)"; [[ ! -e /tmp/state/ui_fails ]] && echo samnet-wg-ui >> /tmp/state/containers; }
apply_firewall() { call "apply_firewall $(db_get_config web_ui_enabled)"; nft add table ip samnet-nat; }
ensure_system_integration() { call ensure_system_integration; }
ensure_wg_up() { call ensure_wg_up; ip link add wg0 type wireguard && wg setconf wg0 <(wg-quick strip wg0) && ip link set wg0 up; }
setup_https() { call "setup_https $1 $2"; [[ -e /tmp/state/cert ]] || return 1; mkdir -p /etc/letsencrypt/live/samnet-wg; echo x > /etc/letsencrypt/live/samnet-wg/fullchain.pem; db_set_config ssl_domain "$1"; }
do_install() { call do_install; }
screen_install() { call screen_install; }
E
cat > /tmp/scr.sh <<E
source $SRC/samnet.sh; trap - INT TERM EXIT ERR; init_colors; source /tmp/fakes.sh
"\$@"; echo "SCREEN_END rc=\$?"
E
cat > /tmp/drive.exp <<'E'
log_user 1
set timeout 12
set stty_init "rows 50 cols 120"
set fn [lindex $argv 0]
eval spawn -noecho bash /tmp/scr.sh $fn
foreach {pat key} [lrange $argv 1 end] {
    expect {
        -ex $pat {}
        eof { puts "\nDRIVE_FAIL: ended before <$pat>"; exit 1 }
        timeout { puts "\nDRIVE_FAIL: never saw <$pat>"; exit 1 }
    }
    after 60
    send -- [subst -nocommands -novariables $key]
}
expect {
    -ex SCREEN_END { expect eof }
    eof { puts "\nDRIVE_FAIL: no end" }
    timeout { puts "\nDRIVE_FAIL: does not end" }
}
E
# scr "FUNCTION ARGS" [TEXT KEYS]...  waits for TEXT, then types KEYS. Output in $OUT.
scr() {
    : > $CALLS
    OUT=$(TERM=xterm expect /tmp/drive.exp "$@" 2>&1 | tr -d '\r' | sed 's/\x1b\[[0-9;?]*[A-Za-z]//g')
    if grep -q DRIVE_FAIL <<< "$OUT"; then bad "$1: $(grep DRIVE_FAIL <<< "$OUT")"; tail -12 <<< "$OUT"; else ok; fi
}
has()    { if grep -qF -- "$2" <<< "$OUT"; then ok; else bad "$1: no [$2]"; tail -12 <<< "$OUT"; fi; }
hasnt()  { if grep -qF -- "$2" <<< "$OUT"; then bad "$1: unexpected [$2]"; else ok; fi; }
called() { yes_ "$1: called $2" grep -q "^$2" $CALLS; }
uncalled() { no_ "$1: must not call $2" grep -q "^$2" $CALLS; }
# everything a peer change may touch, to prove that a refused action changed nothing
snap() { { q "select name,public_key,allowed_ips,disabled,data_limit_gb,expires_at from peers order by id; select * from system_config order by key" 2>&1; cat "$WG_CONF"; ls "$CLIENT_DIR"; wg show wg0 allowed-ips | sort; nft list ruleset; } | md5sum; }
