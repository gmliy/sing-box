#!/usr/bin/env bash
# Certbot deploy-hook script: copy renewed certs to /etc/sing-box/certs and reload sub service
set -Eeuo pipefail

SBX_CERTS_DIR="${SBX_CERTS_DIR:-/etc/sing-box/certs}"
SBX_DEPLOY_ENV="${SBX_DEPLOY_ENV:-/etc/sing-box/deploy.env}"
TARGET_DOMAIN=""

if [[ -f "$SBX_DEPLOY_ENV" ]]; then
  # shellcheck source=/dev/null
  source "$SBX_DEPLOY_ENV"
  TARGET_DOMAIN="${SBX_DOMAIN:-}"
fi

# If RENEWED_LINEAGE is set by certbot, strictly check domain match when configured
# so renewing unrelated domains on the same host never overwrites sing-box certs.
LINEAGE="${RENEWED_LINEAGE:-}"
if [[ -n "$LINEAGE" && -n "$TARGET_DOMAIN" ]]; then
  LINEAGE_NAME="$(basename "$LINEAGE")"
  if [[ "$LINEAGE_NAME" != "$TARGET_DOMAIN" && "$LINEAGE_NAME" != "${TARGET_DOMAIN}-"* ]]; then
    exit 0
  fi
fi

if [[ -z "$LINEAGE" && -n "$TARGET_DOMAIN" ]]; then
  LINEAGE="/etc/letsencrypt/live/${TARGET_DOMAIN}"
fi

if [[ -z "$LINEAGE" || ! -f "${LINEAGE}/fullchain.pem" || ! -f "${LINEAGE}/privkey.pem" ]]; then
  echo "Certbot lineage not found: ${LINEAGE}" >&2
  exit 1
fi

mkdir -p "$SBX_CERTS_DIR"
if [[ "${EUID:-$(id -u)}" -eq 0 ]] && id sing-box >/dev/null 2>&1; then
  install -m 644 -o root -g sing-box "${LINEAGE}/fullchain.pem" "${SBX_CERTS_DIR}/fullchain.pem"
  install -m 640 -o root -g sing-box "${LINEAGE}/privkey.pem" "${SBX_CERTS_DIR}/privkey.pem"
else
  install -m 644 "${LINEAGE}/fullchain.pem" "${SBX_CERTS_DIR}/fullchain.pem"
  install -m 640 "${LINEAGE}/privkey.pem" "${SBX_CERTS_DIR}/privkey.pem"
fi

# sing-box natively hot-reloads certificate_path / key_path on file modification without dropping active connections.
# Only restart sing-box-sub.service since Python ssl.SSLContext does not auto-reload cert files.
if command -v systemctl >/dev/null 2>&1 && systemctl is-active --quiet sing-box-sub.service 2>/dev/null; then
  systemctl try-restart sing-box-sub.service || true
fi
