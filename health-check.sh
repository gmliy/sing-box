#!/usr/bin/env bash
# Health check and TEST_REPORT.md generator for sing-box-deployment

set -Eeuo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/common.sh
source "${SCRIPT_DIR}/lib/common.sh"

sbx_setup_trap

REPORT_OUT="${SCRIPT_DIR}/TEST_REPORT.md"

check_port_listen() {
  local proto="$1"
  local port="$2"
  local proc="$3"
  if ! command -v ss >/dev/null 2>&1; then
    echo "NOT TESTED"
    return
  fi
  local flag="-tlpn"
  if [[ "$proto" == "udp" ]]; then
    flag="-ulpn"
  fi
  local ss_out
  ss_out="$(ss "$flag" 2>/dev/null || true)"
  if grep -qE ":${port}\b.*\"${proc}\"" <<< "$ss_out"; then
    echo "PASS"
  else
    echo "FAIL"
  fi
}

main() {
  sbx_require_root
  sbx_load_env

  local st_svc="FAIL"
  local st_sub_svc="NOT TESTED"
  if command -v systemctl >/dev/null 2>&1; then
    if systemctl is-active --quiet sing-box.service; then
      st_svc="PASS"
    fi
    if [[ "$SBX_ENABLE_SUB" == "1" ]]; then
      if systemctl is-active --quiet sing-box-sub.service; then
        st_sub_svc="PASS"
      elif ! sbx_certs_valid; then
        st_sub_svc="BLOCKED"
      else
        st_sub_svc="FAIL"
      fi
    fi
  else
    st_svc="NOT TESTED"
  fi

  local st_listen_reality st_listen_hy2 st_listen_ss_tcp st_listen_ss_udp st_listen_socks st_listen_sub st_listen_anytls st_listen_tuic
  if [[ "$SBX_ENABLE_REALITY" == "1" ]]; then
    st_listen_reality="$(check_port_listen tcp "$SBX_REALITY_PORT" "sing-box")"
  else
    st_listen_reality="NOT TESTED"
  fi
  if [[ "$SBX_ENABLE_HY2" == "1" ]] && sbx_certs_valid; then
    st_listen_hy2="$(check_port_listen udp "$SBX_HY2_PORT" "sing-box")"
  elif [[ "$SBX_ENABLE_HY2" == "1" ]]; then
    st_listen_hy2="BLOCKED"
  else
    st_listen_hy2="NOT TESTED"
  fi
  if [[ "$SBX_ENABLE_SS" == "1" ]]; then
    st_listen_ss_tcp="$(check_port_listen tcp "$SBX_SS_PORT" "sing-box")"
    st_listen_ss_udp="$(check_port_listen udp "$SBX_SS_PORT" "sing-box")"
  else
    st_listen_ss_tcp="NOT TESTED"
    st_listen_ss_udp="NOT TESTED"
  fi
  if [[ "$SBX_ENABLE_SOCKS" == "1" ]]; then
    st_listen_socks="$(check_port_listen tcp "$SBX_SOCKS_PORT" "sing-box")"
  else
    st_listen_socks="NOT TESTED"
  fi
  if [[ "$SBX_ENABLE_ANYTLS" == "1" ]] && sbx_certs_valid; then
    st_listen_anytls="$(check_port_listen tcp "$SBX_ANYTLS_PORT" "sing-box")"
  elif [[ "$SBX_ENABLE_ANYTLS" == "1" ]]; then
    st_listen_anytls="BLOCKED"
  else
    st_listen_anytls="NOT TESTED"
  fi
  if [[ "$SBX_ENABLE_TUIC" == "1" ]] && sbx_certs_valid; then
    st_listen_tuic="$(check_port_listen udp "$SBX_TUIC_PORT" "sing-box")"
  elif [[ "$SBX_ENABLE_TUIC" == "1" ]]; then
    st_listen_tuic="BLOCKED"
  else
    st_listen_tuic="NOT TESTED"
  fi
  if [[ "$SBX_ENABLE_SUB" == "1" ]] && sbx_certs_valid; then
    st_listen_sub="$(check_port_listen tcp "$SBX_SUB_PORT" "python3")"
  elif [[ "$SBX_ENABLE_SUB" == "1" ]]; then
    st_listen_sub="BLOCKED"
  else
    st_listen_sub="NOT TESTED"
  fi

  # Certificate check (>14 days threshold)
  local st_cert="BLOCKED"
  local cert_days="N/A"
  if [[ -f "${SBX_CERTS_DIR}/fullchain.pem" && -f "${SBX_CERTS_DIR}/privkey.pem" ]]; then
    if sbx_certs_valid; then
      local end_epoch now_epoch
      end_epoch="$(date -d "$(openssl x509 -in "${SBX_CERTS_DIR}/fullchain.pem" -noout -enddate | cut -d= -f2)" +%s 2>/dev/null || echo 0)"
      now_epoch="$(date +%s)"
      cert_days=$(( (end_epoch - now_epoch) / 86400 ))
      if (( cert_days > 14 )); then
        st_cert="PASS"
      else
        st_cert="FAIL"
      fi
    else
      st_cert="FAIL"
    fi
  fi

  # REALITY local handshake forwarding check
  local st_reality_hs="FAIL"
  if [[ "$st_listen_reality" == "PASS" ]]; then
    local hs_out
    hs_out="$(echo | timeout 5 openssl s_client -connect "127.0.0.1:${SBX_REALITY_PORT}" -servername "$SBX_REALITY_DEST" 2>/dev/null | openssl x509 -noout -subject 2>/dev/null || true)"
    if [[ -n "$hs_out" ]]; then
      st_reality_hs="PASS"
    fi
  else
    st_reality_hs="NOT TESTED"
  fi

  # Local HTTPS subscription 200 check
  local st_sub_http="BLOCKED"
  if [[ "$SBX_ENABLE_SUB" == "1" ]] && sbx_certs_valid && [[ "$st_sub_svc" == "PASS" ]]; then
    local first_tok
    first_tok="$(jq -r '.clients[] | select(.status=="active") | .sub_token' "$SBX_STATE_FILE" 2>/dev/null | head -n1 || true)"
    if [[ -n "$first_tok" ]]; then
      local code
      code="$(curl -sk --resolve "${SBX_DOMAIN}:${SBX_SUB_PORT}:127.0.0.1" -o /dev/null -w '%{http_code}' "https://${SBX_DOMAIN}:${SBX_SUB_PORT}/sub/${first_tok}" || echo "000")"
      if [[ "$code" == "200" ]]; then
        st_sub_http="PASS"
      else
        st_sub_http="FAIL"
      fi
    else
      st_sub_http="FAIL"
    fi
  elif [[ "$SBX_ENABLE_SUB" != "1" ]]; then
    st_sub_http="NOT TESTED"
  fi

  # Journal errors in last 1h
  local st_journal="PASS"
  local err_cnt="0"
  if command -v journalctl >/dev/null 2>&1; then
    err_cnt="$(journalctl -u sing-box.service --since "1 hour ago" -p err --no-pager -q 2>/dev/null | wc -l || echo 0)"
    if (( err_cnt > 0 )); then
      st_journal="FAIL"
    fi
  else
    st_journal="NOT TESTED"
  fi

  # Site regression
  local st_site="NOT TESTED"
  if [[ -n "$SBX_SITE_URL" ]]; then
    local scode
    scode="$(curl -sSL -o /dev/null -w '%{http_code}' --max-time 10 "$SBX_SITE_URL" || echo "000")"
    if [[ "$scode" =~ ^[23][0-9][0-9]$ ]]; then
      st_site="PASS"
    else
      st_site="FAIL"
    fi
  fi

  cat > "$REPORT_OUT" <<EOF
# TEST_REPORT

Generated: $(date -u '+%Y-%m-%d %H:%M:%S UTC')

| Check | Status | Notes |
| --- | --- | --- |
| sing-box.service active | $st_svc | systemctl is-active |
| sing-box-sub.service active | $st_sub_svc | systemctl is-active |
| Local listen REALITY (TCP/$SBX_REALITY_PORT) | $st_listen_reality | ss -tlpn sing-box |
| Local listen Hysteria2 (UDP/$SBX_HY2_PORT) | $st_listen_hy2 | ss -ulpn sing-box |
| Local listen SS2022 (TCP/$SBX_SS_PORT) | $st_listen_ss_tcp | ss -tlpn sing-box |
| Local listen SS2022 (UDP/$SBX_SS_PORT) | $st_listen_ss_udp | ss -ulpn sing-box |
| Local listen SOCKS5 (TCP/$SBX_SOCKS_PORT) | $st_listen_socks | ss -tlpn sing-box |
| Local listen AnyTLS (TCP/$SBX_ANYTLS_PORT) | $st_listen_anytls | ss -tlpn sing-box |
| Local listen TUIC (UDP/$SBX_TUIC_PORT) | $st_listen_tuic | ss -ulpn sing-box |
| Local listen Subscription (TCP/$SBX_SUB_PORT) | $st_listen_sub | ss -tlpn python3 |
| Certificate match & >14d | $st_cert | Days remaining: $cert_days |
| Local REALITY handshake ($SBX_REALITY_DEST) | $st_reality_hs | openssl s_client local |
| Local Subscription HTTPS 200 | $st_sub_http | curl local resolve |
| Journal errors (last 1h) | $st_journal | Error lines: $err_cnt |
| Existing website regression | $st_site | URL: ${SBX_SITE_URL:-<none>} |
| Public port reachability | NOT TESTED | Cannot verify external firewall/ISP from local host |
| Real mobile/desktop client connection | NOT TESTED | Requires external client verification |
EOF

  cat "$REPORT_OUT"
}

main "$@"
