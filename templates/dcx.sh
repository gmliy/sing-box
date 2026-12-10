#!/usr/bin/env bash
# Global shortcut CLI (dcx) for sing-box subscription & node management
# Installed at /usr/local/bin/dcx — works from ANY directory without cd
set -Eeuo pipefail

SBX_REPO_DIR="${SBX_REPO_DIR:-/root/sing-box}"

if [[ ! -d "$SBX_REPO_DIR" ]]; then
  echo "错误: 未找到程序目录 ${SBX_REPO_DIR}" >&2
  exit 1
fi

case "${1:-show}" in
  show|sub|info)
    shift || true
    exec bash "${SBX_REPO_DIR}/clients.sh" show "$@"
    ;;
  qr)
    shift || true
    if [[ -n "${1:-}" && "${1:-}" != "--qr" ]]; then
      exec bash "${SBX_REPO_DIR}/clients.sh" show "$1" --qr
    else
      exec bash "${SBX_REPO_DIR}/clients.sh" show --qr
    fi
    ;;
  status)
    exec bash "${SBX_REPO_DIR}/status.sh"
    ;;
  health)
    exec bash "${SBX_REPO_DIR}/health-check.sh"
    ;;
  add|list|revoke|delete|regen|check|socks|socks5|ipv6|ipv6-sub)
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
用法: dcx [命令]   (全局快捷命令，在服务器任意目录下均可直接运行)
  dcx                 一键查看所有订阅链接、单节点链接与配置文件导入目录
  dcx qr [用户名]     查看订阅信息并在终端打印节点二维码
  dcx socks on        一键开启 SOCKS5 入站并打印 Telegram 代理链接
  dcx socks off       一键关闭 SOCKS5 入站并停止监听端口
  dcx socks           查看当前 SOCKS5 开启/关闭状态
  dcx ipv6 on         一键开启通用 Base64 订阅附带 IPv6 节点（小火箭等）
  dcx ipv6 off        一键关闭通用 Base64 订阅附带 IPv6 节点（恢复仅 IPv4）
  dcx ipv6            查看当前通用订阅 IPv6 节点导出状态
  dcx status          查看 sing-box 与订阅服务运行状态及端口监听
  dcx health          运行全量健康自检
  dcx check           校验客户端配置与服务端配置合法性
  dcx add <用户名>    新增一个独立客户端用户与专属订阅
  dcx list            列出所有客户端用户状态
  dcx revoke <用户名> 吊销指定客户端用户
  dcx delete <用户名> 永久删除指定客户端用户
  dcx regen           重新生成服务端与三端订阅配置
  dcx update          检查并安全升级官方最新稳定版 sing-box 内核
  dcx uninstall       安全备份并卸载 sing-box
EOF
    ;;
  *)
    exec bash "${SBX_REPO_DIR}/clients.sh" show "$@"
    ;;
esac
