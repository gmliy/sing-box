#!/usr/bin/env bash
# Offline test suite for sing-box-deployment

set -Eeuo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=lib/common.sh
source "${ROOT_DIR}/lib/common.sh"

PASS_CNT=0
FAIL_CNT=0

assert_eq() {
  local expected="$1" actual="$2" msg="$3"
  if [[ "$expected" == "$actual" ]]; then
    echo "PASS: $msg"
    PASS_CNT=$((PASS_CNT + 1))
  else
    echo "FAIL: $msg (expected='$expected' actual='$actual')" >&2
    FAIL_CNT=$((FAIL_CNT + 1))
  fi
}

assert_true() {
  local msg="$1"
  shift
  if "$@"; then
    echo "PASS: $msg"
    PASS_CNT=$((PASS_CNT + 1))
  else
    echo "FAIL: $msg" >&2
    FAIL_CNT=$((FAIL_CNT + 1))
  fi
}

assert_false() {
  local msg="$1"
  shift
  if ! "$@"; then
    echo "PASS: $msg"
    PASS_CNT=$((PASS_CNT + 1))
  else
    echo "FAIL: $msg" >&2
    FAIL_CNT=$((FAIL_CNT + 1))
  fi
}

echo "=== 1. Syntax & Compile Checks ==="
while IFS= read -r -d '' f; do
  assert_true "bash -n ${f#${ROOT_DIR}/}" bash -n "$f"
done < <(find "$ROOT_DIR" -name '*.sh' -print0 | sort -z)

while IFS= read -r -d '' f; do
  assert_true "py_compile ${f#${ROOT_DIR}/}" python3 -m py_compile "$f"
done < <(find "$ROOT_DIR" -name '*.py' -print0 | sort -z)

echo "=== 2. Client Name Validation ==="
assert_true "valid name alice_01-x" sbx_validate_client_name "alice_01-x"
assert_false "reject empty name" sbx_validate_client_name ""
assert_false "reject traversal ../a" sbx_validate_client_name "../a"
assert_false "reject space 'a b'" sbx_validate_client_name "a b"
assert_false "reject leading dash -abc" sbx_validate_client_name "-abc"

echo "=== 3. REALITY Keypair OpenSSL Verification ==="
kp_json="$(sbx_gen_reality_keypair)"
priv_k="$(echo "$kp_json" | jq -r '.private_key')"
pub_k="$(echo "$kp_json" | jq -r '.public_key')"
assert_true "REALITY keypair positive match" sbx_verify_reality_keypair "$priv_k" "$pub_k"
bad_pub="$(sbx_gen_reality_keypair | jq -r '.public_key')"
assert_false "REALITY keypair negative mismatch" sbx_verify_reality_keypair "$priv_k" "$bad_pub"

echo "=== 4. Config Render, Dual-Stack, Revoked Filtering, Links & Client JSON ==="
TMP_WORK="$(mktemp -d)"
trap 'rm -rf "$TMP_WORK"' EXIT

SBX_DOMAIN="test.example.com"
SBX_REALITY_PORT=8443
SBX_HY2_PORT=8443
SBX_SS_PORT=8444
SBX_SOCKS_PORT=8445
SBX_SUB_PORT=8446
SBX_ANYTLS_PORT=8447
SBX_TUIC_PORT=8448
SBX_REALITY_DEST="www.microsoft.com"
SBX_NODE_PREFIX="Tokyo"
SBX_RESOLVE_STRATEGY=""
SBX_ENABLE_REALITY=1
SBX_ENABLE_HY2=1
SBX_ENABLE_SS=1
SBX_ENABLE_SOCKS=1
SBX_ENABLE_SUB=1
SBX_ENABLE_ANYTLS=1
SBX_ENABLE_TUIC=1
SBX_ENABLE_ADBLOCK=1
SBX_BLOCK_QUIC=0
SBX_HY2_UP_MBPS=""
SBX_HY2_DOWN_MBPS=""
SBX_CERTS_DIR="${TMP_WORK}/certs"
mkdir -p "$SBX_CERTS_DIR"

STATE_TEST="${TMP_WORK}/state.json"
CFG_TEST="${TMP_WORK}/config.json"
CLIENTS_TEST="${TMP_WORK}/clients"
SUB_TEST="${TMP_WORK}/sub"

TOK_ACTIVE="0123456789abcdef0123456789abcdef"
TOK_REVOKED="fedcba9876543210fedcba9876543210"
SS_SERVER_PSK="$(sbx_rand_b64_16)"

jq -n \
  --arg priv "$priv_k" \
  --arg pub "$pub_k" \
  --arg sid "0123456789abcdef" \
  --arg ss "$SS_SERVER_PSK" \
  --arg t_act "$TOK_ACTIVE" \
  --arg t_rev "$TOK_REVOKED" \
  '{
    schema_version: 3,
    server: {
      reality_private_key: $priv,
      reality_public_key: $pub,
      reality_short_id: $sid,
      ss2022_psk: $ss
    },
    clients: [
      {
        name: "alice",
        status: "active",
        uuid: "11111111-1111-4111-8111-111111111111",
        hy2_password: "hy2pass_alice",
        ss_psk: "AAAAAAAAAAAAAAAAAAAAAA==",
        socks_password: "sockspass_alice",
        anytls_password: "anytlspass_alice",
        tuic_password: "tuicpass_alice",
        sub_token: $t_act
      },
      {
        name: "bob_revoked",
        status: "revoked",
        uuid: "22222222-2222-4222-8222-222222222222",
        hy2_password: "hy2pass_bob",
        ss_psk: "BBBBBBBBBBBBBBBBBBBBBB==",
        socks_password: "sockspass_bob",
        anytls_password: "anytlspass_bob",
        tuic_password: "tuicpass_bob",
        sub_token: $t_rev
      }
    ]
  }' > "$STATE_TEST"

sbx_render_config "$STATE_TEST" "$CFG_TEST" 1 1 1 1 1 1
assert_eq "6" "$(jq '.inbounds | length' "$CFG_TEST")" "6 inbounds rendered (incl. AnyTLS & TUIC)"
assert_eq "::" "$(jq -r '.inbounds[0].listen' "$CFG_TEST")" "server listens on dual-stack ::"
assert_eq "1" "$(jq '.inbounds[0].users | length' "$CFG_TEST")" "revoked client filtered from VLESS"
assert_eq "1" "$(jq '.inbounds[4].users | length' "$CFG_TEST")" "revoked client filtered from AnyTLS"
assert_eq "anytls" "$(jq -r '.inbounds[4].type' "$CFG_TEST")" "inbound 4 type is anytls"
assert_eq '["h2","http/1.1"]' "$(jq -c '.inbounds[4].tls.alpn' "$CFG_TEST")" "AnyTLS server aligns ALPN [h2, http/1.1]"
assert_eq "false" "$(jq '.inbounds[1] | has("up_mbps") or has("down_mbps")' "$CFG_TEST")" "Hysteria2 server defaults to adaptive BBR (no 100Mbps cap)"
assert_eq "tuic" "$(jq -r '.inbounds[5].type' "$CFG_TEST")" "inbound 5 type is tuic"
assert_eq "bbr" "$(jq -r '.inbounds[5].congestion_control' "$CFG_TEST")" "TUIC inbound uses bbr congestion control"
assert_eq "alice" "$(jq -r '.inbounds[0].users[0].name' "$CFG_TEST")" "active client present in VLESS"
assert_eq "warn" "$(jq -r '.log.level' "$CFG_TEST")" "server log level defaults to warn"
assert_eq "true" "$(jq -r '.inbounds[1].ignore_client_bandwidth' "$CFG_TEST")" "Hysteria2 BBR mode enables ignore_client_bandwidth"
assert_eq "5s" "$(jq -r '.inbounds[5].auth_timeout' "$CFG_TEST")" "TUIC inbound auth_timeout is 5s"
assert_eq "20s" "$(jq -r '.inbounds[5].heartbeat' "$CFG_TEST")" "TUIC inbound heartbeat is 20s"
assert_eq "true" "$(jq -r '.inbounds[5].zero_rtt_handshake' "$CFG_TEST")" "TUIC inbound enables zero_rtt_handshake"
assert_eq "true" "$(jq -r '.dns.optimistic' "$CFG_TEST")" "server DNS enables optimistic cache"
assert_eq "true" "$(jq -r '.inbounds[0].tcp_fast_open' "$CFG_TEST")" "VLESS inbound enables tcp_fast_open"
assert_eq "sniff" "$(jq -r '.route.rules[0].action' "$CFG_TEST")" "route rule 0 sniffs bittorrent"
assert_eq '["bittorrent"]' "$(jq -c '.route.rules[0].sniffer' "$CFG_TEST")" "route rule 0 sniffer targets bittorrent"
assert_eq "reject" "$(jq -r '.route.rules[2].action' "$CFG_TEST")" "route rule 2 rejects bittorrent before DNS resolve"
assert_eq "resolve" "$(jq -r '.route.rules[3].action' "$CFG_TEST")" "route rule 3 is resolve"
assert_eq "null" "$(jq -r '.route.rules[3].strategy // null' "$CFG_TEST")" "dual-stack resolve omits forced ipv4_only/prefer_ipv6"
assert_eq "true" "$(jq -r '.route.rules[4].ip_is_private' "$CFG_TEST")" "route rule 4 checks ip_is_private"
assert_eq "reject" "$(jq -r '.route.rules[4].action' "$CFG_TEST")" "route rule 4 action is reject"
assert_eq "direct" "$(jq -r '.route.final' "$CFG_TEST")" "route final is direct"
assert_eq "dns-local" "$(jq -r '.route.default_domain_resolver' "$CFG_TEST")" "server route sets default_domain_resolver"
assert_eq "https://www.bing.com" "$(jq -r '.inbounds[1].masquerade' "$CFG_TEST")" "hysteria2 inbound sets masquerade"

sbx_generate_client_artifacts "$STATE_TEST" "$CLIENTS_TEST" "$SUB_TEST" "$SBX_DOMAIN" 1 1 1 1 1 1
assert_true "alice links.txt created" test -f "${CLIENTS_TEST}/alice/links.txt"
assert_true "alice shadowrocket.conf created" test -f "${CLIENTS_TEST}/alice/shadowrocket.conf"
assert_false "revoked bob client dir absent" test -d "${CLIENTS_TEST}/bob_revoked"
assert_false "revoked bob sub dir absent" test -d "${SUB_TEST}/${TOK_REVOKED}"

assert_true "VLESS link format & node name" grep -qE "^vless://11111111-1111-4111-8111-111111111111@test\.example\.com:8443\?.*security=reality.*#Tokyo-VLESS-Reality$" "${CLIENTS_TEST}/alice/links.txt"
assert_true "Hysteria2 link format (BBR default, no upmbps/downmbps)" grep -qE "^hysteria2://hy2pass_alice@test\.example\.com:8443/\?sni=test\.example\.com&alpn=h3#Tokyo-Hysteria2$" "${CLIENTS_TEST}/alice/links.txt"
assert_true "SS2022 link format & node name" grep -qE "^ss://[A-Za-z0-9_-]+@test\.example\.com:8444#Tokyo-Shadowsocks-2022$" "${CLIENTS_TEST}/alice/links.txt"
assert_true "AnyTLS link format with fp & RFC3986 encoded alpn" grep -qE "^anytls://anytlspass_alice@test\.example\.com:8447/\?sni=test\.example\.com&fp=chrome&alpn=h2%2Chttp%2F1\.1#Tokyo-AnyTLS$" "${CLIENTS_TEST}/alice/links.txt"
assert_true "TUIC link format & node name" grep -qE "^tuic://11111111-1111-4111-8111-111111111111:tuicpass_alice@test\.example\.com:8448\?congestion_control=bbr&alpn=h3&sni=test\.example\.com&udp_relay_mode=native&reduce_rtt=1&allow_insecure=0#Tokyo-TUIC$" "${CLIENTS_TEST}/alice/links.txt"
assert_true "Telegram SOCKS5 link format" grep -qE "^https://t\.me/socks\?server=test\.example\.com&port=8445&user=alice&pass=sockspass_alice$" "${CLIENTS_TEST}/alice/telegram-socks5.txt"
assert_false "Client JSON does NOT contain REALITY private key" grep -qF "$priv_k" "${CLIENTS_TEST}/alice/singbox.json"

assert_eq "auto-tcp" "$(jq -r '.outbounds[0].default' "${CLIENTS_TEST}/alice/singbox.json")" "Client JSON proxy selector defaults to stability-first auto-tcp"
assert_eq "urltest" "$(jq -r '.outbounds[1].type' "${CLIENTS_TEST}/alice/singbox.json")" "Client JSON auto outbound is urltest"
assert_eq "150" "$(jq -r '.outbounds[1].tolerance' "${CLIENTS_TEST}/alice/singbox.json")" "Client JSON urltest tolerance is 150ms"
assert_eq "5m" "$(jq -r '.outbounds[1].interval' "${CLIENTS_TEST}/alice/singbox.json")" "Client JSON urltest interval is 5m"
assert_eq "false" "$(jq -r '.outbounds[1].interrupt_exist_connections' "${CLIENTS_TEST}/alice/singbox.json")" "Client JSON urltest preserves existing SSH/long connections on switch"
assert_eq "30s" "$(jq -r '.outbounds[2].tcp_keep_alive' "${CLIENTS_TEST}/alice/singbox.json")" "Client JSON sets 30s anti-NAT-drop tcp_keep_alive"
assert_eq "15s" "$(jq -r '.outbounds[2].tcp_keep_alive_interval' "${CLIENTS_TEST}/alice/singbox.json")" "Client JSON sets 15s tcp_keep_alive_interval"
assert_true "All TCP outbounds set 30s/15s keepalive" jq -e '[.outbounds[] | select(.type=="vless" or .type=="shadowsocks" or .type=="anytls") | (.tcp_keep_alive=="30s" and .tcp_keep_alive_interval=="15s")] | all' "${CLIENTS_TEST}/alice/singbox.json" >/dev/null
assert_eq "auto-udp" "$(jq -r '.outbounds[] | select(.tag=="media") | .default' "${CLIENTS_TEST}/alice/singbox.json")" "Client JSON media group defaults to auto-udp when UDP protocols enabled"
assert_eq "auto-tcp" "$(jq -r '.outbounds[] | select(.tag=="ai") | .default' "${CLIENTS_TEST}/alice/singbox.json")" "Client JSON ai group defaults to auto-tcp"
assert_eq "Tokyo-VLESS-Reality" "$(jq -r '.outbounds[] | select(.tag=="ssh") | .default' "${CLIENTS_TEST}/alice/singbox.json")" "Client JSON ssh group defaults to IPv4 VLESS-Reality"
assert_true "Client JSON routes TCP port 22 to ssh group" jq -e '.route.rules[] | select(.network=="tcp" and (.port | index(22)) and .outbound=="ssh")' "${CLIENTS_TEST}/alice/singbox.json" >/dev/null
assert_true "Client JSON auto-udp has 5m/150/no-interrupt and only UDP nodes" jq -e '.outbounds[] | select(.tag=="auto-udp") | .interval=="5m" and .tolerance==150 and .interrupt_exist_connections==false and .outbounds==["Tokyo-Hysteria2","Tokyo-TUIC"]' "${CLIENTS_TEST}/alice/singbox.json" >/dev/null
assert_eq "warn" "$(jq -r '.log.level' "${CLIENTS_TEST}/alice/singbox.json")" "Client JSON log level defaults to warn"
assert_eq "dns-direct" "$(jq -r '.outbounds[2].domain_resolver.server' "${CLIENTS_TEST}/alice/singbox.json")" "Client JSON proxy outbound uses dns-direct resolver"
assert_eq "prefer_ipv4" "$(jq -r '.outbounds[2].domain_resolver.strategy' "${CLIENTS_TEST}/alice/singbox.json")" "Client JSON proxy outbound preserves dual-stack prefer_ipv4"
assert_eq "2" "$(jq '.inbounds | length' "${CLIENTS_TEST}/alice/singbox.json")" "Client JSON includes TUN + local mixed inbound"
assert_eq "mixed" "$(jq -r '.inbounds[1].type' "${CLIENTS_TEST}/alice/singbox.json")" "Client JSON inbound 1 is local mixed proxy"
assert_eq "2" "$(jq '.inbounds[0].address | length' "${CLIENTS_TEST}/alice/singbox.json")" "Client JSON TUN has IPv4+IPv6 addresses to prevent IPv6 bypass leak"
assert_eq "false" "$(jq '.inbounds[0] | has("stack")' "${CLIENTS_TEST}/alice/singbox.json")" "Client JSON TUN omits deprecated stack field for 1.14/1.15+ compatibility"
assert_eq "1400" "$(jq -r '.inbounds[0].mtu' "${CLIENTS_TEST}/alice/singbox.json")" "Client JSON TUN sets mtu 1400"
assert_eq "dns-direct" "$(jq -r '.route.default_domain_resolver.server' "${CLIENTS_TEST}/alice/singbox.json")" "Client JSON route sets default_domain_resolver to dns-direct"
assert_eq "dns-remote" "$(jq -r '.dns.final' "${CLIENTS_TEST}/alice/singbox.json")" "Client JSON dns.final defaults to dns-remote"
assert_eq "ipv4_only" "$(jq -r '.dns.strategy' "${CLIENTS_TEST}/alice/singbox.json")" "Client JSON dns.strategy is ipv4_only (safe on IPv4-only networks)"
assert_eq "true" "$(jq -r '.dns.optimistic' "${CLIENTS_TEST}/alice/singbox.json")" "Client JSON enables 1.14+ optimistic DNS caching"
assert_eq "true" "$(jq -r '.experimental.cache_file.store_dns' "${CLIENTS_TEST}/alice/singbox.json")" "Client JSON enables 1.14+ store_dns persistence"
assert_eq "127.0.0.1:9090" "$(jq -r '.experimental.clash_api.external_controller' "${CLIENTS_TEST}/alice/singbox.json")" "Client JSON enables local clash_api controller"
assert_eq "23" "$(jq '.route.rule_set | length' "${CLIENTS_TEST}/alice/singbox.json")" "Client JSON includes 23 official .srs rule_sets (with apple@cn, icloud@cn & geoip-telegram)"
assert_true "Client JSON uses official GitHub raw URLs for .srs" jq -e '[.route.rule_set[].url | (startswith("https://raw.githubusercontent.com/SagerNet/") or startswith("https://raw.githubusercontent.com/MetaCubeX/meta-rules-dat/"))] | all' "${CLIENTS_TEST}/alice/singbox.json" >/dev/null
assert_true "Client JSON includes adblock reject rule" jq -e '.route.rules[] | select(.rule_set=="geosite-category-ads-all" and .action=="reject")' "${CLIENTS_TEST}/alice/singbox.json" >/dev/null
assert_true "Client JSON routes AI services to ai group" jq -e '.route.rules[] | select((.rule_set | index("geosite-anthropic")) and .outbound=="ai")' "${CLIENTS_TEST}/alice/singbox.json" >/dev/null
assert_true "Client JSON routes streaming to media group" jq -e '.route.rules[] | select((.rule_set | index("geosite-youtube")) and .outbound=="media")' "${CLIENTS_TEST}/alice/singbox.json" >/dev/null
assert_false "Client JSON omits global QUIC reject by default" jq -e '.route.rules[] | select(.protocol=="quic" and .action=="reject")' "${CLIENTS_TEST}/alice/singbox.json" >/dev/null
assert_eq "proxy-http" "$(jq -r '.route.default_http_client' "${CLIENTS_TEST}/alice/singbox.json")" "Client JSON uses 1.14+ default_http_client"
assert_false "Client JSON omits deprecated download_detour" grep -qF "download_detour" "${CLIENTS_TEST}/alice/singbox.json"
assert_true "Client JSON AnyTLS outbound sets ALPN" jq -e '.outbounds[] | select(.type=="anytls" and .tls.alpn==["h2","http/1.1"])' "${CLIENTS_TEST}/alice/singbox.json" >/dev/null
assert_true "Client JSON Hysteria2 outbound omits up_mbps/down_mbps by default" jq -e '.outbounds[] | select(.type=="hysteria2") | (has("up_mbps") | not) and (has("down_mbps") | not)' "${CLIENTS_TEST}/alice/singbox.json" >/dev/null
assert_eq "true" "$(jq -r '.inbounds[] | select(.type=="tun") | .strict_route' "${CLIENTS_TEST}/alice/singbox.json")" "Client JSON enables tun strict_route"
assert_true "Client JSON routes geoip-telegram to proxy" jq -e '.route.rules[] | select(.rule_set=="geoip-telegram" and .outbound=="proxy")' "${CLIENTS_TEST}/alice/singbox.json" >/dev/null
assert_eq "true" "$(jq -r '.dns.reverse_mapping' "${CLIENTS_TEST}/alice/singbox.json")" "Client JSON enables dns.reverse_mapping"
assert_eq "3" "$(jq '.dns.servers | length' "${CLIENTS_TEST}/alice/singbox.json")" "Client JSON removes unused backup DNS servers"
assert_true "Clash YAML uses IP-based DoH 8.8.8.8 instead of dns.google" python3 -c '
import sys
txt = open(sys.argv[1]).read()
assert "https://8.8.8.8/dns-query#Proxy" in txt
assert "dns.google" not in txt
' "${CLIENTS_TEST}/alice/clash.yaml"

assert_true "Clash YAML generated with TUN, Auto-TCP priority, AI, AdBlock, AnyTLS pool, clean DNS, proper GEOIP order" python3 -c '
import sys
txt = open(sys.argv[1]).read()
assert "log-level: warning" in txt and "ipv6: false" in txt
assert "keep-alive-idle: 30" in txt
assert "store-selected: true" in txt and "store-fake-ip: true" in txt
assert "tun:\n  enable: false" in txt and "fdfe:dcba:9876::1/126" in txt
assert "name: Fallback" in txt and "type: fallback" in txt
assert "name: Auto-UDP" in txt and "name: SSH" in txt
assert "name: AI" in txt
assert "fallback-filter:" not in txt
assert "\"min-idle-session\": 2" in txt and "\"max-udp-relay-packet-size\": 1380" in txt
assert "interval: 300" in txt and "tolerance: 150" in txt and "max-failed-times: 2" in txt and "timeout: 5000" in txt and "lazy: true" in txt
assert "AND,((NETWORK,TCP),(DST-PORT,22)),SSH" in txt
assert "GEOSITE,category-ads-all,REJECT" in txt
assert "GEOSITE,apple@cn,DIRECT" in txt and "GEOSITE,apple,DIRECT" not in txt
assert "DOMAIN-SUFFIX,cursor.com,AI" in txt and "DOMAIN-SUFFIX,spotify.com,Media" in txt
assert "DOMAIN-SUFFIX,windowsupdate.com,DIRECT" in txt and "+.weixin.qq.com" in txt
assert "GEOSITE,anthropic,AI" in txt and "GEOSITE,google-gemini,AI" in txt
assert "+.bilivideo.com" in txt and "+.acgvideo.com" in txt and "+.xhscdn.com" in txt
assert txt.index("GEOSITE,openai,AI") < txt.index("GEOIP,TELEGRAM,Proxy,no-resolve") < txt.index("GEOIP,CN,DIRECT")
assert "Tokyo-VLESS-Reality" in txt and "Tokyo-Hysteria2" in txt and "Tokyo-AnyTLS" in txt and "Tokyo-TUIC" in txt
' "${CLIENTS_TEST}/alice/clash.yaml"

assert_true "Shadowrocket conf contains ChinaMax_Domain.list, ChinaIPs.list, foreign rules before GEOIP,CN,DIRECT, FINAL,PROXY" python3 -c '
import sys
txt = open(sys.argv[1]).read()
assert "[General]" in txt and "[Rule]" in txt
assert "ChinaMax_Domain.list,DIRECT" in txt
assert "ChinaIPs.list,DIRECT" in txt
assert "GEOIP,CN,DIRECT" in txt and "FINAL,PROXY" in txt
assert txt.index("DOMAIN-SUFFIX,openai.com,PROXY") < txt.index("GEOIP,CN,DIRECT")
assert "DOMAIN,test.example.com,DIRECT" in txt
' "${CLIENTS_TEST}/alice/shadowrocket.conf"

echo "=== 5. Subscription HTTPS Server Functional Test ==="
openssl req -x509 -newkey rsa:2048 -nodes -keyout "${SBX_CERTS_DIR}/privkey.pem" -out "${SBX_CERTS_DIR}/fullchain.pem" -days 1 -subj "/CN=127.0.0.1" >/dev/null 2>&1
if [[ -x "/opt/sing-box/sing-box" ]]; then
  assert_true "sing-box check rendered test server config (zero warnings)" bash -c '! /opt/sing-box/sing-box check -c "'"$CFG_TEST"'" 2>&1 | grep -iE "warn|fatal|error"'
  assert_true "sing-box check rendered test client config QUIC=0 (zero warnings)" bash -c '! /opt/sing-box/sing-box check -c "'"${CLIENTS_TEST}/alice/singbox.json"'" 2>&1 | grep -iE "warn|fatal|error"'
  SBX_BLOCK_QUIC=1 SBX_IPV6_ADDR="2001:4860:4860::8888" SBX_SSH_PORTS="2222,2200" sbx_generate_client_artifacts "$STATE_TEST" "$CLIENTS_TEST" "$SUB_TEST" "$SBX_DOMAIN" 1 1 1 1 1 1
  assert_true "sing-box check rendered test client config QUIC=1 + Dual-Stack IPv6 nodes (zero warnings)" bash -c '! /opt/sing-box/sing-box check -c "'"${CLIENTS_TEST}/alice/singbox.json"'" 2>&1 | grep -iE "warn|fatal|error"'
  assert_true "Dual-Stack IPv6 isolated from auto/auto-tcp/auto-udp, Base64 defaults IPv4-only, SSH custom ports applied" python3 -c '
import json, yaml, sys
sb = json.load(open(sys.argv[1]))
cl = yaml.safe_load(open(sys.argv[2]))
lk = open(sys.argv[3]).read()
outs = {o["tag"]: o for o in sb["outbounds"]}
assert "Tokyo-VLESS-Reality-IPv6" in outs and "Tokyo-TUIC-IPv6" in outs
assert "ipv6" in outs and "Tokyo-VLESS-Reality-IPv6" in outs["ipv6"]["outbounds"]
for g in ("auto", "auto-tcp", "auto-udp"):
    assert all(not t.endswith("-IPv6") for t in outs[g]["outbounds"]), f"{g} should exclude IPv6"
ssh_rules = [r for r in sb["route"]["rules"] if r.get("outbound") == "ssh"]
assert len(ssh_rules) == 1 and ssh_rules[0]["port"] == [22, 2222, 2200]
cgroups = {g["name"]: g for g in cl["proxy-groups"]}
cnames = [p["name"] for p in cl["proxies"]]
assert "Tokyo-VLESS-Reality-IPv6" in cnames and cl["ipv6"] is True
assert "IPv6" in cgroups and "Tokyo-VLESS-Reality-IPv6" in cgroups["IPv6"]["proxies"]
for g in ("Auto", "Auto-TCP", "Auto-UDP", "Fallback"):
    assert all(not p.endswith("-IPv6") for p in cgroups[g]["proxies"]), f"Clash {g} should exclude IPv6"
assert cgroups["Media"]["proxies"][0] == "Auto-UDP"
assert cgroups["SSH"]["proxies"][0] == "Tokyo-VLESS-Reality"
assert "AND,((NETWORK,TCP),(DST-PORT,2222)),SSH" in cl["rules"]
assert "AND,((NETWORK,TCP),(DST-PORT,2200)),SSH" in cl["rules"]
assert "@[2001:4860:4860::8888]:8443" not in lk, "Base64 links.txt should default to IPv4-only"
' "${CLIENTS_TEST}/alice/singbox.json" "${CLIENTS_TEST}/alice/clash.yaml" "${CLIENTS_TEST}/alice/links.txt"
  SBX_BLOCK_QUIC=1 SBX_IPV6_ADDR="2001:4860:4860::8888" SBX_SUB_BASE64_IPV6=1 sbx_generate_client_artifacts "$STATE_TEST" "$CLIENTS_TEST" "$SUB_TEST" "$SBX_DOMAIN" 1 1 1 1 1 1
  assert_true "SBX_SUB_BASE64_IPV6=1 appends IPv6 URIs to links.txt" grep -qF "@[2001:4860:4860::8888]:8443" "${CLIENTS_TEST}/alice/links.txt"
  SBX_BLOCK_QUIC=1 SBX_IPV6_ADDR="" sbx_generate_client_artifacts "$STATE_TEST" "$CLIENTS_TEST" "$SUB_TEST" "$SBX_DOMAIN" 0 1 1 1 1 0
  assert_true "sing-box check TCP-only client config without UDP nodes (zero warnings)" bash -c '! /opt/sing-box/sing-box check -c "'"${CLIENTS_TEST}/alice/singbox.json"'" 2>&1 | grep -iE "warn|fatal|error"'
  assert_true "Media falls back to auto-tcp/Auto-TCP when Hy2 & TUIC disabled" python3 -c '
import json, yaml, sys
sb = json.load(open(sys.argv[1]))
cl = yaml.safe_load(open(sys.argv[2]))
outs = {o["tag"]: o for o in sb["outbounds"]}
assert "auto-udp" not in outs and outs["media"]["default"] == "auto-tcp"
cgroups = {g["name"]: g for g in cl["proxy-groups"]}
assert "Auto-UDP" not in cgroups and cgroups["Media"]["proxies"][0] == "Auto-TCP"
' "${CLIENTS_TEST}/alice/singbox.json" "${CLIENTS_TEST}/alice/clash.yaml"
  SBX_BLOCK_QUIC=1 SBX_IPV6_ADDR="2001:4860:4860::8888" sbx_generate_client_artifacts "$STATE_TEST" "$CLIENTS_TEST" "$SUB_TEST" "$SBX_DOMAIN" 1 1 1 1 1 1
fi
SUB_PORT_TEST="$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1]); s.close()')"

python3 "${ROOT_DIR}/templates/sub-server.py" \
  --bind 127.0.0.1 \
  --port "$SUB_PORT_TEST" \
  --cert "${SBX_CERTS_DIR}/fullchain.pem" \
  --key "${SBX_CERTS_DIR}/privkey.pem" \
  --root "$SUB_TEST" &
SUB_PID=$!
trap 'kill "$SUB_PID" 2>/dev/null || true; rm -rf "$TMP_WORK"' EXIT

for _ in 1 2 3 4 5 6 7 8 9 10; do
  if python3 -c "import socket; s=socket.create_connection(('127.0.0.1', ${SUB_PORT_TEST}), 0.2); s.close()" 2>/dev/null; then
    break
  fi
  sleep 0.2
done

py_http_test() {
  python3 - "$SUB_PORT_TEST" "$TOK_ACTIVE" << 'EOF'
import ssl, sys, urllib.request, urllib.error

port, tok = sys.argv[1], sys.argv[2]
ctx = ssl._create_unverified_context()

def req(path):
    try:
        with urllib.request.urlopen(f"https://127.0.0.1:{port}{path}", context=ctx, timeout=3) as r:
            return r.status, dict(r.headers), r.read().decode("utf-8")
    except urllib.error.HTTPError as e:
        return e.code, {}, ""

c1, h1, b1 = req(f"/sub/{tok}")
assert c1 == 200 and len(b1) > 10 and h1.get("Profile-Update-Interval") == "24" and "base64:" in (h1.get("profile-title") or h1.get("Profile-Title") or ""), f"valid base64 sub failed: {c1} {h1}"
c2, h2, b2 = req(f"/sub/{tok}/singbox")
assert c2 == 200 and '"selector"' in b2 and "sing-box.json" in h2.get("Content-Disposition", ""), f"valid singbox sub failed: {c2}"
c2_clash, h2_clash, b2_clash = req(f"/sub/{tok}/clash")
assert c2_clash == 200 and "proxy-groups:" in b2_clash and "sing-box-clash.yaml" in h2_clash.get("Content-Disposition", ""), f"valid clash sub failed: {c2_clash}"
c2_sr, h2_sr, b2_sr = req(f"/sub/{tok}/shadowrocket.conf")
assert c2_sr == 200 and "[General]" in b2_sr and "sing-box-shadowrocket.conf" in h2_sr.get("Content-Disposition", ""), f"shadowrocket conf expected 200 got {c2_sr}"
c3, _, _ = req("/sub/00000000000000000000000000000000")
assert c3 == 404, f"wrong token expected 404 got {c3}"
c4, _, _ = req("/sub/../../etc/passwd")
assert c4 == 404, f"path traversal expected 404 got {c4}"
c5, _, _ = req("/")
assert c5 == 404, f"root expected 404 got {c5}"
print("HTTPS_SUB_TESTS_OK")
EOF
}

assert_true "HTTPS sub server endpoints & headers (200 valid, 404 invalid/traversal/root)" py_http_test

echo "=== 6. Deploy-Cert Domain Guard Test ==="
DC_WORK="${TMP_WORK}/deploy-cert-test"
mkdir -p "${DC_WORK}/certs" "${DC_WORK}/live/test.example.com" "${DC_WORK}/live/other.example.com"
printf 'OLD_CERT' > "${DC_WORK}/certs/fullchain.pem"
printf 'OLD_KEY'  > "${DC_WORK}/certs/privkey.pem"
printf 'NEW_TARGET_CERT' > "${DC_WORK}/live/test.example.com/fullchain.pem"
printf 'NEW_TARGET_KEY'  > "${DC_WORK}/live/test.example.com/privkey.pem"
printf 'OTHER_CERT' > "${DC_WORK}/live/other.example.com/fullchain.pem"
printf 'OTHER_KEY'  > "${DC_WORK}/live/other.example.com/privkey.pem"
printf 'SBX_DOMAIN=test.example.com\n' > "${DC_WORK}/deploy.env"

SBX_CERTS_DIR="${DC_WORK}/certs" SBX_DEPLOY_ENV="${DC_WORK}/deploy.env" \
  RENEWED_LINEAGE="${DC_WORK}/live/other.example.com" \
  bash "${ROOT_DIR}/templates/deploy-cert.sh"
assert_eq "OLD_CERT" "$(cat "${DC_WORK}/certs/fullchain.pem")" "deploy-cert.sh ignores unrelated domain renewal"

SBX_CERTS_DIR="${DC_WORK}/certs" SBX_DEPLOY_ENV="${DC_WORK}/deploy.env" \
  RENEWED_LINEAGE="${DC_WORK}/live/test.example.com" \
  bash "${ROOT_DIR}/templates/deploy-cert.sh"
assert_eq "NEW_TARGET_CERT" "$(cat "${DC_WORK}/certs/fullchain.pem")" "deploy-cert.sh deploys matching domain renewal"

echo "=== 7. Global dcx CLI Cross-Directory Test ==="
assert_true "dcx help works from /tmp outside repo dir" bash -c "cd /tmp && SBX_REPO_DIR='${ROOT_DIR}' bash '${ROOT_DIR}/templates/dcx.sh' help | grep -q 'dcx qr'"
assert_true "dcx show works from /tmp with isolated state" bash -c "cd /tmp && SBX_REPO_DIR='${ROOT_DIR}' SBX_STATE_FILE='${STATE_TEST}' SBX_CLIENTS_DIR='${CLIENTS_TEST}' SBX_SUB_DIR='${SUB_TEST}' SBX_DEPLOY_ENV='${DC_WORK}/deploy.env' bash '${ROOT_DIR}/templates/dcx.sh' | grep -q '一键导入订阅链接'"
assert_true "dcx list works from /tmp with isolated state" bash -c "cd /tmp && SBX_REPO_DIR='${ROOT_DIR}' SBX_STATE_FILE='${STATE_TEST}' SBX_DEPLOY_ENV='${DC_WORK}/deploy.env' bash '${ROOT_DIR}/templates/dcx.sh' list | grep -q 'alice'"

SOCKS_CFG_TEST="${DC_WORK}/socks-config.json"
assert_true "dcx socks off disables socks5-in and removes telegram-socks5.txt" bash -c "cd /tmp && SBX_REPO_DIR='${ROOT_DIR}' SBX_CORE_BIN=/nonexistent SBX_ETC_DIR='${DC_WORK}' SBX_DEPLOY_ENV='${DC_WORK}/deploy.env' SBX_STATE_FILE='${STATE_TEST}' SBX_CONFIG_FILE='${SOCKS_CFG_TEST}' SBX_CLIENTS_DIR='${CLIENTS_TEST}' SBX_SUB_DIR='${SUB_TEST}' SBX_CERTS_DIR='${SBX_CERTS_DIR}' bash '${ROOT_DIR}/templates/dcx.sh' socks off >/dev/null && ! test -f '${CLIENTS_TEST}/alice/telegram-socks5.txt' && test \"\$(jq '[.inbounds[] | select(.type==\"socks\")] | length' '${SOCKS_CFG_TEST}')\" = '0'"
assert_true "dcx socks on re-enables socks5-in and restores telegram-socks5.txt" bash -c "cd /tmp && SBX_REPO_DIR='${ROOT_DIR}' SBX_CORE_BIN=/nonexistent SBX_ETC_DIR='${DC_WORK}' SBX_DEPLOY_ENV='${DC_WORK}/deploy.env' SBX_STATE_FILE='${STATE_TEST}' SBX_CONFIG_FILE='${SOCKS_CFG_TEST}' SBX_CLIENTS_DIR='${CLIENTS_TEST}' SBX_SUB_DIR='${SUB_TEST}' SBX_CERTS_DIR='${SBX_CERTS_DIR}' bash '${ROOT_DIR}/templates/dcx.sh' socks on >/dev/null && test -f '${CLIENTS_TEST}/alice/telegram-socks5.txt' && test \"\$(jq '[.inbounds[] | select(.type==\"socks\")] | length' '${SOCKS_CFG_TEST}')\" = '1'"
assert_true "dcx ipv6 on enables IPv6 URIs in Base64 links.txt" bash -c "cd /tmp && SBX_REPO_DIR='${ROOT_DIR}' SBX_ETC_DIR='${DC_WORK}' SBX_DEPLOY_ENV='${DC_WORK}/deploy.env' SBX_STATE_FILE='${STATE_TEST}' SBX_CLIENTS_DIR='${CLIENTS_TEST}' SBX_SUB_DIR='${SUB_TEST}' SBX_CERTS_DIR='${SBX_CERTS_DIR}' SBX_IPV6_ADDR='2001:4860:4860::8888' bash '${ROOT_DIR}/templates/dcx.sh' ipv6 on >/dev/null && grep -qF '@[2001:4860:4860::8888]:8443' '${CLIENTS_TEST}/alice/links.txt'"
assert_true "dcx ipv6 off restores IPv4-only Base64 links.txt" bash -c "cd /tmp && SBX_REPO_DIR='${ROOT_DIR}' SBX_ETC_DIR='${DC_WORK}' SBX_DEPLOY_ENV='${DC_WORK}/deploy.env' SBX_STATE_FILE='${STATE_TEST}' SBX_CLIENTS_DIR='${CLIENTS_TEST}' SBX_SUB_DIR='${SUB_TEST}' SBX_CERTS_DIR='${SBX_CERTS_DIR}' SBX_IPV6_ADDR='2001:4860:4860::8888' bash '${ROOT_DIR}/templates/dcx.sh' ipv6 off >/dev/null && ! grep -qF '@[2001:4860:4860::8888]:8443' '${CLIENTS_TEST}/alice/links.txt'"
assert_true "dcx ipv6 status prints current export state" bash -c "cd /tmp && SBX_REPO_DIR='${ROOT_DIR}' SBX_ETC_DIR='${DC_WORK}' SBX_DEPLOY_ENV='${DC_WORK}/deploy.env' SBX_STATE_FILE='${STATE_TEST}' SBX_CLIENTS_DIR='${CLIENTS_TEST}' SBX_SUB_DIR='${SUB_TEST}' SBX_CERTS_DIR='${SBX_CERTS_DIR}' bash '${ROOT_DIR}/templates/dcx.sh' ipv6 | grep -q '已关闭'"

echo "=== Summary: PASS=$PASS_CNT FAIL=$FAIL_CNT ==="
if (( FAIL_CNT > 0 )); then
  exit 1
fi
