#!/usr/bin/env bash
# Client management script for sing-box-deployment

set -Eeuo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/common.sh
source "${SCRIPT_DIR}/lib/common.sh"

sbx_setup_trap

usage() {
  cat <<'EOF'
Usage: clients.sh <command> [args]
Commands:
  show [name] [--qr]  一键查看所有订阅链接、单节点链接、二维码与配置文件导入目录 (默认显示全部活跃用户)
  add <name>          新增客户端用户并热重载生效 (失败自动回滚)
  list                列出所有客户端用户及状态
  revoke <name>       吊销指定客户端 (保留记录，立即失效连接与订阅)
  delete <name>       永久删除指定客户端记录及文件
  regen               重新生成服务端配置与所有活跃用户的三端订阅文件
  socks [on|off]      一键开启 / 关闭 SOCKS5 入站并立即生效 (不带参数查看当前状态)
  ipv6 [on|off]       一键开启 / 关闭通用 Base64 订阅附带 IPv6 节点 (不带参数查看当前状态)
  check               校验客户端状态与服务端配置合法性
EOF
}

reality_is_enabled() {
  if [[ "${SBX_ENABLE_REALITY:-1}" == "1" ]]; then
    echo "1"
  else
    echo "0"
  fi
}

hy2_is_enabled() {
  if [[ "${SBX_ENABLE_HY2:-1}" == "1" ]] && sbx_certs_valid; then
    echo "1"
  else
    echo "0"
  fi
}

anytls_is_enabled() {
  if [[ "${SBX_ENABLE_ANYTLS:-1}" == "1" ]] && sbx_certs_valid; then
    echo "1"
  else
    echo "0"
  fi
}

tuic_is_enabled() {
  if [[ "${SBX_ENABLE_TUIC:-1}" == "1" ]] && sbx_certs_valid; then
    echo "1"
  else
    echo "0"
  fi
}

apply_and_reload_or_rollback() {
  local backup_state="$1"
  local backup_cfg="$2"
  local reality_en hy2_en anytls_en tuic_en
  reality_en="$(reality_is_enabled)"
  hy2_en="$(hy2_is_enabled)"
  anytls_en="$(anytls_is_enabled)"
  tuic_en="$(tuic_is_enabled)"

  if ! sbx_render_config "$SBX_STATE_FILE" "$SBX_CONFIG_FILE" "$reality_en" "$hy2_en" "$SBX_ENABLE_SS" "$SBX_ENABLE_SOCKS" "$anytls_en" "$tuic_en"; then
    sbx_err "Config render failed, rolling back..."
    cp "$backup_state" "$SBX_STATE_FILE"
    [[ -f "$backup_cfg" ]] && cp "$backup_cfg" "$SBX_CONFIG_FILE"
    return 1
  fi

  if [[ -x "$SBX_CORE_BIN" ]]; then
    if ! "$SBX_CORE_BIN" check -c "$SBX_CONFIG_FILE" >/dev/null 2>&1; then
      sbx_err "sing-box check failed, rolling back..."
      cp "$backup_state" "$SBX_STATE_FILE"
      [[ -f "$backup_cfg" ]] && cp "$backup_cfg" "$SBX_CONFIG_FILE"
      return 1
    fi
  fi

  local sub_en="$SBX_ENABLE_SUB"
  if ! sbx_certs_valid; then
    sub_en=0
  fi
  sbx_generate_client_artifacts "$SBX_STATE_FILE" "$SBX_CLIENTS_DIR" "$SBX_SUB_DIR" "$SBX_DOMAIN" "$hy2_en" "$SBX_ENABLE_SS" "$SBX_ENABLE_SOCKS" "$sub_en" "$anytls_en" "$tuic_en"

  if [[ "$SBX_CONFIG_FILE" == "/etc/sing-box/config.json" ]] && command -v systemctl >/dev/null 2>&1 && systemctl is-active --quiet sing-box.service 2>/dev/null; then
    if ! systemctl reload sing-box.service 2>/dev/null; then
      sbx_warn "systemctl reload failed, trying restart..."
      if ! systemctl restart sing-box.service 2>/dev/null; then
        sbx_err "Service reload/restart failed, rolling back..."
        cp "$backup_state" "$SBX_STATE_FILE"
        [[ -f "$backup_cfg" ]] && cp "$backup_cfg" "$SBX_CONFIG_FILE"
        sbx_generate_client_artifacts "$SBX_STATE_FILE" "$SBX_CLIENTS_DIR" "$SBX_SUB_DIR" "$SBX_DOMAIN" "$hy2_en" "$SBX_ENABLE_SS" "$SBX_ENABLE_SOCKS" "$sub_en" "$anytls_en" "$tuic_en"
        systemctl restart sing-box.service 2>/dev/null || true
        return 1
      fi
    fi
  fi
  return 0
}

cmd_add() {
  local name="${1:-}"
  if ! sbx_validate_client_name "$name"; then
    sbx_die "Invalid client name '$name' (allowed: A-Za-z0-9_-, 1-32 chars, start with alphanumeric)."
  fi
  if jq -e --arg n "$name" '.clients[] | select(.name == $n)' "$SBX_STATE_FILE" >/dev/null 2>&1; then
    sbx_die "Client '$name' already exists."
  fi

  local b_state b_cfg
  b_state="$(mktemp)"
  b_cfg="$(mktemp)"
  cp "$SBX_STATE_FILE" "$b_state"
  [[ -f "$SBX_CONFIG_FILE" ]] && cp "$SBX_CONFIG_FILE" "$b_cfg"

  local uuid hy2_pass ss_psk socks_pass anytls_pass tuic_pass sub_token tmp
  uuid="$(sbx_rand_uuid)"
  hy2_pass="$(sbx_rand_hex 16)"
  ss_psk="$(sbx_rand_b64_16)"
  socks_pass="$(sbx_rand_hex 16)"
  anytls_pass="$(sbx_rand_hex 16)"
  tuic_pass="$(sbx_rand_hex 16)"
  sub_token="$(sbx_rand_hex 16)"
  tmp="$(mktemp)"

  jq --arg n "$name" \
     --arg u "$uuid" \
     --arg hp "$hy2_pass" \
     --arg sp "$ss_psk" \
     --arg sk "$socks_pass" \
     --arg ap "$anytls_pass" \
     --arg tp "$tuic_pass" \
     --arg st "$sub_token" \
     '.clients += [{
       name: $n,
       status: "active",
       uuid: $u,
       hy2_password: $hp,
       ss_psk: $sp,
       socks_password: $sk,
       anytls_password: $ap,
       tuic_password: $tp,
       sub_token: $st
     }]' "$SBX_STATE_FILE" > "$tmp"
  mv "$tmp" "$SBX_STATE_FILE"
  chmod 600 "$SBX_STATE_FILE"

  if ! apply_and_reload_or_rollback "$b_state" "$b_cfg"; then
    rm -f "$b_state" "$b_cfg"
    sbx_die "Failed to add client '$name'; rolled back."
  fi
  rm -f "$b_state" "$b_cfg"
  echo "Client '$name' added."
  echo "NOTICE: 含连接凭据，勿公开 (Contains connection credentials - DO NOT SHARE PUBLICLY)"
}

cmd_list() {
  echo "Clients in $SBX_STATE_FILE:"
  jq -r '.clients[] | "\(.name)\t\(.status)\tsub_token=\(.sub_token[0:8])..."' "$SBX_STATE_FILE"
}

show_one_client() {
  local name="$1"
  local qr_flag="${2:-}"
  local cdir="${SBX_CLIENTS_DIR}/${name}"
  if [[ ! -d "$cdir" ]]; then
    sbx_die "未找到用户 '$name' 的客户端配置目录 (可能已吊销或未生成): $cdir"
  fi

  local sub_token=""
  if [[ -f "$SBX_STATE_FILE" ]]; then
    sub_token="$(jq -r --arg n "$name" '.clients[] | select(.name == $n) | .sub_token // ""' "$SBX_STATE_FILE" 2>/dev/null || true)"
  fi

  echo "======================================================================"
  echo " 📌 sing-box 订阅与节点连接信息 (用户: ${name})"
  echo " ⚠️  警告: 以下链接含私密连接凭据，请勿公开分享"
  echo "======================================================================"

  if [[ -f "${cdir}/subscription.txt" ]]; then
    local b64_url sb_url clash_url sr_url
    b64_url="$(grep '^BASE64_SUB=' "${cdir}/subscription.txt" | cut -d= -f2- || true)"
    sb_url="$(grep '^SINGBOX_SUB=' "${cdir}/subscription.txt" | cut -d= -f2- || true)"
    clash_url="$(grep '^CLASH_SUB=' "${cdir}/subscription.txt" | cut -d= -f2- || true)"
    sr_url="$(grep '^SHADOWROCKET_CONF=' "${cdir}/subscription.txt" | cut -d= -f2- || true)"

    echo ""
    echo "【一、一键导入订阅链接 (推荐使用)】"
    echo "  1. sing-box 专属订阅 (iOS / Android / macOS / Windows 客户端 >=1.14):"
    echo "     ${sb_url}"
    echo ""
    echo "  2. Clash / Mihomo 专属订阅 (Clash Verge Rev / Mihomo Party / FlClash):"
    echo "     ${clash_url}"
    echo ""
    echo "  3. 通用节点订阅 (Shadowrocket / v2rayN / NekoBox Base64):"
    echo "     ${b64_url}"
    echo ""
    echo "  4. Shadowrocket 分流规则远程配置 (小火箭 -> 配置 -> 添加远程配置):"
    echo "     ${sr_url}"
  else
    echo ""
    echo "【一、一键导入订阅链接】"
    echo "  (未启用 HTTPS 订阅服务: 当前无有效域名 TLS 证书或 SBX_ENABLE_SUB=0，请使用下方单节点链接或本地配置文件)"
  fi

  echo ""
  echo "【二、单节点直连分享链接 (可直接复制粘贴导入客户端)】"
  if [[ -f "${cdir}/links.txt" ]]; then
    cat "${cdir}/links.txt"
  fi

  if [[ -f "${cdir}/telegram-socks5.txt" ]]; then
    echo ""
    echo "【三、Telegram SOCKS5 代理链接 (明文认证，建议在防火墙限制源 IP)】"
    cat "${cdir}/telegram-socks5.txt"
  fi

  echo ""
  echo "【四、服务器本地订阅与配置文件导入目录】"
  echo "  客户端配置主目录 : ${cdir}/"
  [[ -f "${cdir}/subscription.txt" ]] && echo "    ├─ 订阅链接汇总 : ${cdir}/subscription.txt"
  echo "    ├─ 单节点链接   : ${cdir}/links.txt"
  echo "    ├─ sing-box配置 : ${cdir}/singbox.json       (可直接导入 sing-box 客户端)"
  echo "    ├─ Clash配置    : ${cdir}/clash.yaml         (可直接导入 Mihomo / Clash 客户端)"
  echo "    └─ 小火箭规则   : ${cdir}/shadowrocket.conf  (可导入 Shadowrocket 本地配置)"
  if [[ -n "$sub_token" && -d "${SBX_SUB_DIR}/${sub_token}" ]]; then
    echo "  HTTPS 订阅源目录 : ${SBX_SUB_DIR}/${sub_token}/"
  fi

  if [[ "$qr_flag" == "--qr" ]]; then
    echo ""
    if command -v qrencode >/dev/null 2>&1; then
      echo "【五、扫码导入二维码】"
      if [[ -f "${cdir}/subscription.txt" ]]; then
        local b64_qr
        b64_qr="$(grep '^BASE64_SUB=' "${cdir}/subscription.txt" | cut -d= -f2- || true)"
        if [[ -n "$b64_qr" ]]; then
          echo "--- 通用订阅二维码 (Shadowrocket / v2rayN 等直接扫码) ---"
          echo "$b64_qr" | qrencode -t ANSIUTF8
        fi
      fi
      while IFS= read -r line; do
        [[ -z "$line" ]] && continue
        local tag_label="${line##*#}"
        tag_label="$(python3 -c 'import urllib.parse, sys; print(urllib.parse.unquote(sys.argv[1]))' "$tag_label" 2>/dev/null || echo "$tag_label")"
        echo "--- 节点二维码: ${tag_label} ---"
        echo "$line" | qrencode -t ANSIUTF8
      done < "${cdir}/links.txt"
    else
      echo "提示: 未安装 qrencode (可执行 apt-get install -y qrencode)，已跳过二维码打印。"
    fi
  fi
  echo "======================================================================"
}

cmd_show() {
  local arg1="${1:-}"
  local arg2="${2:-}"
  local target_name=""
  local qr_flag=""

  if [[ "$arg1" == "--qr" ]]; then
    qr_flag="--qr"
    target_name="${arg2:-}"
  else
    target_name="$arg1"
    qr_flag="$arg2"
  fi

  if [[ -n "$target_name" ]]; then
    show_one_client "$target_name" "$qr_flag"
  else
    local names=()
    if [[ -f "$SBX_STATE_FILE" ]]; then
      mapfile -t names < <(jq -r '.clients[] | select(.status == "active") | .name' "$SBX_STATE_FILE" 2>/dev/null || true)
    fi
    if (( ${#names[@]} == 0 )) && [[ -d "${SBX_CLIENTS_DIR}/default" ]]; then
      names=("default")
    fi
    if (( ${#names[@]} == 0 )); then
      sbx_die "当前没有活跃客户端，请先运行 install.sh 或 clients.sh add <name>"
    fi
    local n
    for n in "${names[@]}"; do
      show_one_client "$n" "$qr_flag"
    done
  fi
  echo "💡 提示: 在任意目录下输入命令 'dcx' 即可一键查看以上订阅信息；输入 'dcx qr' 打印二维码。"
}

cmd_revoke() {
  local name="${1:-}"
  if [[ -z "$name" ]]; then
    sbx_die "Usage: clients.sh revoke <name>"
  fi
  local active_count
  active_count="$(jq '[.clients[] | select(.status == "active")] | length' "$SBX_STATE_FILE")"
  local is_active
  is_active="$(jq -r --arg n "$name" '.clients[] | select(.name == $n) | .status' "$SBX_STATE_FILE")"
  if [[ -z "$is_active" ]]; then
    sbx_die "Client '$name' not found."
  fi
  if [[ "$is_active" == "active" && "$active_count" -le 1 ]]; then
    sbx_die "Cannot revoke the last remaining active client ('$name')."
  fi

  local b_state b_cfg tmp
  b_state="$(mktemp)"
  b_cfg="$(mktemp)"
  cp "$SBX_STATE_FILE" "$b_state"
  [[ -f "$SBX_CONFIG_FILE" ]] && cp "$SBX_CONFIG_FILE" "$b_cfg"
  tmp="$(mktemp)"

  jq --arg n "$name" '.clients |= map(if .name == $n then .status = "revoked" else . end)' "$SBX_STATE_FILE" > "$tmp"
  mv "$tmp" "$SBX_STATE_FILE"
  chmod 600 "$SBX_STATE_FILE"
  rm -rf "${SBX_CLIENTS_DIR:?}/${name}"

  if ! apply_and_reload_or_rollback "$b_state" "$b_cfg"; then
    rm -f "$b_state" "$b_cfg"
    sbx_die "Failed to revoke client '$name'; rolled back."
  fi
  rm -f "$b_state" "$b_cfg"
  echo "Client '$name' revoked and subscription token invalidated."
}

cmd_delete() {
  local name="${1:-}"
  if [[ -z "$name" ]]; then
    sbx_die "Usage: clients.sh delete <name>"
  fi
  local active_count is_active
  active_count="$(jq '[.clients[] | select(.status == "active")] | length' "$SBX_STATE_FILE")"
  is_active="$(jq -r --arg n "$name" '.clients[] | select(.name == $n) | .status' "$SBX_STATE_FILE")"
  if [[ -z "$is_active" ]]; then
    sbx_die "Client '$name' not found."
  fi
  if [[ "$is_active" == "active" && "$active_count" -le 1 ]]; then
    sbx_die "Cannot delete the last remaining active client ('$name')."
  fi

  local b_state b_cfg tmp
  b_state="$(mktemp)"
  b_cfg="$(mktemp)"
  cp "$SBX_STATE_FILE" "$b_state"
  [[ -f "$SBX_CONFIG_FILE" ]] && cp "$SBX_CONFIG_FILE" "$b_cfg"
  tmp="$(mktemp)"

  jq --arg n "$name" '.clients |= map(select(.name != $n))' "$SBX_STATE_FILE" > "$tmp"
  mv "$tmp" "$SBX_STATE_FILE"
  chmod 600 "$SBX_STATE_FILE"
  rm -rf "${SBX_CLIENTS_DIR:?}/${name}"

  if ! apply_and_reload_or_rollback "$b_state" "$b_cfg"; then
    rm -f "$b_state" "$b_cfg"
    sbx_die "Failed to delete client '$name'; rolled back."
  fi
  rm -f "$b_state" "$b_cfg"
  echo "Client '$name' deleted and subscription token invalidated."
}

cmd_regen() {
  local reality_en hy2_en sub_en anytls_en tuic_en tmp_cfg
  reality_en="$(reality_is_enabled)"
  hy2_en="$(hy2_is_enabled)"
  anytls_en="$(anytls_is_enabled)"
  tuic_en="$(tuic_is_enabled)"
  sub_en="$SBX_ENABLE_SUB"
  if ! sbx_certs_valid; then
    sub_en=0
  fi
  tmp_cfg="$(mktemp)"
  if sbx_render_config "$SBX_STATE_FILE" "$tmp_cfg" "$reality_en" "$hy2_en" "$SBX_ENABLE_SS" "$SBX_ENABLE_SOCKS" "$anytls_en" "$tuic_en"; then
    if [[ ! -x "$SBX_CORE_BIN" ]] || "$SBX_CORE_BIN" check -c "$tmp_cfg" >/dev/null 2>&1; then
      install -m 640 -o root -g "$SBX_SYSTEM_USER" "$tmp_cfg" "$SBX_CONFIG_FILE" 2>/dev/null || cp "$tmp_cfg" "$SBX_CONFIG_FILE"
    else
      rm -f "$tmp_cfg"
      sbx_die "Rendered server config failed sing-box check; aborted."
    fi
  fi
  rm -f "$tmp_cfg"
  sbx_generate_client_artifacts "$SBX_STATE_FILE" "$SBX_CLIENTS_DIR" "$SBX_SUB_DIR" "$SBX_DOMAIN" "$hy2_en" "$SBX_ENABLE_SS" "$SBX_ENABLE_SOCKS" "$sub_en" "$anytls_en" "$tuic_en"
  echo "Server config, client files, and subscription payloads regenerated."
  echo "NOTICE: 含连接凭据，勿公开 (Contains connection credentials - DO NOT SHARE PUBLICLY)"
}

cmd_socks() {
  local action="${1:-status}"
  case "${action,,}" in
    on|open|enable|1)
      if [[ "${SBX_ENABLE_SOCKS:-0}" == "1" ]] && [[ -f "$SBX_CONFIG_FILE" ]] && jq -e '.inbounds[] | select(.type=="socks")' "$SBX_CONFIG_FILE" >/dev/null 2>&1; then
        echo "✅ SOCKS5 已经是开启状态 (TCP/${SBX_SOCKS_PORT})。"
      else
        local b_state b_cfg prev_socks="${SBX_ENABLE_SOCKS:-0}"
        b_state="$(mktemp)"
        b_cfg="$(mktemp)"
        cp "$SBX_STATE_FILE" "$b_state"
        [[ -f "$SBX_CONFIG_FILE" ]] && cp "$SBX_CONFIG_FILE" "$b_cfg"
        SBX_ENABLE_SOCKS=1
        export SBX_ENABLE_SOCKS
        sbx_save_env
        if ! apply_and_reload_or_rollback "$b_state" "$b_cfg"; then
          SBX_ENABLE_SOCKS="$prev_socks"
          export SBX_ENABLE_SOCKS
          sbx_save_env
          rm -f "$b_state" "$b_cfg"
          sbx_die "开启 SOCKS5 失败，已自动回滚原配置。"
        fi
        rm -f "$b_state" "$b_cfg"
        echo "✅ SOCKS5 已一键开启并生效 (监听端口: TCP/${SBX_SOCKS_PORT})！"
      fi
      local tg_files=("${SBX_CLIENTS_DIR}"/*/telegram-socks5.txt)
      if [[ -f "${tg_files[0]:-}" ]]; then
        echo "--- Telegram SOCKS5 代理链接 (明文认证，建议在防火墙限制源 IP) ---"
        for tf in "${tg_files[@]}"; do
          [[ -f "$tf" ]] && echo "[$(basename "$(dirname "$tf")")] $(cat "$tf")"
        done
      fi
      ;;
    off|close|disable|0)
      if [[ "${SBX_ENABLE_SOCKS:-0}" == "0" ]] && { [[ ! -f "$SBX_CONFIG_FILE" ]] || ! jq -e '.inbounds[] | select(.type=="socks")' "$SBX_CONFIG_FILE" >/dev/null 2>&1; }; then
        echo "✅ SOCKS5 已经是关闭状态。"
      else
        local b_state b_cfg prev_socks="${SBX_ENABLE_SOCKS:-1}"
        b_state="$(mktemp)"
        b_cfg="$(mktemp)"
        cp "$SBX_STATE_FILE" "$b_state"
        [[ -f "$SBX_CONFIG_FILE" ]] && cp "$SBX_CONFIG_FILE" "$b_cfg"
        SBX_ENABLE_SOCKS=0
        export SBX_ENABLE_SOCKS
        sbx_save_env
        if ! apply_and_reload_or_rollback "$b_state" "$b_cfg"; then
          SBX_ENABLE_SOCKS="$prev_socks"
          export SBX_ENABLE_SOCKS
          sbx_save_env
          rm -f "$b_state" "$b_cfg"
          sbx_die "关闭 SOCKS5 失败，已自动回滚原配置。"
        fi
        rm -f "$b_state" "$b_cfg"
        echo "✅ SOCKS5 已一键关闭，端口 TCP/${SBX_SOCKS_PORT} 已停止监听，其他代理协议不受影响！"
      fi
      ;;
    status)
      if [[ "${SBX_ENABLE_SOCKS:-0}" == "1" ]]; then
        echo "当前 SOCKS5 状态: 已开启 (端口 TCP/${SBX_SOCKS_PORT})"
        local tg_files=("${SBX_CLIENTS_DIR}"/*/telegram-socks5.txt)
        for tf in "${tg_files[@]}"; do
          [[ -f "$tf" ]] && echo "[$(basename "$(dirname "$tf")")] $(cat "$tf")"
        done
      else
        echo "当前 SOCKS5 状态: 已关闭"
      fi
      echo "💡 一键开启: dcx socks on   |   一键关闭: dcx socks off"
      ;;
    *)
      sbx_die "用法: dcx socks [on|off|status]"
      ;;
  esac
}

cmd_ipv6() {
  local action="${1:-status}"
  local hy2_en anytls_en tuic_en sub_en detected_v6
  hy2_en="$(hy2_is_enabled)"
  anytls_en="$(anytls_is_enabled)"
  tuic_en="$(tuic_is_enabled)"
  sub_en="$SBX_ENABLE_SUB"
  if ! sbx_certs_valid; then
    sub_en=0
  fi
  detected_v6="$(sbx_detect_server_ipv6 "$SBX_DOMAIN")"

  case "${action,,}" in
    on|open|enable|1)
      SBX_SUB_BASE64_IPV6=1
      export SBX_SUB_BASE64_IPV6
      sbx_save_env
      sbx_generate_client_artifacts "$SBX_STATE_FILE" "$SBX_CLIENTS_DIR" "$SBX_SUB_DIR" "$SBX_DOMAIN" "$hy2_en" "$SBX_ENABLE_SS" "$SBX_ENABLE_SOCKS" "$sub_en" "$anytls_en" "$tuic_en"
      if [[ -n "$detected_v6" ]]; then
        echo "✅ 通用 Base64 订阅已开启 IPv6 节点导出（小火箭等客户端刷新订阅即可看到 -IPv6 节点）。"
      else
        echo "⚠️ 已开启 SBX_SUB_BASE64_IPV6=1，但当前未检测到服务器公网 IPv6 地址（未生成 -IPv6 节点）。"
      fi
      ;;
    off|close|disable|0)
      SBX_SUB_BASE64_IPV6=0
      export SBX_SUB_BASE64_IPV6
      sbx_save_env
      sbx_generate_client_artifacts "$SBX_STATE_FILE" "$SBX_CLIENTS_DIR" "$SBX_SUB_DIR" "$SBX_DOMAIN" "$hy2_en" "$SBX_ENABLE_SS" "$SBX_ENABLE_SOCKS" "$sub_en" "$anytls_en" "$tuic_en"
      echo "✅ 通用 Base64 订阅已关闭 IPv6 节点导出，仅保留 IPv4 主力节点（小火箭刷新订阅生效；Clash / sing-box 独立 IPv6 分组不受影响）。"
      ;;
    status)
      if [[ "${SBX_SUB_BASE64_IPV6:-0}" == "1" ]]; then
        echo "当前通用 Base64 订阅 IPv6 节点导出: 已开启"
      else
        echo "当前通用 Base64 订阅 IPv6 节点导出: 已关闭 (默认仅导出 IPv4)"
      fi
      if [[ -n "$detected_v6" ]]; then
        echo "服务器 IPv6 检测: 已检测到公网 IPv6"
      else
        echo "服务器 IPv6 检测: 未检测到公网 IPv6"
      fi
      echo "💡 一键开启: dcx ipv6 on   |   一键关闭: dcx ipv6 off"
      ;;
    *)
      sbx_die "用法: dcx ipv6 [on|off|status]"
      ;;
  esac
}

cmd_check() {
  local active_count
  active_count="$(jq '[.clients[] | select(.status == "active")] | length' "$SBX_STATE_FILE")"
  if (( active_count < 1 )); then
    sbx_die "No active clients in $SBX_STATE_FILE"
  fi
  echo "Active clients: $active_count"
  if [[ -x "$SBX_CORE_BIN" && -f "$SBX_CONFIG_FILE" ]]; then
    "$SBX_CORE_BIN" check -c "$SBX_CONFIG_FILE"
    echo "sing-box config check: PASS"
  fi
}

main() {
  sbx_require_root
  sbx_acquire_lock
  sbx_load_env
  sbx_ensure_state_schema

  local cmd="${1:-show}"
  if [[ $# -gt 0 ]]; then
    shift || true
  fi
  case "$cmd" in
    add) cmd_add "$@" ;;
    list) cmd_list ;;
    show) cmd_show "$@" ;;
    revoke) cmd_revoke "$@" ;;
    delete) cmd_delete "$@" ;;
    regen) cmd_regen ;;
    socks|socks5) cmd_socks "$@" ;;
    ipv6|ipv6-sub) cmd_ipv6 "$@" ;;
    check) cmd_check ;;
    *) usage; exit 1 ;;
  esac
}

main "$@"
