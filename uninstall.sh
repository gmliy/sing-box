#!/usr/bin/env bash
# Uninstall script for sing-box-deployment

set -Eeuo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/common.sh
source "${SCRIPT_DIR}/lib/common.sh"

sbx_setup_trap

usage() {
  echo "Usage: uninstall.sh [--yes] [--purge-certs]"
}

main() {
  sbx_require_root
  sbx_acquire_lock
  sbx_load_env

  local auto_yes=0
  local purge_certs=0
  while [[ $# -gt 0 ]]; do
    case "$1" in
      "--yes") auto_yes=1; shift ;;
      "--purge-certs") purge_certs=1; shift ;;
      "-h"|"--help") usage; exit 0 ;;
      *) sbx_die "Unknown option: $1" ;;
    esac
  done

  echo "=== Uninstall Manifest ==="
  echo "Will STOP and REMOVE:"
  echo "  - /etc/systemd/system/sing-box.service"
  echo "  - /etc/systemd/system/sing-box-sub.service"
  echo "  - /opt/sing-box/"
  echo "  - $SBX_CONFIG_FILE"
  echo "  - $SBX_DEPLOY_ENV"
  echo "  - $SBX_SECRETS_DIR"
  echo "  - $SBX_CLIENTS_DIR"
  echo "  - $SBX_SUB_DIR"
  echo "  - /etc/letsencrypt/renewal-hooks/deploy/sing-box-deploy-cert.sh"
  echo "  - /usr/local/bin/dcx"
  echo "  - /etc/networkd-dispatcher/routable.d/50-sing-box-fq"
  echo "  - /etc/sysctl.d/99-sing-box.conf"
  echo "Will PRESERVE by default:"
  echo "  - /etc/letsencrypt/ (Let's Encrypt certs & renewal configs)"
  if [[ "$purge_certs" == "0" ]]; then
    echo "  - $SBX_CERTS_DIR (copied certs)"
  else
    echo "  - NOTE: --purge-certs specified, $SBX_CERTS_DIR WILL be removed"
  fi
  echo "  - $SBX_BACKUP_DIR (contains secrets; remove manually if desired)"

  if [[ "$auto_yes" != "1" ]]; then
    local c1 c2
    read -r -p "Create backup and proceed with uninstall? Type 'yes' to continue: " c1
    if [[ "$c1" != "yes" ]]; then
      echo "Aborted."
      exit 0
    fi
    read -r -p "Second confirmation: type 'UNINSTALL' to delete sing-box files: " c2
    if [[ "$c2" != "UNINSTALL" ]]; then
      echo "Aborted."
      exit 0
    fi
  fi

  if [[ -f "$SBX_STATE_FILE" || -f "$SBX_CONFIG_FILE" ]]; then
    "${SCRIPT_DIR}/backup.sh" "pre-uninstall" || sbx_warn "Pre-uninstall backup failed."
  fi

  if command -v systemctl >/dev/null 2>&1; then
    systemctl disable --now sing-box.service 2>/dev/null || true
    systemctl disable --now sing-box-sub.service 2>/dev/null || true
  fi

  rm -f /etc/systemd/system/sing-box.service /etc/systemd/system/sing-box-sub.service
  rm -f /etc/letsencrypt/renewal-hooks/deploy/sing-box-deploy-cert.sh
  rm -f /usr/local/bin/dcx /usr/local/bin/sbx /etc/networkd-dispatcher/routable.d/50-sing-box-fq /etc/sysctl.d/99-sing-box.conf /etc/sing-box/node_prefix.cache
  if command -v systemctl >/dev/null 2>&1; then
    systemctl daemon-reload
  fi

  rm -rf /opt/sing-box "$SBX_SECRETS_DIR" "$SBX_CLIENTS_DIR" "$SBX_SUB_DIR"
  rm -f "$SBX_CONFIG_FILE" "$SBX_DEPLOY_ENV"
  if [[ "$purge_certs" == "1" ]]; then
    rm -rf "$SBX_CERTS_DIR"
  fi

  echo "Uninstall complete. Backups preserved in $SBX_BACKUP_DIR."
}

main "$@"
