# A server for tests: fake systemd, docker and package manager, real wg and nft.
# stub NAME BODY: a command on the PATH
stub() { printf '#!/bin/bash\n%s\n' "$2" > "/usr/local/bin/$1"; chmod +x "/usr/local/bin/$1"; hash -r; }
# listen_as NAME tcp|udp ADDR PORT: a program with that name uses the port
listen_as() {
    ln -sf "$(realpath "$(command -v python3)")" "/usr/local/bin/$1"
    "/usr/local/bin/$1" -c 'import socket,sys,time
s=socket.socket(socket.AF_INET, socket.SOCK_STREAM if sys.argv[1]=="tcp" else socket.SOCK_DGRAM)
s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1); s.bind((sys.argv[2], int(sys.argv[3])))
if sys.argv[1]=="tcp": s.listen()
time.sleep(600)' "$2" "$3" "$4" & disown
    for _ in {1..50}; do ss -Hlntu "sport = :$4" | grep -q . && return; sleep 0.1; done; echo "listener on $4 did not start"
}
listen() { listen_as listener "$@"; }
stop_listener() { pkill -f "/usr/local/bin/$1 " ; sleep 0.2; }

mkdir -p /run/systemd/system /etc/cron.d /etc/systemd/system /root /etc/sysctl.d
stub systemctl 'echo "$*" >> /tmp/systemctl
case "$*" in
    "is-active"*ssh.socket) exit 3 ;;
    "is-active"*wg-quick@wg0) wg show wg0 &>/dev/null; exit ;;
    *"restart wg-quick@wg0"|*"start wg-quick@wg0")
        [[ ! -e /tmp/wg-broken ]] || exit 1
        wg show wg0 &>/dev/null && wg-quick down wg0 &>/dev/null; wg-quick up wg0 >/tmp/wgq 2>&1 ;;
    "stop wg-quick@wg0"|"disable --now wg-quick@wg0") wg-quick down wg0 &>/dev/null; exit 0 ;;
    "restart samnet-firewall.service") /etc/samnet/firewall.sh up ;;
esac'
stub journalctl 'cat /tmp/wgq 2>/dev/null'
stub cron 'exit 0'

# Fake docker. A container is a small web server on the port from its environment.
# /tmp/dk/fail-build-NAME, fail-run-NAME: make that step fail. /tmp/dk/published: other containers.
mkdir -p /tmp/dk/img /tmp/dk/ct
cat > /tmp/dk/web.py <<'P'
import http.server, sys, threading, time
class H(http.server.BaseHTTPRequestHandler):
    def do_GET(s): s.send_response(200); s.end_headers(); s.wfile.write(sys.argv[1].encode())
    def log_message(s, *a): pass
for p in sys.argv[3:]: threading.Thread(target=http.server.HTTPServer((sys.argv[2], int(p)), H).serve_forever).start()
P
ln -sf "$(realpath "$(command -v python3)")" /usr/local/bin/nginx; ln -sf /usr/local/bin/nginx /usr/local/bin/api
stub docker 'D=/tmp/dk; echo "$*" >> $D/log; last="${!#}"
alive() { [[ -s $D/ct/$1/pid ]] && kill -0 "$(cat $D/ct/$1/pid)" 2>/dev/null; }
boot() {
    local n=${1%-old} prog=api ports host=127.0.0.1; ports=$(sed -n s/^PORT=//p $D/ct/$1/env)
    [[ $n == samnet-wg-api ]] || { prog=nginx; ports=$(sed -n s/^UI_PORT=//p $D/ct/$1/env); host=0.0.0.0; }
    [[ ! -e $D/fail-run-$n ]] || return 0
    setsid /usr/local/bin/$prog $D/web.py "$(cat $D/ct/$1/image)" $host $ports </dev/null >/dev/null 2>&1 & echo $! > $D/ct/$1/pid
}
halt() { alive $1 && kill -9 "$(cat $D/ct/$1/pid)"; rm -f $D/ct/$1/pid; sleep 0.1; }
case "$1" in
    info) [[ ! -e $D/down ]] ;;
    --version) echo "Docker version 28" ;;
    build) for x in "$@"; do [[ $x == samnet-wg/*:latest ]] && n=$x; done; n=${n#*/}; n=${n%:*}
        [[ -f $last/Dockerfile ]] || { echo "no Dockerfile in $last"; exit 1; }
        [[ ! -e $D/fail-build-$n ]] || { echo "lookup registry-1.docker.io: no such host"; exit 1; }
        echo "$n-$(date +%s%N)" > $D/img/$n ;;
    image) [[ $2 != inspect ]] || { n=${last#*/}; [[ -e $D/img/${n%:*} ]]; } ;;
    container) [[ -d $D/ct/$3 ]] ;;
    inspect) [[ -d $D/ct/$last ]] || exit 1
        case "$3" in *Pid*) alive $last && cat $D/ct/$last/pid || echo 0 ;; *Restarting*) alive $last && echo false0 || echo true5 ;; *Running*) alive $last && echo true || echo false ;; esac ;;
    run) shift; n=""; args=("$@"); for ((i=0; i<$#; i++)); do [[ ${args[i]} == --name ]] && n=${args[i+1]}; done
        [[ ! -d $D/ct/$n ]] || { echo "name in use" >&2; exit 125; }
        mkdir $D/ct/$n; for ((i=0; i<$#; i++)); do [[ ${args[i]} == -e ]] && echo "${args[i+1]}" >> $D/ct/$n/env; done
        m=${last#*/}; cat $D/img/${m%:*} > $D/ct/$n/image; echo "$*" > $D/ct/$n/args; boot $n ;;
    stop) halt $last ;;
    start) boot $last ;;
    rename) mv $D/ct/$2 $D/ct/$3 ;;
    rm) halt $last; rm -rf "${D:?}/ct/${last:?}" ;;
    logs) echo "fake log: cannot start" ;;
    ps) for c in $D/ct/*; do n=${c##*/}; [[ -d $c ]] && alive $n && echo $n; done; cat $D/published 2>/dev/null ;;
    exec) alive $2 || exit 1; sqlite3 /var/lib/samnet-wg/samnet.db ".timeout 5000" "INSERT OR REPLACE INTO users (username,password_hash,role) VALUES (\"$5\",\"$7\",\"admin\")" ;;
esac'
ct_args() { cat "/tmp/dk/ct/$1/args" 2>/dev/null; }
# A clean server again, without the files of the last test
clean_host() {
    pkill -f /tmp/dk/web.py; pkill -x listener; rm -rf /tmp/dk/ct/* /tmp/dk/img/* /tmp/dk/fail-* /tmp/dk/published /tmp/dk/log /tmp/dk/down
    ip link del wg0 2>/dev/null; nft flush ruleset
    rm -rf /var/lib/samnet-wg /etc/wireguard /opt/samnet /etc/samnet /etc/samnet-ports.nft /etc/cron.d/* /etc/systemd/system/* /root/.samnet* /tmp/wg-broken /etc/letsencrypt
    : > /tmp/systemctl
}
