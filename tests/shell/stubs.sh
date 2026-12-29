# systemctl and docker for tests: units start wg-quick, the "API container" is a
# process that keeps the database open in WAL mode, as the real API does.
mkdir -p /stub; export PATH="/stub:$PATH"
cat > /stub/systemctl <<'S'
#!/bin/bash
echo "systemctl $*" >> /tmp/calls
case "$*" in
    *"wg-quick@wg0"*) case "$*" in
        *is-active*) wg show wg0 &>/dev/null ;;
        *start*) [[ -e /tmp/wg-broken ]] && exit 1; wg show wg0 &>/dev/null || wg-quick up wg0 &>/dev/null ;;
        *stop*|*--now*) wg show wg0 &>/dev/null && wg-quick down wg0 &>/dev/null; exit 0 ;;
    esac ;;
    *is-active*) exit 3 ;;
esac
S
cat > /stub/fake_api.py <<'S'
import http.server, sqlite3, os
c = sqlite3.connect('/var/lib/samnet-wg/samnet.db', isolation_level=None); c.execute('PRAGMA journal_mode=WAL'); c.execute('select count(*) from peers').fetchone()
class H(http.server.BaseHTTPRequestHandler):
    def do_GET(s): s.send_response(200); s.end_headers(); s.wfile.write(b'ok')
    def log_message(s, *a): pass
http.server.ThreadingHTTPServer.allow_reuse_address = True
http.server.HTTPServer.server_bind = lambda s: __import__('socketserver').TCPServer.server_bind(s)
http.server.ThreadingHTTPServer(('127.0.0.1', 8766), H).serve_forever()
S
cat > /stub/docker <<'S'
#!/bin/bash
echo "docker $*" >> /tmp/calls
run() { [[ -s /tmp/api.pid ]] && kill -0 "$(cat /tmp/api.pid)" 2>/dev/null; }
[[ -e /tmp/api-deployed ]] || case "$1" in ps|images|network) exit 0 ;; *) exit 1 ;; esac
case "$1" in
    ps) if [[ "$*" == *-aq* ]]; then echo abc; elif run; then echo samnet-wg-api; fi ;;
    inspect) exit 0 ;;
    start) run || { setsid python3 /stub/fake_api.py >/dev/null 2>&1 & echo $! > /tmp/api.pid; } ;;
    # killed hard: the worst case, everything stays in the -wal file
    stop) run && kill -9 "$(cat /tmp/api.pid)"; sleep 0.2 ;;
    rm) [[ -e /tmp/docker-stuck ]] && exit 1; run && kill -9 "$(cat /tmp/api.pid)"; rm -f /tmp/api-deployed ;;
esac
exit 0
S
chmod +x /stub/systemctl /stub/docker
api_deploy() { touch /tmp/api-deployed; docker start x; for _ in $(seq 30); do curl -s 127.0.0.1:8766 >/dev/null && return; sleep 0.1; done; }
