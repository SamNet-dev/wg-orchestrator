#!/bin/bash
# install.sh: running it again must never lose clients, credentials or the program itself.
. "$(dirname "$0")/lib.sh"
D=/opt/samnet REMOTE=/tmp/remote.git
git config --global user.email t@t; git config --global user.name t; git config --global safe.directory '*'
git config --global url."file://$REMOTE".insteadOf https://github.com/SamNet-dev/wg-orchestrator.git

# A small stand-in for the GitHub repository
git init -q -b main /tmp/up; cd /tmp/up || exit 1
mkdir services; echo v1 > services/file
printf '#!/bin/bash\nreadonly SAMNET_VERSION="1"\necho "LAUNCHED main $*"\n' > samnet.sh
cp "$SRC/install.sh" .; git add -A; git commit -qm one
git checkout -q -b dev; sed -i 's/LAUNCHED main/LAUNCHED dev/' samnet.sh; git commit -qam dev; git checkout -q main
git clone -q --bare /tmp/up $REMOTE; cd /

OUT="" RC=0
inst() { OUT=$(setsid bash "$SRC/install.sh" "$@" </dev/null 2>&1); RC=$?; }
data() { mkdir -p $D/clients; echo KEY > $D/clients/phone.conf; touch $D/clients/phone.conf.disabled; echo CRED > $D/credentials.txt; echo mine > $D/notes; }
kept() {
    is "$1: client" "$(cat $D/clients/phone.conf 2>&1)" KEY; yes_ "$1: marker" test -f $D/clients/phone.conf.disabled
    is "$1: credentials" "$(cat $D/credentials.txt 2>&1)" CRED; is "$1: other file" "$(cat $D/notes 2>&1)" mine
    is "$1: clients folder is the same one (container mount)" "$(stat -c %i $D/clients)" "$INODE"
    yes_ "$1: program" test -x $D/samnet.sh; is "$1: command" "$(readlink -f /usr/local/bin/samnet)" $D/samnet.sh
    is "$1: no leftovers" "$(ls -d $D/.new.* 2>/dev/null)" ""
}

inst --zero-touch; is "fresh, no terminal: exit" $RC 0
yes_ "fresh: zero-touch is started" grep -q "LAUNCHED main --zero-touch" <<< "$OUT"
data; INODE=$(stat -c %i $D/clients)

inst -z; is "same branch: exit" $RC 0; kept "same branch"
echo v2 > /tmp/up/services/file; git -C /tmp/up commit -qam two; rm -rf $REMOTE; git clone -q --bare /tmp/up $REMOTE
touch $D/.git/index.lock
inst -z; is "stale git lock: exit" $RC 0; kept "stale git lock"; is "really updated" "$(cat $D/services/file)" v2
inst -z --branch dev; is "other branch: exit" $RC 0; kept "other branch"
is "runs the other branch" "$(samnet x)" "LAUNCHED dev x"
yes_ "stays on that branch" grep -q refs/heads/dev $D/.git/HEAD

touch $D/.git/index.lock; mv $REMOTE $REMOTE.gone
inst -z; no_ "offline: must fail" test $RC = 0; kept "offline"; is "offline: old program still runs" "$(samnet x)" "LAUNCHED dev x"
yes_ "offline: says so" grep -q "Nothing was changed" <<< "$OUT"; no_ "offline: does not start setup" grep -q LAUNCHED <<< "$OUT"
mv $REMOTE.gone $REMOTE
inst -z --branch nope; no_ "unknown branch: must fail" test $RC = 0; kept "unknown branch"

# broken upload in the repository
cp -r /tmp/up /tmp/bad; echo 'if then' >> /tmp/bad/samnet.sh; git -C /tmp/bad commit -qam bad; mv $REMOTE $REMOTE.good; git clone -q --bare /tmp/bad $REMOTE
inst -z; no_ "broken script: must fail" test $RC = 0; kept "broken script"; is "broken script: old one runs" "$(samnet x)" "LAUNCHED dev x"
rm -rf $REMOTE; mv $REMOTE.good $REMOTE

# folder that is not a git clone, with the v1.0.4 copy of the script
rm -rf $D/.git $D/samnet; echo old > $D/samnet; echo stale > $D/samnet.sh
inst -z; is "not a git folder: exit" $RC 0; kept "not a git folder"; is "old copy is replaced by a link" "$(readlink $D/samnet)" samnet.sh

# interrupted while downloading, then while another one is running
mkdir -p /tmp/slow; printf '#!/bin/bash\n[[ "$1" == clone ]] && { sleep 5; exit 1; }\nexec /usr/bin/git "$@"\n' > /tmp/slow/git; chmod +x /tmp/slow/git
( export PATH=/tmp/slow:$PATH; exec setsid bash "$SRC/install.sh" -z </dev/null >/dev/null 2>&1 ) & P=$!
sleep 1.5; inst -z; no_ "second run is refused" test $RC = 0; yes_ "says why" grep -q "Another install" <<< "$OUT"
kill -TERM $P; wait $P 2>/dev/null; kept "killed while downloading"

inst; no_ "guided setup without a terminal: must fail" test $RC = 0; yes_ "hints at zero-touch" grep -q -- "--zero-touch" <<< "$OUT"; kept "no terminal"
inst --typo; no_ "unknown option: must fail" test $RC = 0
inst --download-only; is "download-only: exit" $RC 0; no_ "download-only: starts nothing" grep -q LAUNCHED <<< "$OUT"
# with a terminal: guided setup on a new system, the menu on an installed one
tty_inst() { OUT=$( (sleep 6; echo) | timeout 60 script -qec "bash $SRC/install.sh" /dev/null 2>&1 | tr -d '\r'); }
W=/etc/wireguard/wg0.conf; mkdir -p /etc/wireguard; rm -f $W
tty_inst; yes_ "new system: guided setup" grep -qE 'LAUNCHED .*--interactive' <<< "$OUT"
touch $W; tty_inst; yes_ "installed system: menu" grep -qE 'LAUNCHED [a-z]+ *$' <<< "$OUT"; rm -f $W
half=$(head -c $(( $(stat -c %s "$SRC/install.sh") * 2 / 3 )) "$SRC/install.sh" | bash 2>&1); no_ "half a script does nothing" grep -q "Detecting" <<< "$half"

# operating systems
cp /etc/os-release /tmp/osr; F=/tmp/fake; mkdir -p $F
osr() { printf 'ID=%s\nID_LIKE="%s"\nPRETTY_NAME="%s"\n' "$1" "$2" "$1" > /etc/os-release; }
for o in "ubuntu debian" "linuxmint ubuntu debian" "raspbian debian" "debian "; do osr "${o%% *}" "${o#* }"; inst --download-only; is "${o%% *} accepted" $RC 0; done
for o in "alpine " "arch " "opensuse-leap suse"; do osr "${o%% *}" "${o#* }"; inst --download-only; no_ "${o%% *} refused" test $RC = 0; yes_ "${o%% *}: clear message" grep -q "not supported" <<< "$OUT"; done
printf '#!/bin/bash\nexit 0\n' > /usr/local/bin/dnf; chmod +x /usr/local/bin/dnf
for o in "fedora " "rocky rhel centos fedora" "almalinux rhel centos fedora"; do osr "${o%% *}" "${o#* }"; inst --download-only; is "${o%% *} accepted" $RC 0; done
cp /tmp/osr /etc/os-release
finish
