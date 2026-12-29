#!/bin/bash
# Real packets between two containers: S is the server, C is an SSH user, a VPN
# client and a remote host. Needs docker; uses its default network for a minute.
# Usage: tests/net_test.sh
cd "$(dirname "$0")/.." || exit 1
D=docker; docker info >/dev/null 2>&1 || D="sudo docker"
IMG="${SAMNET_TEST_IMAGE:-samnet-wg-test}"; $D build -q -t "$IMG" tests >/dev/null || exit 1
S=samnet-net-s-$$ C=samnet-net-c-$$ PASS=0 FAIL=0
trap '$D rm -f "$S" "$C" >/dev/null 2>&1' EXIT
for n in $S $C; do $D run -d --rm --name "$n" --cap-add NET_ADMIN --sysctl net.ipv4.ip_forward=1 -v "$PWD:/src:ro" "$IMG" sleep 170 >/dev/null || exit 1; done
s() { $D exec -i "$S" bash -c ". /src/tests/shell/lib.sh; load_samnet; . /src/tests/shell/fake_host.sh; $1" >/dev/null 2>&1; }
c() { $D exec -i "$C" bash -c "$1" 2>/dev/null; }
yes_() { local m="$1"; shift; if "$@"; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); echo "  FAIL: $m"; fi; }
no_() { local m="$1"; shift; if "$@"; then FAIL=$((FAIL+1)); echo "  FAIL: $m"; else PASS=$((PASS+1)); fi; }
Sip=$($D inspect -f '{{range .NetworkSettings.Networks}}{{.IPAddress}} {{end}}' $S | awk '{print $1}')
Cip=$($D inspect -f '{{range .NetworkSettings.Networks}}{{.IPAddress}} {{end}}' $C | awk '{print $1}')

cat <<'P' | $D exec -i $C tee /tmp/echo.py >/dev/null
import socket,threading,sys
def tcp(p):
    s=socket.socket(); s.setsockopt(socket.SOL_SOCKET,socket.SO_REUSEADDR,1); s.bind(('',p)); s.listen()
    def one(k):
        while (d:=k.recv(99)): k.sendall(d)
    while True: threading.Thread(target=one,args=(s.accept()[0],)).start()
def udp(p):
    s=socket.socket(type=socket.SOCK_DGRAM); s.bind(('',p))
    while True: d,a=s.recvfrom(99); s.sendto(d,a)
def who(p):   # tells the caller which address it comes from
    s=socket.socket(); s.setsockopt(socket.SOL_SOCKET,socket.SO_REUSEADDR,1); s.bind(('',p)); s.listen()
    while True: k,a=s.accept(); k.sendall(a[0].encode()); k.close()
for a in sys.argv[1:]: threading.Thread(target={'t':tcp,'u':udp,'w':who}[a[0]],args=(int(a[1:]),)).start()
P
$D exec $C cat /tmp/echo.py | $D exec -i $S tee /tmp/echo.py >/dev/null
$D exec -d $C python3 /tmp/echo.py t8000 u53 w8001
$D exec $S ln -s /usr/bin/python3 /usr/local/bin/sshd
$D exec -d $S sshd /tmp/echo.py t2222
$D exec -d $S python3 /tmp/echo.py t9100 u9100 t80
# one SSH session that stays open during all changes: sends a line, waits for the echo
cat <<P | $D exec -i $C tee /tmp/session.py >/dev/null
import socket,time
for _ in range(50):
    try: k=socket.create_connection(('$Sip',2222),2); break
    except OSError: time.sleep(0.2)
k.settimeout(4)
while True:
    k.sendall(b'x'); ok=k.recv(9)==b'x'; open('/tmp/alive','w').write(str(int(time.time()))); time.sleep(0.5)
P
$D exec -d $C python3 /tmp/session.py
tcp_() { c "timeout 2 bash -c 'exec 3<>/dev/tcp/$1/$2; echo hi >&3; read -t 2 x <&3; [[ \$x == hi ]]'"; }
out() { $D exec $S timeout 3 python3 -c "import socket
k=socket.create_connection(('$Cip',8000),2); k.sendall(b'a'); assert k.recv(9)==b'a'
u=socket.socket(type=socket.SOCK_DGRAM); u.settimeout(2); u.sendto(b'q',('$Cip',53)); assert u.recv(9)==b'q'
k=socket.create_connection(('127.0.0.1',9100),2); k.sendall(b'a'); assert k.recv(9)==b'a'" 2>/dev/null; }
# 192.0.2.80 is "the internet": S routes it to C, which answers there. The answer must be S's address (NAT).
vpn() { [[ "$(c "python3 -c \"import socket; print(socket.create_connection(('192.0.2.80',8001),2,('10.100.0.2',0)).recv(99).decode())\"")" == "$Sip" ]]; }
vpn_tcp() { c "python3 -c \"import socket; k=socket.create_connection(('10.100.0.1',9100),2,('10.100.0.2',0)); k.sendall(b'a'); assert k.recv(9)==b'a'\""; }
check() { # check NAME: what must work in every state
    yes_ "$1: SSH on 2222" tcp_ "$Sip" 2222; yes_ "$1: outgoing TCP and DNS, loopback" out
    yes_ "$1: VPN client reaches the server" vpn_tcp; yes_ "$1: VPN client reaches the outside" vpn
    yes_ "$1: open SSH session alive" c '[[ $(( $(date +%s) - $(cat /tmp/alive) )) -le 3 ]]'
}

# ── set up as Docker or UFW would leave the server: FORWARD drops ──
s 'mkdir -p /etc/ssh; echo "Port 2222" > /etc/ssh/sshd_config; iptables -P FORWARD DROP; mkdir -p /etc/wireguard; ensure_db_init; db_set_config wan_ip '"$Sip"'; db_set_config subnet_cidr 10.100.0.0/24; db_set_config listen_port 51820; gen_server_keys; write_wg_conf; FW_KEEP_PORTS=no; apply_firewall; ensure_wg_up; peer_add_core phone'
$D exec $S cat /opt/samnet/clients/phone.conf | $D exec -i $C bash -c 'mkdir -p /etc/wireguard; grep -v "^DNS" | sed "s/^\[Peer\]/Table = 100\nPostUp = ip rule add from 10.100.0.2 table 100\n&/" > /etc/wireguard/wg0.conf; chmod 600 /etc/wireguard/wg0.conf; wg-quick up wg0' >/dev/null 2>&1
s "ip route add 192.0.2.80 via $Cip"; c "iptables -t nat -A PREROUTING -i eth0 -d 192.0.2.80 -j DNAT --to $Cip"
check "samnet mode"; no_ "declined port is closed" tcp_ "$Sip" 9100
s 'add_firewall_port 9100 tcp test'; yes_ "added port is open" tcp_ "$Sip" 9100
s 'wg-quick down wg0; wg-quick up wg0; wg-quick down wg0; wg-quick up wg0; /etc/samnet/firewall.sh up'; c 'wg-quick down wg0; wg-quick up wg0'; check "after down/up"
s 'remove_firewall_port 9100'; no_ "removed port is closed" tcp_ "$Sip" 9100
for p in minimal webserver webhoneypot development; do s "apply_firewall_preset $p <<< yy"; check "preset $p"; done
no_ "port 80 closed again after the preset" tcp_ "$Sip" 80
s 'apply_firewall_preset webserver <<< yy'; yes_ "web server preset opens 80" tcp_ "$Sip" 80
for m in 2y 1ny; do $D exec -i $S bash -c ". /src/tests/shell/lib.sh; load_samnet; . /src/tests/shell/fake_host.sh; run_firewall_mode_wizard" <<< "${m}x" >/dev/null 2>&1; check "mode wizard $m"; done
no_ "samnet mode closes 9100" tcp_ "$Sip" 9100
for m in external none samnet; do s "db_set_config firewall_mode $m; apply_firewall"; check "mode $m"; done
s 'nft flush ruleset; iptables -P FORWARD DROP; /etc/samnet/firewall.sh up'; check "after nftables was emptied"
# ── packets for a program of the user are not rewritten ──
s 'ip addr add 172.31.99.9/32 dev lo'; c "ip route add 172.31.99.9 via $Sip"
yes_ "second address keeps its source" $D exec $S python3 -c "import socket
k=socket.create_connection(('$Cip',8000),2,('172.31.99.9',0)); k.sendall(b'a'); assert k.recv(9)==b'a'"
echo "net_test.sh: $PASS passed, $FAIL failed"; [[ $FAIL -eq 0 ]]
