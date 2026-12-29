#!/bin/bash
# Validator, troubleshooter, repair, DDNS and Web UI settings, driven on a terminal.
. "$(dirname "$0")/lib.sh"; load_samnet; . "$(dirname "$0")/screens_lib.sh"
K="Press any key"
# healthy: VPN only, no API
healthy() { ip link del wg0 2>/dev/null; rm -rf ${S:?}/* ${DB_PATH:?}*; nft flush ruleset; fresh; nft add table ip samnet-nat; peer_add_core a; peer_add_core b; peer_add_core off; peer_set_enabled off 0; db_set_config firewall_mode external; }
healthy
nft add table inet mine; nft add chain inet mine c; nft add rule inet mine c tcp dport 22 accept; mine=$(nft list table inet mine)

# validator and troubleshooter on a healthy server
s=$(snap)
scr run_dry_validator "$K" ' '; has healthy "Everything looks good"; is "no calls" "$(cat $CALLS)" ""
scr run_troubleshooter "$K" ' '; has healthy "No problems found"; is "no calls" "$(cat $CALLS)" ""
is "checks change nothing" "$(snap)" "$s"

# problems are found, declined, then fixed
nft delete table ip samnet-nat; wg set wg0 peer "$(peer_pubkey a)" remove; wg set wg0 peer "$(peer_pubkey off)" allowed-ips 10.100.0.4/32; s=$(snap)
scr run_dry_validator "$K" ' '; has found "2 problem(s)"; scr run_troubleshooter "Fix what" n "$K" ' '; is "declined" "$(snap)" "$s"
scr run_troubleshooter "Fix what" y "$K" ' '; has fixed "All problems are fixed"; called fix apply_firewall; consistent "after troubleshooter"
is "foreign table stays" "$(nft list table inet mine)" "$mine"
ip link del wg0; scr run_troubleshooter "Fix what" y "$K" ' '; has "down" "All problems are fixed"; called down ensure_wg_up; consistent "started again"
sed -i '0,/^PublicKey.*/s///' $WG_CONF; scr run_dry_validator "$K" ' '; has "damaged conf" "wg0.conf is damaged"
scr run_troubleshooter "Fix what" y "$K" ' '; has "conf healed" "All problems are fixed"; consistent "conf healed"
db_set_config web_ui_enabled true; touch $S/images; scr run_troubleshooter "Fix what" y "$K" ' '; has "api and ui" "All problems are fixed"; called ui start_ui_container
touch $S/no_docker; scr run_troubleshooter "Fix what" y "$K" ' '; has "docker" "problem(s) left"; rm $S/no_docker; db_set_config web_ui_enabled false; rm -f $S/*

# repair, healthy database
s=$(snap); scr run_repair_wizard "Proceed" n "$K" ' '; is "declined repair" "$(snap)$(cat $CALLS)" "$s"
q "update peers set data_limit_gb=5 where name='a'"
scr run_repair_wizard "Proceed" y "$K" ' '; has repair "Repair complete"; called repair apply_firewall; uncalled repair build_images; consistent repair
is "limits stay" "$(q "select data_limit_gb from peers where name='a'")" 5; is "foreign table stays" "$(nft list table inet mine)" "$mine"
rm $WG_CONF; scr run_repair_wizard "Proceed" y "$K" ' '; has "conf rebuilt" "Repair complete"; consistent "wg0.conf rebuilt"

# busy, corrupt and missing database: said out loud, nothing touched unless accepted
ka=$(peer_pubkey a); quiet() { { cat $WG_CONF; ls $CLIENT_DIR; wg show wg0 allowed-ips; md5sum < $DB_PATH; } 2>/dev/null | md5sum; }
( sqlite3 $DB_PATH "begin exclusive;" ".shell sleep 25"  >/dev/null 2>&1 ) & sleep 0.5; s=$(quiet)
scr run_repair_wizard "Proceed" y "$K" ' '; has busy "locked by another program"; has busy "were not changed"; is "busy: nothing done" "$(cat $CALLS)$(quiet)" "$s"; pkill sleep; wait 2>/dev/null
for state in corrupt missing; do
    if [[ $state == corrupt ]]; then rm -f $DB_PATH-*; head -c 9000 /dev/urandom > $DB_PATH; else rm -f $DB_PATH*; fi
    is "health" "$(db_health)" $state; s=$(quiet)
    scr run_dry_validator "$K" ' '; has "validator" "database is $state"; scr run_troubleshooter "$K" ' '; has "$state: advice" "Restore a backup"
    scr run_repair_wizard "Proceed" y "Rebuild the database" n "$K" ' '; is "$state: declined" "$(cat $CALLS)$(quiet)" "$s"
    scr run_repair_wizard "Proceed" y "Rebuild the database" y "$K" ' '; has "$state: done" "Repair complete"
    is "$state: health" "$(db_health)" ok; is "$state: peers" "$(q "select group_concat(name||disabled) from (select * from peers order by name)")" a0,b0,off1
    is "$state: settings" "$(db_get_config subnet_cidr) $(db_get_config listen_port) $(db_get_config wan_ip) $(db_get_config firewall_mode)" "10.100.0.0/24 51820 203.0.113.9 external"
    is "$state: same keys" "$(peer_pubkey a)" "$ka"; consistent "$state"
    [[ $state == missing ]] || is "damaged file kept" "$(ls $DB_PATH.damaged-* | wc -l)" 1
done
# lost database, but a normal start already read the peers back in
rm -f $DB_PATH*; ensure_db_init >/dev/null; reconcile_db_with_files; is "unset" "$(db_health)" unset
scr run_repair_wizard "Proceed" y "Take the settings" y "$K" ' '; has unset "Repair complete"; is "unset: health" "$(db_health)" ok; consistent unset
# everything lost: no guess
mkdir /tmp/keep; mv $CLIENT_DIR/* /tmp/keep; rm -f $DB_PATH*; printf '[Interface]\nPrivateKey = x\n' > $WG_CONF; s=$(quiet)
scr run_repair_wizard "Proceed" y "Rebuild the database" y "$K" ' '; has "no guess" "cannot be found in the files"; uncalled "no guess" apply_firewall; is "conf untouched" "$(cat $WG_CONF)" "$(printf '[Interface]\nPrivateKey = x\n')"
rm -rf /etc/wireguard/*; scr run_repair_wizard "Proceed" y "$K" ' '; has "not installed" "not installed on this server"

# DDNS row, exactly the fields that the API worker reads
healthy; echo samnet-wg-api > $S/containers
row() { q "select enabled||' '||config from feature_flags where key='ddns'"; }
scr configure_ddns "Select [1-3]" '1\r' "Domain" 'MySite\r' "Token" 'ab-12\r' "$K" ' '; called ddns "docker restart samnet-wg-api"
is duckdns "$(row)" '1 {"provider":"duckdns","domain":"mysite.duckdns.org","token":"ab-12","webhook_url":"","interval_minutes":5}'
s=$(row); db_set_config endpoint_hostname mysite.duckdns.org
for i in "1 a_b!" "2 1.2.3.4" "2 x\"y.com"; do scr configure_ddns "Change the" y "Select [1-3]" "${i%% *}\r" "Domain" "${i#* }\r" "$K" ' '; has "bad domain" "not a valid domain"; done
scr configure_ddns "Change the" y "Select [1-3]" '1\r' "Domain" 'x\r' "Token" 'a"b\r' "$K" ' '; has "bad token" "token is empty"
scr configure_ddns "Change the" y "Select [1-3]" '3\r' "URL" 'ftp://x\r' "$K" ' '; has "bad url" "not a valid http"
scr configure_ddns "Change the" y "Select [1-3]" '7\r' "$K" ' '; is "bad input changes nothing" "$(row) $(db_get_config endpoint_hostname)" "$s mysite.duckdns.org"
scr configure_ddns "Change the" y "Select [1-3]" '2\r' "Domain" 'vpn.example.com\r' "Token" 'T_1.x\r' "$K" ' '
is cloudflare "$(row)" '1 {"provider":"cloudflare","domain":"vpn.example.com","token":"T_1.x","webhook_url":"","interval_minutes":5}'; is "old name cleared" "$(db_get_config endpoint_hostname)" ""
db_set_config endpoint_hostname own.example.org
scr configure_ddns "Change the" y "Select [1-3]" '3\r' "URL" 'https://h.example/u?a=1&b=2\r' "$K" ' '
is webhook "$(q "select json_extract(config,'$.webhook_url') from feature_flags where key='ddns'")" 'https://h.example/u?a=1&b=2'; is "own name stays" "$(db_get_config endpoint_hostname)" own.example.org
scr configure_ddns "Change the" n "Turn DDNS off" y "$K" ' '; is off "$(row)" '0 {}'

# Web UI: settings follow what really happened
healthy; db_set_config web_ui_enabled false
touch $S/ui_fails; scr screen_webui_settings "[B]" 1 "$K" ' ' "[B]" b; has "failure said" "did not start"; is "stays off" "$(db_get_config web_ui_enabled)" false; uncalled "failed start" apply_firewall; rm $S/ui_fails
scr screen_webui_settings "[B]" 1 "$K" ' ' "[B]" b; has start "Web UI is running"; is on "$(db_get_config web_ui_enabled)$(db_get_config web_ui_mode)" truelan; called start start_ui_container; called "ports opened" "apply_firewall true"
scr screen_webui_settings "[B]" 3 "Domain that" 'bad domain\r' "$K" ' ' "[B]" b; uncalled "bad domain" setup_https
scr screen_webui_settings "[B]" 3 "Domain that" 'vpn.example.com\r' "E-mail" '\r' "$K" ' ' "[B]" b; has "no cert" "No certificate"; is "mode stays" "$(db_get_config web_ui_mode)" lan
touch $S/cert; scr screen_webui_settings "[B]" 3 "Domain that" 'vpn.example.com\r' "E-mail" '\r' "$K" ' ' "[B]" b; has https "uses HTTPS now"; called https "start_ui_container true https"
scr screen_webui_settings "[B]" 3 "$K" ' ' "[B]" b; is "back to http" "$(db_get_config web_ui_mode)" lan
scr screen_webui_settings "[B]" 2 "$K" ' ' "[B]" b; has stop "Web UI stopped"; is "off" "$(db_get_config web_ui_enabled)" false; called stop "docker stop samnet-wg-ui"; called "ports closed" "apply_firewall false"; yes_ "api keeps running" grep -qx samnet-wg-api $S/containers
scr screen_advanced_v2 "[B]" b
finish
