#!/bin/sh
# Runs at container start: picks the LAN or HTTPS server block and sets the ports.
set -e
port="${API_PORT:-8766}"
case "$port" in *[!0-9]*) echo "Invalid API_PORT: $port" >&2; exit 1 ;; esac

mode=lan
[ "$NGINX_MODE" = "https" ] && mode=https

cp "/etc/nginx/samnet/$mode.conf" /etc/nginx/conf.d/default.conf

# LAN mode can move off port 80 to run next to another web server.
# HTTPS mode keeps 80 and 443: Let's Encrypt checks port 80.
ui_port=80
if [ "$mode" = "lan" ]; then
    case "${UI_PORT:-80}" in
        *[!0-9]* | 0* | ??????*) valid=no ;;
        *) valid=yes; [ "${UI_PORT:-80}" -le 65535 ] || valid=no ;;
    esac
    if [ "$valid" = "yes" ]; then
        ui_port="${UI_PORT:-80}"
    else
        echo "Invalid UI_PORT: $UI_PORT. Using 80." >&2
    fi
    sed -i "s/listen 80;/listen $ui_port;/" /etc/nginx/conf.d/default.conf
fi

sed -i "s/127\.0\.0\.1:[0-9]*/127.0.0.1:$port/" /etc/nginx/samnet/app.conf
echo "SamNet UI: $mode mode, port $ui_port, API port $port"
