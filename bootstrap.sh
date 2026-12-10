#!/usr/bin/env bash
# One-line bootstrap script: pulls gmliy/sing-box to /root/sing-box and launches interactive installer

set -Eeuo pipefail

REPO_URL="${SBX_REPO_URL:-https://github.com/gmliy/sing-box.git}"
INSTALL_DIR="${SBX_INSTALL_DIR:-/root/sing-box}"

if [[ "${EUID:-$(id -u)}" -ne 0 ]]; then
  if command -v sudo >/dev/null 2>&1; then
    exec sudo -E bash "$0" "$@"
  else
    echo "错误: 请使用 root 用户运行 (或安装 sudo)。" >&2
    exit 1
  fi
fi

if ! command -v git >/dev/null 2>&1 || ! command -v curl >/dev/null 2>&1; then
  echo "[INFO] 正在安装基础拉取依赖 (git, curl, ca-certificates)..."
  apt-get update -qq
  DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends git curl ca-certificates
fi

if [[ -d "${INSTALL_DIR}/.git" ]]; then
  echo "[INFO] 检测到已有仓库 ${INSTALL_DIR}，正在拉取最新代码..."
  git -C "$INSTALL_DIR" fetch --all --prune
  git -C "$INSTALL_DIR" reset --hard origin/main
else
  if [[ -d "$INSTALL_DIR" ]] && [[ -n "$(ls -A "$INSTALL_DIR" 2>/dev/null || true)" ]]; then
    BACKUP_DIR="${INSTALL_DIR}.bak.$(date +%Y%m%d-%H%M%S)"
    echo "[WARN] 目录 ${INSTALL_DIR} 已存在非 Git 文件，已备份至 ${BACKUP_DIR}"
    mv "$INSTALL_DIR" "$BACKUP_DIR"
  fi
  echo "[INFO] 正在克隆仓库 ${REPO_URL} -> ${INSTALL_DIR} ..."
  git clone --depth 1 "$REPO_URL" "$INSTALL_DIR"
fi

chmod +x "${INSTALL_DIR}"/*.sh "${INSTALL_DIR}/lib/"*.sh "${INSTALL_DIR}/templates/"*.sh "${INSTALL_DIR}/templates/"*.py 2>/dev/null || true

cd "$INSTALL_DIR"
if [[ -r /dev/tty && -w /dev/tty ]]; then
  exec bash "${INSTALL_DIR}/install.sh" "$@" < /dev/tty
else
  exec bash "${INSTALL_DIR}/install.sh" "$@"
fi
