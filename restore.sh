#!/usr/bin/env bash
# Restore script for sing-box-deployment

set -Eeuo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/common.sh
source "${SCRIPT_DIR}/lib/common.sh"

sbx_setup_trap

usage() {
  echo "Usage: restore.sh <backup.tar.gz> [--dry-run]"
}

main() {
  sbx_require_root
  sbx_acquire_lock
  sbx_load_env

  local archive=""
  local dry_run=0
  while [[ $# -gt 0 ]]; do
    case "$1" in
      "--dry-run") dry_run=1; shift ;;
      "-h"|"--help") usage; exit 0 ;;
      *)
        if [[ -z "$archive" ]]; then
          archive="$1"
          shift
        else
          sbx_die "Unknown argument: $1"
        fi
        ;;
    esac
  done

  if [[ -z "$archive" || ! -f "$archive" ]]; then
    sbx_die "Backup archive not found: ${archive:-<empty>}"
  fi

  if [[ -f "${archive}.sha256" ]]; then
    if ! sha256sum -c "${archive}.sha256" >/dev/null 2>&1; then
      sbx_die "Archive SHA256 verification failed: $archive"
    fi
  fi

  local stage
  stage="$(mktemp -d)"
  trap 'rm -rf "$stage"' RETURN
  tar -xzf "$archive" -C "$stage"

  if [[ ! -f "${stage}/SHA256SUMS" ]]; then
    sbx_die "Archive missing SHA256SUMS manifest."
  fi
  (
    cd "$stage"
    sha256sum -c SHA256SUMS >/dev/null
  )

  # Verify binary + config compatibility inside staging dir
  if [[ -f "${stage}/opt/sing-box/sing-box" && -f "${stage}/etc/sing-box/config.json" ]]; then
    chmod +x "${stage}/opt/sing-box/sing-box"
    if ! "${stage}/opt/sing-box/sing-box" check -c "${stage}/etc/sing-box/config.json" >/dev/null 2>&1; then
      sbx_warn "Restored config check returned non-zero (e.g. if cert files are absent in staging); verifying JSON syntax..."
      jq empty "${stage}/etc/sing-box/config.json"
    fi
  fi

  if [[ "$dry_run" == "1" ]]; then
    echo "DRY-RUN PASS: Archive integrity, SHA256SUMS, and config JSON verified for $archive"
    return 0
  fi

  # Automatic safety backup before modifying live state
  local safety_backup=""
  if [[ -f "$SBX_STATE_FILE" || -f "$SBX_CONFIG_FILE" ]]; then
    safety_backup="$("${SCRIPT_DIR}/backup.sh" "pre-restore")"
    sbx_info "Safety backup created: $safety_backup"
  fi

  restore_files() {
    sbx_init_dirs
    [[ -f "${stage}/opt/sing-box/sing-box" ]] && install -m 755 "${stage}/opt/sing-box/sing-box" "$SBX_CORE_BIN"
    [[ -f "${stage}/opt/sing-box/sub-server.py" ]] && install -m 755 "${stage}/opt/sing-box/sub-server.py" "/opt/sing-box/sub-server.py"
    [[ -f "${stage}/opt/sing-box/VERSION" ]] && install -m 644 "${stage}/opt/sing-box/VERSION" "/opt/sing-box/VERSION"
    [[ -f "${stage}/etc/sing-box/deploy.env" ]] && install -m 640 -o root -g "$SBX_SYSTEM_USER" "${stage}/etc/sing-box/deploy.env" "$SBX_DEPLOY_ENV"
    [[ -f "${stage}/etc/sing-box/config.json" ]] && install -m 640 -o root -g "$SBX_SYSTEM_USER" "${stage}/etc/sing-box/config.json" "$SBX_CONFIG_FILE"
    [[ -f "${stage}/etc/sing-box/secrets/state.json" ]] && install -m 600 -o root -g root "${stage}/etc/sing-box/secrets/state.json" "$SBX_STATE_FILE"
    [[ -f "${stage}/etc/sing-box/secrets/cloudflare.ini" ]] && install -m 600 -o root -g root "${stage}/etc/sing-box/secrets/cloudflare.ini" "$SBX_CF_INI"
    [[ -f "${stage}/etc/systemd/system/sing-box.service" ]] && install -m 644 "${stage}/etc/systemd/system/sing-box.service" "/etc/systemd/system/sing-box.service"
    [[ -f "${stage}/etc/systemd/system/sing-box-sub.service" ]] && install -m 644 "${stage}/etc/systemd/system/sing-box-sub.service" "/etc/systemd/system/sing-box-sub.service"
  }

  if ! restore_files; then
    sbx_err "Restore failed; rolling back..."
    [[ -n "$safety_backup" ]] && "${SCRIPT_DIR}/restore.sh" "$safety_backup" || true
    sbx_die "Restore failed."
  fi

  sbx_load_env
  sbx_ensure_state_schema

  if command -v systemctl >/dev/null 2>&1; then
    systemctl daemon-reload
    if ! "$SBX_CORE_BIN" check -c "$SBX_CONFIG_FILE" >/dev/null 2>&1; then
      sbx_err "Post-restore sing-box check failed; rolling back..."
      if [[ -n "$safety_backup" ]]; then
        tar -xzf "$safety_backup" -C "$stage"
        restore_files
        systemctl daemon-reload
      fi
      sbx_die "Restore aborted due to config check failure."
    fi
    systemctl enable --now sing-box.service
    systemctl restart sing-box.service
    if [[ -f "/etc/systemd/system/sing-box-sub.service" && "$SBX_ENABLE_SUB" == "1" ]] && sbx_certs_valid; then
      systemctl enable --now sing-box-sub.service
      systemctl restart sing-box-sub.service
    fi
  fi

  "${SCRIPT_DIR}/clients.sh" regen
  sbx_info "Restore completed successfully."
}

main "$@"
