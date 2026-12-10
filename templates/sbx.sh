#!/usr/bin/env bash
# Global shortcut CLI for sing-box subscription & node management
set -Eeuo pipefail

SBX_REPO_DIR="${SBX_REPO_DIR:-/root/sing-box}"

case "${1:-show}" in
  show|sub|info)
    shift || true
    exec bash "${SBX_REPO_DIR}/clients.sh" show "$@"
    ;;
  qr)
    shift || true
    exec bash "${SBX_REPO_DIR}/clients.sh" show "${1:-}" --qr
    ;;
  status)
    exec bash "${SBX_REPO_DIR}/status.sh"
    ;;
  check|health)
    exec bash "${SBX_REPO_DIR}/health-check.sh"
    ;;
  add|list|revoke|delete|regen)
    exec bash "${SBX_REPO_DIR}/clients.sh" "$@"
    ;;
  update)
    shift || true
    exec bash "${SBX_REPO_DIR}/update.sh" "$@"
    ;;
  uninstall)
    shift || true
    exec bash "${SBX_REPO_DIR}/uninstall.sh" "$@"
    ;;
  -h|--help|help)
    cat <<'EOF'
用法: sbx [命令]
  sbx                 一键查看所有订阅链接、单节点链接与配置文件导入目录
  sbx qr [用户名]     查看订阅信息并在终端打印节点二维码
  sbx status          查看 sing-box 与订阅服务运行状态及端口监听
  sbx health          运行全量健康自检
  sbx add <用户名>    新增一个独立客户端用户与专属订阅
  sbx list            列出所有客户端用户状态
  sbx regen           重新生成服务端与三端订阅配置
  sbx update          检查并安全升级官方最新稳定版 sing-box 内核
  sbx uninstall       安全备份并卸载 sing-box
EOF
    ;;
  *)
    exec bash "${SBX_REPO_DIR}/clients.sh" show "$@"
    ;;
esac
