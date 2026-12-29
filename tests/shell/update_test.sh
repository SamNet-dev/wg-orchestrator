#!/bin/bash
# samnet --update must change what the "samnet" command runs, also from the v1.0.4 layout.
. "$(dirname "$0")/lib.sh"
D=/opt/samnet REMOTE=/tmp/remote.git; export TERM=xterm
git config --global user.email t@t; git config --global user.name t; git config --global safe.directory '*'; git config --global advice.detachedHead false
git config --global url."file://$REMOTE".insteadOf https://github.com/SamNet-dev/wg-orchestrator.git

# Stand-ins for the internet, systemd and Docker
B=/usr/local/bin
cat > $B/curl <<'C'
#!/bin/bash
out=""; url=""
while [[ $# -gt 0 ]]; do case "$1" in -o) out="$2"; shift ;; http*) url="$1" ;; esac; shift; done
[[ -f /tmp/offline ]] && exit 6
case "$url" in
    https://raw.githubusercontent.com/*) p="${url#*wg-orchestrator/}"; body=$(git -C /tmp/remote.git show "${p%%/*}:${p#*/}" 2>/dev/null) || exit 22 ;;
    *) body="" ;;
esac
if [[ -n "$out" ]]; then printf '%s\n' "$body" > "$out"; else printf '%s\n' "$body"; fi
C
printf '#!/bin/bash\nexit 0\n' > $B/systemctl
cat > $B/docker <<'C'
#!/bin/bash
echo "$*" >> /tmp/docker.log
[[ -f /tmp/api ]] || exit 1
case "$*" in
    *NetworkMode*) cat /tmp/api ;;
    *Mounts*) echo /usr/local/bin/clients ;;
    *Created*) cat /tmp/built ;;
    "ps "*) echo samnet-wg-api ;;
esac
C
chmod +x $B/curl $B/systemctl $B/docker

release() { # VERSION: publish the current tree under this version, with the slow parts replaced by a log
    rm -rf /tmp/up/samnet.sh /tmp/up/install.sh; cp "$SRC/install.sh" /tmp/up/
    sed "s/^readonly SAMNET_VERSION=.*/readonly SAMNET_VERSION=\"$1\"/" "$SRC/samnet.sh" > /tmp/new.sh
    sed '/^# Tests source this file/i ensure_system_integration() { echo integration >> /tmp/calls; }\nrebuild_docker() { echo rebuild >> /tmp/calls; echo host > /tmp/api; date -Is > /tmp/built; }' /tmp/new.sh > /tmp/up/samnet.sh
    chmod 755 /tmp/up/samnet.sh; publish "$1"
}
publish() { git -C /tmp/up add -A; git -C /tmp/up commit -qm "$1"; rm -rf $REMOTE; git clone -q --bare /tmp/up $REMOTE; }
calls() { tr '\n' ' ' < /tmp/calls 2>/dev/null; rm -f /tmp/calls; }
ver() { samnet --version | grep -oE '[0-9.]+$'; }

OLD=a4b35c3    # the last v1.0.4 commit
if git -C "$SRC" cat-file -e $OLD 2>/dev/null; then
    mkdir /tmp/up; git -C "$SRC" archive $OLD | tar x -C /tmp/up; git -C /tmp/up init -q -b main; publish old
    # what the v1.0.4 installer left behind
    git clone -q --depth 1 https://github.com/SamNet-dev/wg-orchestrator.git $D
    cp $D/samnet.sh $D/samnet; chmod +x $D/samnet $D/samnet.sh; ln -sf $D/samnet $B/samnet
else
    echo "  (history not available: starting from the current layout)"
    mkdir /tmp/up; cp -r "$SRC/services" /tmp/up; git -C /tmp/up init -q -b main; release 1.0.4
    git clone -q --depth 1 https://github.com/SamNet-dev/wg-orchestrator.git $D; chmod +x $D/samnet.sh; ln -sf $D/samnet.sh $B/samnet
fi
( load_samnet; fresh; peer_add_core laptop; peer_add_core phone; ip link del wg0; db_set_config api_port 8766 ) >/dev/null 2>&1
mkdir $B/clients; mv $D/clients/phone.conf $B/clients/; cp $D/clients/laptop.conf $B/clients/deleted.conf; echo CRED > $D/credentials.txt
is "starts at" "$(ver)" 1.0.4
# The v1.0.4 updater executes samnet.sh right after "git reset", so git must know it as executable.
is "samnet.sh is executable in git" "$(git -C "$SRC" ls-files -s samnet.sh | cut -c1-6)" 100755

echo samnet-grid > /tmp/api; date -Is > /tmp/built     # API outside the host network, as the old updater does
release 2.0.0
printf 'ynn' | timeout 60 samnet --update >/tmp/o 2>&1
is "version after the old updater" "$(ver)" 2.0.0
is "one real file" "$(readlink $D/samnet) $(readlink $B/samnet)" "samnet.sh $D/samnet.sh"
is "integration and rebuild ran" "$(calls)" "integration rebuild "
yes_ "misplaced config is back" test -s $D/clients/phone.conf; no_ "config of an unknown peer is not" test -e $D/clients/deleted.conf
is "credentials" "$(cat $D/credentials.txt)" CRED
printf '' | timeout 60 samnet >/dev/null 2>&1; is "runs once only" "$(calls)" ""

release 2.1.0; printf 'y' | timeout 60 samnet --update >/tmp/o 2>&1; is "update exit" $? 0
is "2.0.0 -> 2.1.0" "$(ver)" 2.1.0; is "services unchanged: no rebuild" "$(calls)" "integration "
echo change > /tmp/up/services/new; release 2.2.0; touch $D/.git/index.lock
printf 'y' | timeout 60 samnet --update >/tmp/o 2>&1; is "2.1.0 -> 2.2.0 with a stale git lock" "$(ver)" 2.2.0; is "services changed: rebuild" "$(calls)" "integration rebuild "

release 2.3.0; printf 'n' | timeout 60 samnet --update >/dev/null 2>&1; is "answered no" "$(ver)" 2.2.0
timeout 60 samnet --update </dev/null >/dev/null 2>&1; is "no input means no" "$(ver)" 2.2.0
touch /tmp/offline; printf 'y' | timeout 60 samnet --update >/tmp/o 2>&1; is "offline" "$(ver)" 2.2.0; yes_ "offline: says so" grep -q "Cannot read the latest version" /tmp/o; rm /tmp/offline
# version is readable but the download is not
sed -i 's/SAMNET_VERSION="2.3.0"/&\nif then/' /tmp/up/samnet.sh; publish broken
printf 'y' | timeout 60 samnet --update >/tmp/o 2>&1; is "broken release" "$(ver)" 2.2.0; yes_ "broken release: says so" grep -q "still on v2.2.0" /tmp/o
yes_ "clients kept through all of it" test -s $D/clients/laptop.conf -a -s $D/clients/phone.conf

# a branch install stays on its branch; a folder without git and install.sh still updates
git -C /tmp/up checkout -q -b dev; release 3.0.0-dev; bash $D/install.sh --download-only --branch dev >/dev/null 2>&1; is "dev installed" "$(samnet --version)" "SamNet v3.0.0-dev"
git -C /tmp/up checkout -q main; release 2.4.0; git -C /tmp/up checkout -q dev; release 3.1.0; calls >/dev/null
printf 'y' | timeout 60 samnet --update >/tmp/o 2>&1; is "follows dev" "$(ver)" 3.1.0
git -C /tmp/up checkout -q main; release 4.0.0; rm -rf $D/.git $D/install.sh
printf 'y' | timeout 60 samnet --update >/tmp/o 2>&1; is "without git folder and installer" "$(ver)" 4.0.0

# a damaged database is reported, not hit by ensure_db_init, and applied after the repair
calls >/dev/null; cp /var/lib/samnet-wg/samnet.db /tmp/good.db; head -c 9000 /dev/urandom > /var/lib/samnet-wg/samnet.db
SAMNET_POST_UPDATE=1 timeout 60 samnet </dev/null >/tmp/o 2>&1; is "damaged database: exit" $? 1; yes_ "damaged database: says what to do" grep -q "choose Repair" /tmp/o; is "damaged database: nothing applied" "$(calls)" ""
cp /tmp/good.db /var/lib/samnet-wg/samnet.db; sqlite3 /var/lib/samnet-wg/samnet.db "DELETE FROM system_config WHERE key='script_applied';"
SAMNET_POST_UPDATE=1 timeout 60 samnet </dev/null >/tmp/o 2>&1; is "repaired database: exit" $? 0; is "repaired database: applied" "$(calls)" "integration "

# helpers
load_samnet
for t in "1.0.10 1.0.9 0" "1.0 1.0.0 1" "1.0.0 1.0 1" "1.0.4 1.0.4-beta 1" "2 1.9.9 0" "1.0.3 1.0.4 2" "v1.0.5 1.0.4 0" "1.08 1.9 2"; do read -r a b r <<< "$t"; version_compare $a $b; is "compare $a $b" $? $r; done
answer=""; curl() { [[ "$*" == *-4* ]] && printf '%s\n' "$answer"; }
ip() { echo "8.8.8.8 via 192.168.1.1 dev eth0 src ${LAN} uid 0"; }
LAN=192.168.1.5; answer=203.0.113.7; r=$(detect_public_ip); is "public ip" "$r $?" "203.0.113.7 0"
for answer in 2001:db8::1 "<html>" 10.0.0.1 999.1.1.1 ""; do r=$(detect_public_ip); is "answer '$answer': LAN address, not to be saved" "$r $?" "192.168.1.5 1"; done
LAN=198.51.100.4; r=$(detect_public_ip); is "public address on the interface" "$r $?" "198.51.100.4 0"
finish
