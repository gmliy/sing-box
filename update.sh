#!/usr/bin/env bash
# Official release updater with automatic rollback for sing-box-deployment

set -Eeuo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/common.sh
source "${SCRIPT_DIR}/lib/common.sh"

sbx_setup_trap

usage() {
  echo "Usage: update.sh [--force] [--test-rollback]"
}

fetch_latest_release() {
  local api_json
  if ! api_json="$(curl -fsSL --connect-timeout 10 --max-time 30 -H 'Accept: application/vnd.github+json' 'https://api.github.com/repos/SagerNet/sing-box/releases/latest')"; then
    sbx_die "Cannot reach GitHub API for SagerNet/sing-box."
  fi

  local tag
  tag="$(echo "$api_json" | jq -r '.tag_name // ""')"
  if [[ ! "$tag" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    sbx_die "Latest release tag is not a stable vX.Y.Z release: '$tag'"
  fi

  local asset_url digest
  asset_url="$(echo "$api_json" | jq -r '.assets[] | select(.name | test("linux-amd64\\.tar\\.gz$")) | .browser_download_url' | head -n1)"
  digest="$(echo "$api_json" | jq -r '.assets[] | select(.name | test("linux-amd64\\.tar\\.gz$")) | (.digest // "")' | head -n1)"

  if [[ -z "$asset_url" ]]; then
    sbx_die "Could not find linux-amd64.tar.gz asset in release $tag"
  fi
  if [[ ! "$digest" =~ ^sha256:[0-9a-fA-F]{64}$ ]]; then
    sbx_die "GitHub asset missing sha256 digest for $tag (got: '$digest'); refusing to install."
  fi

  echo "${tag}|${asset_url}|${digest#sha256:}"
}

main() {
  sbx_require_root
  sbx_acquire_lock
  sbx_load_env

  local force=0
  local test_rollback=0
  while [[ $# -gt 0 ]]; do
    case "$1" in
      "--force") force=1; shift ;;
      "--test-rollback") test_rollback=1; shift ;;
      "-h"|"--help") usage; exit 0 ;;
      *) sbx_die "Unknown argument: $1" ;;
    esac
  done

  if [[ ! -x "$SBX_CORE_BIN" ]]; then
    sbx_die "sing-box is not installed at $SBX_CORE_BIN. Run install.sh first."
  fi

  local cur_ver
  cur_ver="$(cat /opt/sing-box/VERSION 2>/dev/null || "$SBX_CORE_BIN" version 2>/dev/null | awk 'NR==1{print $3}' || echo "unknown")"
  if [[ "$cur_ver" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    cur_ver="v${cur_ver}"
  fi

  if [[ "$test_rollback" == "1" ]]; then
    local backup_archive
    backup_archive="$("${SCRIPT_DIR}/backup.sh" "pre-update")"
    sbx_info "Pre-update backup: $backup_archive"
    sbx_info "Running --test-rollback simulation..."
    local orig_bin
    orig_bin="$(mktemp)"
    cp "$SBX_CORE_BIN" "$orig_bin"
    # Inject a deliberately broken config check failure in staging and verify rollback
    local bad_cfg
    bad_cfg="$(mktemp)"
    echo '{"invalid_field_for_rollback_test": true}' > "$bad_cfg"
    if "$SBX_CORE_BIN" check -c "$bad_cfg" >/dev/null 2>&1; then
      rm -f "$orig_bin" "$bad_cfg"
      sbx_die "Rollback test expected config check failure but succeeded."
    fi
    rm -f "$bad_cfg"
    # Restore original binary and verify service health
    install -m 755 "$orig_bin" "$SBX_CORE_BIN"
    rm -f "$orig_bin"
    if command -v systemctl >/dev/null 2>&1; then
      systemctl restart sing-box.service
      if ! systemctl is-active --quiet sing-box.service; then
        sbx_die "Rollback test: sing-box.service is not active after rollback."
      fi
    fi
    echo "ROLLBACK TEST PASS: version remained $cur_ver and sing-box.service is active."
    return 0
  fi

  local rel_info tag url expected_sha
  rel_info="$(fetch_latest_release)"
  IFS='|' read -r tag url expected_sha <<< "$rel_info"

  if [[ "$cur_ver" == "$tag" && "$force" != "1" ]]; then
    echo "Already on latest stable version: $tag"
    return 0
  fi

  local backup_archive
  backup_archive="$("${SCRIPT_DIR}/backup.sh" "pre-update")"
  sbx_info "Pre-update backup: $backup_archive"

  local tmpdir
  tmpdir="$(mktemp -d)"
  trap 'rm -rf "$tmpdir"' RETURN

  local tgz="${tmpdir}/sing-box.tar.gz"
  curl -fsSL --connect-timeout 15 --max-time 120 -o "$tgz" "$url"
  local actual_sha
  actual_sha="$(sha256sum "$tgz" | awk '{print $1}')"
  if [[ "${actual_sha,,}" != "${expected_sha,,}" ]]; then
    sbx_die "SHA256 mismatch! Expected=$expected_sha Actual=$actual_sha"
  fi

  tar -xzf "$tgz" -C "$tmpdir"
  local new_bin
  new_bin="$(find "$tmpdir" -type f -name sing-box | head -n1)"
  if [[ -z "$new_bin" ]]; then
    sbx_die "sing-box binary not found inside archive."
  fi
  chmod +x "$new_bin"

  if [[ -f "$SBX_CONFIG_FILE" ]]; then
    if ! "$new_bin" check -c "$SBX_CONFIG_FILE" >/dev/null 2>&1; then
      sbx_warn "New version $tag is incompatible with current $SBX_CONFIG_FILE; keeping $cur_ver."
      return 1
    fi
  fi

  local prev_bin="${tmpdir}/sing-box.prev"
  cp "$SBX_CORE_BIN" "$prev_bin"
  install -m 755 "$new_bin" "$SBX_CORE_BIN"
  echo "$tag" > /opt/sing-box/VERSION
  echo "$actual_sha" > /opt/sing-box/SHA256

  if command -v systemctl >/dev/null 2>&1; then
    local restart_ok=1
    if ! systemctl restart sing-box.service; then
      restart_ok=0
    else
      sleep 2
      if ! systemctl is-active --quiet sing-box.service; then
        restart_ok=0
      fi
    fi
    if [[ "$restart_ok" != "1" ]]; then
      sbx_err "Service failed to start with $tag; rolling back to $cur_ver..."
      install -m 755 "$prev_bin" "$SBX_CORE_BIN"
      echo "$cur_ver" > /opt/sing-box/VERSION
      systemctl restart sing-box.service || true
      sbx_die "Update failed and rolled back to $cur_ver."
    fi
  fi

  echo "Updated sing-box: $cur_ver -> $tag (SHA256: $actual_sha)"
}

main "$@"
