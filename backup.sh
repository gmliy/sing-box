#!/usr/bin/env bash
# Backup script for sing-box-deployment (does NOT backup TLS private key)

set -Eeuo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/common.sh
source "${SCRIPT_DIR}/lib/common.sh"

sbx_setup_trap

main() {
  sbx_require_root
  sbx_acquire_lock
  sbx_load_env

  local tag="${1:-manual}"
  local ts
  ts="$(date '+%Y%m%d-%H%M%S')"
  mkdir -p "$SBX_BACKUP_DIR"
  chmod 700 "$SBX_BACKUP_DIR"

  local stage
  stage="$(mktemp -d)"
  trap 'rm -rf "$stage"' RETURN

  mkdir -p "${stage}/etc/sing-box/secrets" "${stage}/etc/systemd/system" "${stage}/opt/sing-box" "${stage}/meta"

  [[ -f "$SBX_CONFIG_FILE" ]] && cp -a "$SBX_CONFIG_FILE" "${stage}/etc/sing-box/config.json"
  [[ -f "$SBX_DEPLOY_ENV" ]] && cp -a "$SBX_DEPLOY_ENV" "${stage}/etc/sing-box/deploy.env"
  [[ -f "$SBX_STATE_FILE" ]] && cp -a "$SBX_STATE_FILE" "${stage}/etc/sing-box/secrets/state.json"
  [[ -f "$SBX_CF_INI" ]] && cp -a "$SBX_CF_INI" "${stage}/etc/sing-box/secrets/cloudflare.ini"
  [[ -f "/etc/systemd/system/sing-box.service" ]] && cp -a "/etc/systemd/system/sing-box.service" "${stage}/etc/systemd/system/"
  [[ -f "/etc/systemd/system/sing-box-sub.service" ]] && cp -a "/etc/systemd/system/sing-box-sub.service" "${stage}/etc/systemd/system/"
  [[ -f "$SBX_CORE_BIN" ]] && cp -a "$SBX_CORE_BIN" "${stage}/opt/sing-box/sing-box"
  [[ -f "/opt/sing-box/sub-server.py" ]] && cp -a "/opt/sing-box/sub-server.py" "${stage}/opt/sing-box/sub-server.py"
  [[ -f "/opt/sing-box/VERSION" ]] && cp -a "/opt/sing-box/VERSION" "${stage}/opt/sing-box/VERSION"

  # Record certificate reference metadata only (never archive privkey.pem)
  {
    echo "domain=${SBX_DOMAIN}"
    echo "certs_dir=${SBX_CERTS_DIR}"
    if [[ -f "${SBX_CERTS_DIR}/fullchain.pem" ]]; then
      openssl x509 -in "${SBX_CERTS_DIR}/fullchain.pem" -noout -subject -issuer -dates 2>/dev/null || true
    fi
  } > "${stage}/meta/cert-ref.txt"

  (
    cd "$stage"
    find . -type f ! -name 'SHA256SUMS' -print0 | sort -z | xargs -0 sha256sum > SHA256SUMS
  )

  local archive="${SBX_BACKUP_DIR}/sing-box-backup-${tag}-${ts}.tar.gz"
  tar -czf "$archive" -C "$stage" .
  chmod 600 "$archive"
  sha256sum "$archive" > "${archive}.sha256"
  chmod 600 "${archive}.sha256"

  sbx_info "Backup created: $archive"
  echo "$archive"
}

main "$@"
