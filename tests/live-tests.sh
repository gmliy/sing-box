#!/usr/bin/env bash
# Live server test suite (run on target Ubuntu server as root)

set -Eeuo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=lib/common.sh
source "${ROOT_DIR}/lib/common.sh"

sbx_require_root
sbx_load_env

echo "=== 1. Client Check ==="
"${ROOT_DIR}/clients.sh" check

echo "=== 2. Backup & Dry-Run Restore ==="
ARC="$("${ROOT_DIR}/backup.sh" "live-test")"
"${ROOT_DIR}/restore.sh" "$ARC" --dry-run

echo "=== 3. Update Rollback Test ==="
"${ROOT_DIR}/update.sh" --test-rollback

echo "=== 4. Health Check ==="
"${ROOT_DIR}/health-check.sh"

echo "Live tests completed. Review ${ROOT_DIR}/TEST_REPORT.md."
