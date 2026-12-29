#!/bin/bash
# Install, repair, taking over a server, containers. Fake systemd and docker, real WireGuard and nft.
. "$(dirname "$0")/lib.sh"; load_samnet
. "$(dirname "$0")/fake_host.sh"
# A copy of the project, as a download would be
cp -r /src/services /tmp/project-services; mkdir -p /tmp/project; mv /tmp/project-services /tmp/project/services; DIR=/tmp/project
detect_public_ip() { echo 203.0.113.9; }
declare -F install_self >/dev/null || install_self() { mkdir -p "$INSTALL_DIR"; cp /src/samnet.sh "$INSTALL_DIR/samnet.sh"; }
cfg() { db_get_config "$1"; }
state() { { sqlite3 $DB_PATH "select * from system_config order by key; select * from users; select name,public_key,allowed_ips,disabled from peers"; cat /etc/wireguard/{wg0.conf,privatekey,publickey}
            nft list ruleset; iptables -S; cat /etc/samnet-ports.nft $CRED_FILE; ct_args samnet-wg-api; ct_args samnet-wg-ui; ls -R /etc/cron.d /etc/systemd/system /opt/samnet/clients; } 2>&1; }
silent() { "$@" >/tmp/out 2>&1; }
works() { local m="$1"; shift; if silent "$@"; then ok; else bad "$m"; sed "s/^/    | /" /tmp/out; fi; }
date +%s > /tmp/t0; mark() { echo "  $(( $(date +%s) - $(cat /tmp/t0) ))s $1"; }

mkdir -p /etc/ssh; echo "Port 2222" > /etc/ssh/sshd_config
mark "fresh server"
# ── fresh server ──
clean_host; listen tcp 0.0.0.0 3306
works "fresh install" do_install
is "settings" "$(cfg listen_port) $(cfg subnet_cidr) $(cfg wan_ip) $(cfg firewall_mode) $(cfg web_ui_enabled)" "51820 10.100.0.0/24 203.0.113.9 samnet false"
yes_ "wg0 is up" wg_is_up; is "address" "$(ip -4 -o addr show wg0 | awk '{print $4}')" 10.100.0.1/24
yes_ "ssh open" grep -q 'tcp dport 2222 accept' <(nft list ruleset); yes_ "in-use port open" grep -q 'tcp dport 3306 accept' <(nft list ruleset)
yes_ "tells which port stays open" grep -q '3306/tcp stays open' /tmp/out
is "file modes" "$(stat -c %a /etc/wireguard/wg0.conf /etc/wireguard/privatekey $CRED_FILE $DB_PATH | xargs)" "600 600 600 600"
pass=$(sed -n 's/^Password: *//p' $CRED_FILE); is "password length" "${#pass}" 16; is "login" "$(q 'select username, password_hash from users')" "admin|$pass"
yes_ "password shown" grep -q "$pass" /tmp/out
is "UI not started" "$(ct_args samnet-wg-ui)" ""; yes_ "API only local" grep -q 'LISTEN_ADDR=127.0.0.1' <(ct_args samnet-wg-api)
for f in /etc/cron.d/samnet-wg /etc/systemd/system/samnet-{firewall.service,wg-sync.path,wg-sync.service} /etc/sysctl.d/99-samnet.conf; do yes_ "$f" test -s $f; done
no_ "daemon.json untouched" test -e /etc/docker/daemon.json; no_ "nftables.service untouched" grep -q nftables /tmp/systemctl; is "no snapshot left" "$(ls -d /root/.samnet-snap* 2>/dev/null)" ""

mark "the same again, three times: nothing changes"
# ── the same again, three times: nothing changes ──
peer_add_core alice; peer_add_core bob; peer_set_enabled bob 0; add_firewall_port 9000 tcp mine >/dev/null
db_set_config listen_port 443; db_set_config mtu 1400; db_set_config dns_server 9.9.9.9; db_set_config wan_ip 198.51.100.1; silent do_install; ct_args samnet-wg-api > /tmp/a1; b=$(state)
for i in 1 2 3; do works "re-run $i" do_install; done
is "re-run changes nothing" "$(diff <(echo "$b") <(state) | grep -vE '^[0-9,acd]+$' | head -5)" ""
is "keeps port and address" "$(cfg listen_port) $(cfg wan_ip)" "443 198.51.100.1"; consistent "after re-run"

mark "rebuild uses the same options as install"
# ── rebuild uses the same options as install ──
works "rebuild" rebuild_docker; is "rebuild = install" "$(ct_args samnet-wg-api)" "$(cat /tmp/a1)"
yes_ "host network" grep -q -- '--network=host' /tmp/a1; is "container count" "$(ls /tmp/dk/ct)" samnet-wg-api
# failures keep the old container
old=$(curl -s 127.0.0.1:8766); touch /tmp/dk/fail-build-api; no_ "failed build is an error" silent rebuild_docker; is "old API still runs" "$(curl -s 127.0.0.1:8766)" "$old"
yes_ "build error is shown" grep -q 'no such host' /tmp/out; rm /tmp/dk/fail-build-api
touch /tmp/dk/fail-run-samnet-wg-api; ( sleep 1.5; rm -f /tmp/dk/fail-run-samnet-wg-api ) &
no_ "new container that crashes is an error" silent rebuild_docker; wait $!; docker start samnet-wg-api; sleep 0.5; is "old API back" "$(curl -s 127.0.0.1:8766)" "$old"
touch /tmp/dk/down; ln -sf /bin/true /usr/local/bin/sleep; hash -r; works "install without Docker works" do_install; rm /usr/local/bin/sleep /tmp/dk/down; hash -r
yes_ "and says so" grep -q 'API or Web UI does not run' /tmp/out; yes_ "vpn still up" wg_is_up

mark "Web UI port next to other programs"
# ── Web UI port next to other programs ──
db_set_config web_ui_enabled true; listen_as apache2 tcp 0.0.0.0 80; echo "pihole 0.0.0.0:8080->80/tcp" > /tmp/dk/published
works "install with Web UI" do_install; is "free port" "$(cfg web_ui_port)" 8081
yes_ "says who has port 80" grep -q 'Port 80 is used by apache2. The Web UI uses port 8081' /tmp/out; yes_ "final URL" grep -qE 'Web UI:? +.*http://[0-9.]+:8081' /tmp/out
yes_ "UI_PORT passed" grep -q 'UI_PORT=8081' <(ct_args samnet-wg-ui); yes_ "apache2 untouched" pgrep -x apache2
is "firewall opens it" "$(nft list ruleset | grep -cE 'tcp dport (80|8080|8081) accept')" 1
works "again" do_install; is "own container is no conflict" "$(cfg web_ui_port)" 8081
no_ "https refused" silent setup_https vpn.example.com; yes_ "names both" grep -q 'HTTPS needs port 80, but apache2 uses it' /tmp/out; is "mode kept" "$(cfg web_ui_mode)" lan
for p in 8081 8088 8880; do listen_as other$p tcp 127.0.0.1 $p; done 2>/dev/null; docker rm -f samnet-wg-ui; listen_as last tcp 0.0.0.0 8081
no_ "no free port" silent start_ui_container; yes_ "clear message" grep -q '8080, 8081, 8088 and 8880 are not free' /tmp/out
pkill -x apache2; pkill -f 'other|last'; rm /tmp/dk/published; sleep 0.2

mark "HTTPS"
# ── HTTPS ──
stub certbot 'echo "$*" > /tmp/certbot; echo "Challenge failed for domain"; exit 1'; db_set_config web_ui_port 80; silent start_ui_container; b=$(cfg web_ui_mode)
no_ "certificate fails" silent setup_https vpn.example.com a@example.com; yes_ "reason shown" grep -q 'Challenge failed' /tmp/out; is "back to before" "$(cfg web_ui_mode) $(cfg ssl_domain)" "lan "
stub certbot 'nft list ruleset | grep -q "tcp dport 80 accept" || exit 1; echo "$*" > /tmp/certbot; mkdir -p /etc/letsencrypt/live/samnet-wg; echo x > /etc/letsencrypt/live/samnet-wg/fullchain.pem'
stub curl 'x=("$@"); [[ "$*" == *https* ]] && exit 0; exec /usr/bin/curl "$@"'
works "certificate" setup_https vpn.example.com a@example.com; yes_ "cert name" grep -q -- '--cert-name samnet-wg' /tmp/certbot; yes_ "https container" grep -q NGINX_MODE=https <(ct_args samnet-wg-ui); rm /usr/local/bin/curl; hash -r
no_ "ip is no domain" silent setup_https 1.2.3.4

mark "VPN port and subnet taken"
# ── VPN port and subnet taken ──
clean_host; ip link add wgx type wireguard; wg set wgx listen-port 51820; ip link set wgx up; ip link add d0 type dummy; ip addr add 10.100.0.5/24 dev d0; ip link set d0 up; ip link add tailscale0 type dummy; ip addr add 100.64.0.1/32 dev tailscale0; ip link set tailscale0 up
works "fresh next to another WireGuard" do_install; is "other port and subnet" "$(cfg listen_port) $(cfg subnet_cidr)" "51821 10.200.0.0/24"
yes_ "says why" grep -q 'UDP port 51820 is used by the WireGuard interface wgx' /tmp/out; is "wgx untouched" "$(wg show wgx listen-port)" 51820; yes_ "wgx port stays open" grep -q 'udp dport 51820 accept comment "wireguard-wgx"' <(nft list ruleset)
ip link del wgx; ip link del d0; ip link del tailscale0
# wg0 belongs to somebody else
clean_host; ip link add wg0 type wireguard; no_ "foreign wg0" silent do_install; yes_ "message" grep -q "there is no /etc/wireguard/wg0.conf" /tmp/out; no_ "nothing written" test -e /etc/samnet; ip link del wg0
# no internet: the LAN address is not saved as the public one
clean_host; detect_public_ip() { echo 192.168.1.5; return 1; }; works "offline address" do_install; is "LAN address not saved" "$(cfg wan_ip)" ""; yes_ "says so" grep -q 'public address of this server could not be found' /tmp/out; detect_public_ip() { echo 203.0.113.9; }
# UFW active
clean_host; stub ufw '[[ $1 == status ]] && echo "Status: active"; exit 0'; silent do_install; is "ufw -> external" "$(cfg firewall_mode)" external; no_ "no ports table" nft list table inet samnet-ports 2>/dev/null; rm /usr/local/bin/ufw; hash -r

mark "taking over a hand-made server"
# ── taking over a hand-made server ──
clean_host; mkdir -p /etc/wireguard; k=$(wg genkey); c1=$(wg genkey | wg pubkey); c2=$(wg genkey | wg pubkey); psk=$(wg genpsk)
hand() { mkdir -p /etc/wireguard; printf '[Interface]\nAddress = %s\nListenPort = 41194\nPrivateKey = %s\nPostUp = iptables -A FORWARD -i wg0 -j ACCEPT\n\n### Client phone\n[Peer]\nPublicKey = %s\nPresharedKey = %s\nAllowedIPs = 10.66.0.2/32\n\n[Peer]\n# laptop\nPublicKey = %s\nAllowedIPs = 10.66.0.3/32\n' "$1" "$k" "$c1" "$psk" "$c2" > $WG_CONF; }
hand 10.66.0.1/24; wg-quick up wg0 >/dev/null 2>&1; cp $WG_CONF /tmp/orig; idx=$(cat /sys/class/net/wg0/ifindex)
works "take over" do_install; is "same key" "$(wg show wg0 private-key)" "$k"; is "same port" "$(wg show wg0 listen-port)" 41194; is "same address" "$(conf_get $WG_CONF Address)" 10.66.0.1/24
is "same peers" "$(wg show wg0 peers | sort)" "$(printf '%s\n' $c1 $c2 | sort)"; yes_ "preshared key" grep -q "$psk" <(wg show wg0 preshared-keys); is "never went down" "$(cat /sys/class/net/wg0/ifindex)" "$idx"
yes_ "backup" cmp -s /tmp/orig $WG_CONF.before-samnet; yes_ "warns about PostUp" grep -q 'PostUp/PostDown/Table lines are not used' /tmp/out; is "config" "$(cfg listen_port) $(cfg subnet_cidr)" "41194 10.66.0.0/24"
silent do_install; is "peers after re-run" "$(wg show wg0 peers | wc -l)" 2; yes_ "backup kept" cmp -s /tmp/orig $WG_CONF.before-samnet
for a in 10.66.0.5/24 "10.66.0.1/24, fd42::1/64" fd42::1/64 10.0.0.1/8; do
    clean_host; mkdir -p /etc/wireguard; hand "$a"; b=$(md5sum $WG_CONF; nft list ruleset); no_ "refuse $a" silent do_install; is "refused, nothing changed ($a)" "$(md5sum $WG_CONF; nft list ruleset)" "$b"; no_ "no db" test -e $DB_PATH; yes_ "says why" grep -q "Address = $a" /tmp/out; done
printf '[Interface]\nAddress = 10.8.0.1/24\nPrivateKey = %s\n[Peer]\nPublicKey = %s\nEndpoint = 1.2.3.4:51820\nAllowedIPs = 0.0.0.0/0\n' "$k" "$c1" > $WG_CONF; no_ "client tunnel" silent do_install; yes_ "client message" grep -q 'is a VPN client' /tmp/out

mark "WireGuard does not start: everything goes back"
# ── WireGuard does not start: everything goes back ──
clean_host; touch /tmp/wg-broken; echo "RTNETLINK: some reason, key $(wg genkey | tee /tmp/k)" > /tmp/wgq
no_ "failed install" silent do_install;  no_ "no key in the message" grep -qF "$(cat /tmp/k)" /tmp/out; yes_ "reason" grep -q 'RTNETLINK: some reason' /tmp/out; no_ "no wg0.conf left" test -e $WG_CONF; is "no rules left" "$(nft list ruleset | grep -c samnet)$(iptables -S | grep -c samnet)" 00; no_ "no ports file" test -e /etc/samnet-ports.nft
clean_host; hand 10.66.0.1/24; b=$(cat $WG_CONF); touch /tmp/wg-broken; no_ "failed take over" silent do_install; is "old conf back" "$(cat $WG_CONF)" "$b"
# a second installer at the same time
clean_host; ( exec 8>/run/samnet-install.lock; flock 8; sleep 3 ) & sleep 0.3; no_ "second installer" silent do_install; yes_ "message" grep -q 'Another SamNet-WG installation' /tmp/out; wait $!
# upgrade from v1.0.4: old PostUp line, old loop service
clean_host; silent do_install; sed -i 's|^PostUp.*|PostUp = nft -f /etc/samnet/samnet.nft; [[ -f /etc/samnet-ports.nft ]] \&\& nft -f /etc/samnet-ports.nft \|\| true|' $WG_CONF; rm /etc/samnet/firewall.sh; peer_add_core kept
works "integration" ensure_system_integration; yes_ "new PostUp" grep -q '^PostUp = /etc/samnet/firewall.sh up' $WG_CONF; consistent "upgrade"
rm $WG_CONF; yes_ "integration without install does nothing" ensure_system_integration
finish
