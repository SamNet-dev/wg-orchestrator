#!/bin/bash
# Command line: samnet peer ..., reconcile, exit codes. Runs the real script, not sourced functions.
. "$(dirname "$0")/lib.sh"; load_samnet
S="bash $SRC/samnet.sh"
run() { $S "$@" >/dev/null 2>&1; }
no_ "not installed: rc" run peer list; is "not installed: text" "$($S peer list 2>&1 | grep -c 'not installed')" 1
no_ "status without install" run --status
fresh
for a in "--debug" "peer" "peer frob x" "peer add" "peer add x --days" "peer add x --days -1" "peer add x --days 1.5" "peer add x --limit z" "peer add x --foo 1" \
         "peer show" "peer show nobody" "peer remove nobody" "peer enable nobody" "peer list --xml" "peer show a b" "peer add bad/name" "reconcile now" "backup --x" "restore" "restore a b" "restore /none.tar.gz --yes"; do
    # shellcheck disable=SC2086
    no_ "rc for: $a" run $a </dev/null
done
is "nothing created" "$(q 'select count(*) from peers')" 0
is "errors go to stderr" "$($S --nope 2>/dev/null)" ""
yes_ "add" run peer add phone; consistent add
is "file" "$($S peer show phone)" "$(cat $CLIENT_DIR/phone.conf)"
no_ "add twice" run peer add phone
yes_ "add with options" run peer add guest --days 7 --limit 20 --ip 10.100.0.99
is "options" "$(q "select allowed_ips||' '||data_limit_gb||' '||(abs(expires_at-strftime('%s','now')-604800)<10) from peers where name='guest'")" "10.100.0.99/32 20 1"
yes_ "days 08" run peer add oct --days 08
yes_ "disable" run peer disable phone; consistent disable
is "list row" "$($S peer list | awk '$1=="phone"{print $2,$3}')" "10.100.0.2 DISABLED"
is "list limit" "$($S peer list | awk '$1=="guest"{print $3,$6,$7}')" "IDLE 20 GB"
is "json" "$($S peer list --json | jq -c '[.[]|[.name,.status,.limit_gb,.address]]')" '[["guest","IDLE",20,"10.100.0.99"],["oct","IDLE",0,"10.100.0.3"],["phone","DISABLED",0,"10.100.0.2"]]'
is "json null" "$($S peer list --json | jq -r '.[2].expires_at')" null
# settings
yes_ "set" run peer set guest --monthly --routes vpn,192.168.1.0/24 --days 0; consistent set
is "set saved" "$($S peer list --json | jq -c '.[]|select(.name=="guest")|[.limit_gb,.limit_period,.routes,.expires_at]')" '[20,"monthly","vpn,192.168.1.0/24",null]'
is "set list" "$($S peer list | awk '$1=="guest"{print $6,$7}')" "20 GB/mo"; is "set file" "$(conf_get $CLIENT_DIR/guest.conf AllowedIPs)" "10.100.0.0/24, 192.168.1.0/24"
yes_ "set all" run peer set guest --routes all --total --limit 0; is "all" "$(conf_get $CLIENT_DIR/guest.conf AllowedIPs)" "0.0.0.0/0, ::/0"
for a in "guest" "guest --ip 10.100.0.7" "guest --routes foo" "guest --days 4000" "guest --limit" "guest --weekly" "nobody --days 1" "--days 1"; do
    # shellcheck disable=SC2086
    no_ "rc for: set $a" run peer set $a
done
no_ "reset on add" run peer add zz --reset-usage; q "update peers set total_rx_bytes=9 where name='guest'"; yes_ "reset" run peer set guest --reset-usage; is "usage 0" "$(q "select total_rx_bytes from peers where name='guest'")" 0
yes_ "rename" run peer rename guest visitor; no_ "rename taken" run peer rename visitor oct; no_ "rename one name" run peer rename oct; consistent rename
k=$(peer_pubkey oct); yes_ "rotate" run peer rotate oct; no_ "new key" test "$k" = "$(peer_pubkey oct)"; consistent rotate
yes_ "rename back" run peer rename visitor guest
# daily backup
B=/root/samnet-backups; rm -rf "${B:?}"; yes_ "auto status" run backup --auto status; yes_ "scheduled, off" run backup --scheduled; no_ "nothing written" test -d $B
for a in "" "maybe" "on 0" "on x" "on 3 4"; do
    # shellcheck disable=SC2086
    no_ "rc for: auto $a" run backup --auto $a
done
yes_ "auto on" run backup --auto on 3; mkdir -p $B; for i in 1 2 3 4; do touch "$B/auto-2020010$i-000000.tar.gz"; done; touch $B/samnet-backup-20200101-000000.tar.gz $B/before-restore-x.tar.gz
yes_ "scheduled" run backup --scheduled; is "keeps 3 and the ones made by hand" "$(ls $B | sed 's/-20[2-9][1-9].*/-new/' | xargs)" "auto-20200103-000000.tar.gz auto-20200104-000000.tar.gz auto-new before-restore-x.tar.gz samnet-backup-20200101-000000.tar.gz"
mv "$DB_PATH" /tmp/db; no_ "failed backup: rc" run backup --scheduled; mv /tmp/db "$DB_PATH"; is "nothing deleted" "$(ls $B | wc -l)" 5; yes_ "auto off" run backup --auto off; is off "$(db_get_config backup_auto)" false
yes_ "enable" run peer enable phone; consistent enable
yes_ "qr" test "$($S peer qr phone | wc -l)" -gt 10
yes_ "remove" run peer remove phone; consistent remove
q "delete from peers" ; is "json empty" "$($S peer list --json)" "[]"; is "table empty" "$($S peer list | wc -l)" 1
yes_ "reconcile" run reconcile; is "adopted again" "$(q 'select count(*) from peers')" 2; consistent reconcile
yes_ "status up" run --status; is "status text" "$($S --status | grep -c ONLINE)" 1
yes_ "check-expiry" run --check-expiry
is "no terminal: rc" "$(timeout 10 $S </dev/null >/dev/null 2>&1; echo $?)" 1
yes_ help run --help; is version "$($S --version)" "SamNet v$SAMNET_VERSION"
# every command in the help exists: none of them is rejected as unknown
for o in $($S --help | awk '/^    --/{print $1}' | tr -d ,); do yes_ "documented $o is parsed" grep -qE -- "(\||^ *)$o(\||\))" "$SRC/samnet.sh"; done
# the README and docs name only commands and options that exist, and list every option
docs=("$SRC/README.md" "$SRC"/docs/*.md)
for o in $(grep -hoE 'samnet(\.sh)? --?[a-z-]+' "${docs[@]}" | awk '{print $2}' | sort -u); do yes_ "docs: $o exists" grep -qE -- "(\||^ *)$o(\||\))" "$SRC/samnet.sh"; done
for o in $(grep -hoE 'samnet peer [a-z]+' "${docs[@]}" | awk '{print $3}' | sort -u); do yes_ "docs: peer $o exists" grep -qE "^    peer $o " <($S --help); done
for o in $($S --help | awk '/^    --/{print $1}' | tr -d ,); do yes_ "docs list $o" grep -qF -- "$o" "$SRC/docs/CLI_FLOW.md"; done
# password reset goes through the API binary
no_ "reset without API" run --reset-password
mkdir -p /stub; printf '#!/bin/bash\n[[ $1 == ps ]] && echo samnet-wg-api\n[[ $1 == exec ]] && echo "$*" > /tmp/exec\nexit 0\n' > /stub/docker; chmod +x /stub/docker
pw=$(PATH=/stub:$PATH $S --reset-password | awk '/Password:/{print $2}')
is "reset password" "$(cat /tmp/exec)" "exec samnet-wg-api /home/samnet/api -create-admin admin -password $pw"; is "length" ${#pw} 16
ip link del wg0; no_ "status down" run --status; yes_ "add while down" run peer add later; up; consistent "added while down"
finish
