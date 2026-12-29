#!/bin/bash
# Starts the built UI image with different settings and checks ports and proxying.
# Usage: services/ui/test-container.sh [image]    Needs docker, curl and openssl.
# Ports are published on 127.0.0.1 only. A stub inside the container stands in for the API.

IMAGE="${1:-samnet-wg/ui:latest}"
NAME="samnet-ui-test-$$"
DOCKER="docker"
docker info >/dev/null 2>&1 || DOCKER="sudo docker"
TMP=$(mktemp -d)
failed=0

cleanup() {
    $DOCKER rm -f "$NAME" >/dev/null 2>&1
    rm -rf "$TMP"
}
trap cleanup EXIT

check() { # name, expected, actual
    if [[ "$2" == "$3" ]]; then
        echo "PASS $1"
    else
        echo "FAIL $1: expected '$2', got '$3'"
        failed=1
    fi
}

# start <container port to publish> [docker options...]
start() {
    local port="$1"
    shift
    $DOCKER rm -f "$NAME" >/dev/null 2>&1
    $DOCKER create --name "$NAME" -p "127.0.0.1::$port" "$@" "$IMAGE" >/dev/null || exit 1
    $DOCKER cp -q "$TMP/stub.conf" "$NAME:/etc/nginx/conf.d/stub.conf"
    $DOCKER cp -q "$TMP/letsencrypt" "$NAME:/etc/letsencrypt"
    $DOCKER start "$NAME" >/dev/null
    find_base "$port"
}

# Docker picks a free host port, and a new one after each restart
find_base() {
    BASE="127.0.0.1:$($DOCKER port "$NAME" "$1/tcp" | sed 's/.*://')"
    for _ in {1..30}; do
        [[ "$(curl -ks -o /dev/null -w '%{http_code}' "$SCHEME://$BASE/")" != "000" ]] && return
        sleep 0.2
    done
}

get() { curl -ks --max-time 5 "$SCHEME://$BASE$1"; }
listening() { $DOCKER exec "$NAME" netstat -ltn | awk '$4 ~ /^0\.0\.0\.0:/ {sub(/.*:/, "", $4); print $4}' | sort -n | xargs; }

check_site() { # label, API port
    local api="${2:-8766}"
    check "$1: / is the app" 1 "$(get / | grep -c '<div id="root">')"
    check "$1: /api/ is proxied" "API on $api: /api/v1/peers" "$(get /api/v1/peers)"
    check "$1: /health/ is proxied" "API on $api: /health/live" "$(get /health/live)"
}

for port in 8766 9000; do
    echo "server { listen 127.0.0.1:$port; location / { return 200 'API on $port: \$request_uri'; } }"
done > "$TMP/stub.conf"
mkdir -p "$TMP/letsencrypt/live/samnet-wg"
openssl req -x509 -newkey rsa:2048 -nodes -days 1 -subj /CN=test \
    -keyout "$TMP/letsencrypt/live/samnet-wg/privkey.pem" \
    -out "$TMP/letsencrypt/live/samnet-wg/fullchain.pem" 2>/dev/null

SCHEME=http
start 80
check "default: port" "80" "$(listening)"
check_site "default"

start 8081 -e UI_PORT=8081
check "UI_PORT=8081: port" "8081" "$(listening)"
check_site "UI_PORT=8081"
$DOCKER restart -t 2 "$NAME" >/dev/null
find_base 8081
check "UI_PORT=8081 after restart: port" "8081" "$(listening)"
check_site "UI_PORT=8081 after restart"

start 65535 -e UI_PORT=65535 -e API_PORT=9000
check "UI_PORT=65535, API_PORT=9000: port" "65535" "$(listening)"
check_site "UI_PORT=65535, API_PORT=9000" 9000

for bad in "" 0 080 65536 99999999999999999999 -1 abc "80 81" "8081;" $'8081\n8082' '*'; do
    start 80 -e "UI_PORT=$bad"
    check "UI_PORT=$(printf %q "$bad") falls back to 80" "80" "$(listening)"
done

SCHEME=https
start 443 -e NGINX_MODE=https -e UI_PORT=8081
check "https mode ignores UI_PORT: ports" "80 443" "$(listening)"
check_site "https mode"

[[ $failed -eq 0 ]] && echo "All passed"
exit $failed
