#!/usr/bin/env bash
# Status overview script for sing-box-deployment

set -Eeuo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/common.sh
source "${SCRIPT_DIR}/lib/common.sh"

sbx_setup_trap

main() {
  sbx_require_root
  sbx_load_env

  echo "=== sing-box Deployment Status ==="
  if [[ -x "$SBX_CORE_BIN" ]]; then
    echo "Binary: $SBX_CORE_BIN ($("$SBX_CORE_BIN" version 2>/dev/null | head -n1 || echo 'unknown'))"
  else
    echo "Binary: NOT INSTALLED"
  fi
  echo "Domain: $SBX_DOMAIN"
  echo "Ports: REALITY=TCP/$SBX_REALITY_PORT HY2=UDP/$SBX_HY2_PORT SS=TCP+UDP/$SBX_SS_PORT SOCKS=TCP/$SBX_SOCKS_PORT SUB=TCP/$SBX_SUB_PORT ANYTLS=TCP/$SBX_ANYTLS_PORT TUIC=UDP/$SBX_TUIC_PORT"

  if command -v systemctl >/dev/null 2>&1; then
    echo "sing-box.service: $(systemctl is-active sing-box.service 2>/dev/null || echo 'inactive')"
    echo "sing-box-sub.service: $(systemctl is-active sing-box-sub.service 2>/dev/null || echo 'inactive')"
  fi

  if command -v ss >/dev/null 2>&1; then
    echo "--- Listening Sockets ---"
    ss -tulnp 2>/dev/null | grep -E ":(${SBX_REALITY_PORT}|${SBX_HY2_PORT}|${SBX_SS_PORT}|${SBX_SOCKS_PORT}|${SBX_SUB_PORT}|${SBX_ANYTLS_PORT}|${SBX_TUIC_PORT})\b" || echo "No matching listening sockets found."
  fi

  if [[ -f "${SBX_CERTS_DIR}/fullchain.pem" ]]; then
    echo "--- Certificate ---"
    openssl x509 -in "${SBX_CERTS_DIR}/fullchain.pem" -noout -subject -dates
  fi

  if [[ -f "$SBX_STATE_FILE" ]]; then
    echo "--- Clients ---"
    jq -r '.clients[] | "\(.name): \(.status)"' "$SBX_STATE_FILE"
  fi
}

main "$@"
