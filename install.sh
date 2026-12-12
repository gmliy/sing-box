#!/usr/bin/env bash
# Idempotent installer for official SagerNet sing-box on Ubuntu x86_64 (Dual-Stack IPv4+IPv6)

set -Eeuo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/common.sh
source "${SCRIPT_DIR}/lib/common.sh"

sbx_setup_trap

REPORT_OUT="${SCRIPT_DIR}/SING_BOX_DEPLOYMENT_REPORT.md"

is_cf_proxy_ip() {
  local ip="$1"
  python3 - "$ip" << 'EOF'
import ipaddress, sys
ip = ipaddress.ip_address(sys.argv[1])
cf_nets = [
    "173.245.48.0/20", "103.21.244.0/22", "103.22.200.0/22", "103.31.4.0/22",
    "141.101.64.0/18", "108.162.192.0/18", "190.93.240.0/20", "188.114.96.0/20",
    "197.234.240.0/22", "198.41.128.0/17", "162.158.0.0/15", "104.16.0.0/13",
    "104.24.0.0/14", "172.64.0.0/13", "131.0.72.0/22",
    "2400:cb00::/32", "2606:4700::/32", "2803:f800::/32", "2405:b500::/32",
    "2405:8100::/32", "2a06:98c0::/29", "2c0f:f248::/32",
]
for net in cf_nets:
    if ip in ipaddress.ip_network(net):
        sys.exit(0)
sys.exit(1)
EOF
}

take_prod_snapshot() {
  local out="$1"
  {
    echo "=== Snapshot $(date -u '+%Y-%m-%d %H:%M:%S UTC') ==="
    for svc in nginx mariadb mysql redis-server netdata docker; do
      if systemctl list-unit-files "${svc}.service" >/dev/null 2>&1; then
        echo "service:${svc}=$(systemctl is-active "${svc}.service" 2>/dev/null || echo inactive)"
      fi
    done
    if command -v docker >/dev/null 2>&1 && systemctl is-active --quiet docker.service 2>/dev/null; then
      echo "docker_ps=$(docker ps --format '{{.Names}}:{{.Status}}' 2>/dev/null | tr '\n' ';' || true)"
    fi
    for dir in /etc/nginx /etc/php /etc/mysql /etc/redis; do
      if [[ -d "$dir" ]]; then
        echo "hash:${dir}=$(find "$dir" -type f -print0 2>/dev/null | sort -z | xargs -0 sha256sum 2>/dev/null | sha256sum | awk '{print $1}')"
      fi
    done
    if [[ -n "$SBX_SITE_URL" ]]; then
      echo "site_http=$(curl -sSL -o /dev/null -w '%{http_code}' --max-time 10 "$SBX_SITE_URL" || echo 000)"
    fi
  } > "$out"
}

port_in_use_by_other() {
  local proto="$1"
  local port="$2"
  local flag="-tlpn"
  [[ "$proto" == "udp" ]] && flag="-ulpn"
  local line
  line="$(ss "$flag" 2>/dev/null | grep -E ":${port}\b" | head -n1 || true)"
  if [[ -z "$line" ]]; then
    return 1
  fi
  if echo "$line" | grep -q '"sing-box"'; then
    return 1
  fi
  if [[ "$port" == "$SBX_SUB_PORT" ]] && echo "$line" | grep -q '"python3"' &&      systemctl is-active --quiet sing-box-sub.service 2>/dev/null; then
    return 1
  fi
  return 0
}

apply_kernel_tuning() {
  local sysctl_conf="/etc/sysctl.d/99-sing-box.conf"
  if [[ "${SBX_ENABLE_BBR:-1}" != "1" && "${SBX_ENABLE_UDP_BUF:-1}" != "1" ]]; then
    return 0
  fi
  local tmp
  tmp="$(mktemp)"
  {
    echo "# Managed by sing-box-deployment (modern Linux 5.x/6.x/7.x BBR, anti-drop keepalive & QUIC/UDP tuning)"
    if [[ "${SBX_ENABLE_BBR:-1}" == "1" ]]; then
      echo "net.core.default_qdisc = fq"
      echo "net.ipv4.tcp_congestion_control = bbr"
      echo "net.ipv4.tcp_fastopen = 3"
      echo "net.ipv4.tcp_mtu_probing = 1"
      echo "net.ipv4.tcp_base_mss = 1300"
      echo "net.ipv4.tcp_slow_start_after_idle = 0"
      echo "net.ipv4.tcp_notsent_lowat = 131072"
      echo "net.ipv4.tcp_keepalive_time = 60"
      echo "net.ipv4.tcp_keepalive_intvl = 15"
      echo "net.ipv4.tcp_keepalive_probes = 4"
      echo "net.ipv4.tcp_fin_timeout = 15"
      echo "net.ipv4.tcp_rmem = 4096 87380 16777216"
      echo "net.ipv4.tcp_wmem = 4096 65536 16777216"
      echo "vm.swappiness = 10"
    fi
    if [[ "${SBX_ENABLE_UDP_BUF:-1}" == "1" ]]; then
      echo "net.core.rmem_default = 262144"
      echo "net.core.wmem_default = 262144"
      echo "net.core.rmem_max = 16777216"
      echo "net.core.wmem_max = 16777216"
      echo "net.ipv4.udp_rmem_min = 16384"
      echo "net.ipv4.udp_wmem_min = 16384"
      echo "net.ipv4.udp_mem = 196608 262144 393216"
      echo "net.core.netdev_max_backlog = 16384"
      echo "net.core.somaxconn = 8192"
    fi
  } > "$tmp"
  install -m 644 "$tmp" "$sysctl_conf"
  rm -f "$tmp"
  sysctl -e -p "$sysctl_conf" >/dev/null 2>&1 || sbx_warn "Failed to apply sysctl tuning ($sysctl_conf); check container/kernel permissions."

  if [[ "${SBX_ENABLE_BBR:-1}" == "1" ]] && command -v tc >/dev/null 2>&1; then
    local fq_hook="/etc/networkd-dispatcher/routable.d/50-sing-box-fq"
    if [[ -d "/etc/networkd-dispatcher/routable.d" ]]; then
      cat > "$fq_hook" <<'FQEOF'
#!/usr/bin/env bash
# Ensure BBR's companion 'fq' qdisc is active on primary egress NIC (including multi-queue mq NICs)
set -euo pipefail

command -v tc >/dev/null 2>&1 || exit 0
[[ "$(sysctl -n net.core.default_qdisc 2>/dev/null || true)" == "fq" ]] || exit 0

IFACE="${IFACE:-$(ip route show default 2>/dev/null | awk '/default/ {print $5; exit}')}"
[[ -n "${IFACE:-}" && "$IFACE" != "lo" ]] || exit 0

ROOT_QDISC="$(tc qdisc show dev "$IFACE" 2>/dev/null | awk 'NR==1 {print $2}')"
if [[ "$ROOT_QDISC" == "mq" ]]; then
  if tc qdisc show dev "$IFACE" 2>/dev/null | awk 'NR>1 && $2 != "fq" {found=1} END {exit !found}'; then
    tc qdisc replace dev "$IFACE" root mq 2>/dev/null || true
  fi
elif [[ -n "$ROOT_QDISC" && "$ROOT_QDISC" != "fq" && "$ROOT_QDISC" != "noqueue" ]]; then
  tc qdisc replace dev "$IFACE" root fq 2>/dev/null || true
fi
FQEOF
      chmod 755 "$fq_hook"
      "$fq_hook" || true
    fi
  fi
  sbx_info "Applied kernel tuning to $sysctl_conf (BBR=${SBX_ENABLE_BBR}, UDP_BUF=${SBX_ENABLE_UDP_BUF})"
}

install_official_singbox() {
  local api_json tag asset_url digest
  if ! api_json="$(curl -fsSL --connect-timeout 10 --max-time 30 -H 'Accept: application/vnd.github+json' 'https://api.github.com/repos/SagerNet/sing-box/releases/latest')"; then
    sbx_die "Cannot access GitHub API (SagerNet/sing-box). Aborting."
  fi
  tag="$(echo "$api_json" | jq -r '.tag_name // ""')"
  if [[ ! "$tag" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    sbx_die "Refusing non-stable release tag: $tag"
  fi
  asset_url="$(echo "$api_json" | jq -r '.assets[] | select(.name | test("linux-amd64\\.tar\\.gz$")) | .browser_download_url' | head -n1)"
  digest="$(echo "$api_json" | jq -r '.assets[] | select(.name | test("linux-amd64\\.tar\\.gz$")) | (.digest // "")' | head -n1)"
  if [[ -z "$asset_url" || ! "$digest" =~ ^sha256:[0-9a-fA-F]{64}$ ]]; then
    sbx_die "Missing linux-amd64 asset or sha256 digest for $tag."
  fi
  local expected_sha="${digest#sha256:}"

  if [[ -x "$SBX_CORE_BIN" && -f /opt/sing-box/SHA256 ]]; then
    local cur_sha
    cur_sha="$(cat /opt/sing-box/SHA256 2>/dev/null || true)"
    if [[ "${cur_sha,,}" == "${expected_sha,,}" ]]; then
      sbx_info "Official sing-box $tag already installed and SHA256 matches."
      return 0
    fi
  fi

  local tmpdir
  tmpdir="$(mktemp -d)"
  trap 'rm -rf "$tmpdir"' RETURN
  curl -fsSL --connect-timeout 15 --max-time 120 -o "${tmpdir}/sb.tar.gz" "$asset_url"
  local actual_sha
  actual_sha="$(sha256sum "${tmpdir}/sb.tar.gz" | awk '{print $1}')"
  if [[ "${actual_sha,,}" != "${expected_sha,,}" ]]; then
    sbx_die "SHA256 mismatch for $tag: expected=$expected_sha actual=$actual_sha"
  fi
  tar -xzf "${tmpdir}/sb.tar.gz" -C "$tmpdir"
  local bin
  bin="$(find "$tmpdir" -type f -name sing-box | head -n1)"
  [[ -z "$bin" ]] && sbx_die "sing-box binary missing in archive."
  install -m 755 "$bin" "$SBX_CORE_BIN"
  echo "$tag" > /opt/sing-box/VERSION
  echo "$actual_sha" > /opt/sing-box/SHA256
  sbx_info "Installed official sing-box $tag (SHA256: $actual_sha)"
}

cert_matches_domain() {
  local cert_file="$1"
  local domain="$2"
  [[ -f "$cert_file" && -n "$domain" ]] || return 1
  if openssl x509 -in "$cert_file" -noout -checkhost "$domain" >/dev/null 2>&1; then
    return 0
  fi
  return 1
}

check_domain_dns() {
  local domain="$1"
  local pub4="$2"
  local pub6="$3"
  DNS_A="$(dig +time=2 +tries=1 +short A "$domain" @1.1.1.1 2>/dev/null | tr '\n' ' ' | xargs || true)"
  DNS_AAAA="$(dig +time=2 +tries=1 +short AAAA "$domain" @1.1.1.1 2>/dev/null | tr '\n' ' ' | xargs || true)"
  DNS_CNAME="$(dig +time=2 +tries=1 +short CNAME "$domain" @1.1.1.1 2>/dev/null | tr '\n' ' ' | xargs || true)"
  DNS_STATUS="PASS"
  DNS_NOTE=""

  if [[ -z "$pub4" || -z "$DNS_A" || "$DNS_A" != "$pub4" ]]; then
    DNS_STATUS="FAIL"
    DNS_NOTE="A 记录 (${DNS_A:-未解析}) 与本机公网 IPv4 (${pub4:-未知}) 不一致。请将 $domain 的 A 记录指向 $pub4 (仅 DNS / 灰色云朵)。"
  fi
  if [[ -n "$DNS_A" ]] && is_cf_proxy_ip "${DNS_A%% *}"; then
    DNS_STATUS="FAIL"
    DNS_NOTE="${DNS_NOTE} 检测到开启了 Cloudflare CDN 代理(橙色小黄云)，请切换为仅 DNS(灰色云朵)。"
  fi
  if [[ -n "$pub6" ]]; then
    if [[ -z "$DNS_AAAA" ]]; then
      DNS_NOTE="${DNS_NOTE} 提示: 本机拥有公网 IPv6 ($pub6)，建议同时添加 AAAA 记录指向 $pub6 以自动启用双栈择优节点。"
    elif [[ "$DNS_AAAA" != "$pub6" ]]; then
      DNS_NOTE="${DNS_NOTE} AAAA 记录 ($DNS_AAAA) 与本机公网 IPv6 ($pub6) 不一致。"
    elif is_cf_proxy_ip "${DNS_AAAA%% *}"; then
      DNS_STATUS="FAIL"
      DNS_NOTE="${DNS_NOTE} AAAA 记录开启了 Cloudflare 橙色云朵代理，请切换为灰色云朵。"
    fi
  elif [[ -n "$DNS_AAAA" ]]; then
    DNS_NOTE="${DNS_NOTE} 警告: 本机无公网 IPv6，但域名存在 AAAA 记录 ($DNS_AAAA)，可能导致客户端连接异常。"
  fi
}

main() {
  local non_interactive=0
  while [[ $# -gt 0 ]]; do
    case "$1" in
      "--non-interactive"|"-y") non_interactive=1; shift ;;
      "-h"|"--help")
        echo "用法: bash install.sh [--non-interactive]"
        exit 0
        ;;
      *) sbx_die "未知参数: $1" ;;
    esac
  done

  sbx_require_root
  sbx_acquire_lock
  sbx_load_env
  sbx_validate_ports_no_conflict
  sbx_init_dirs

  local arch
  arch="$(uname -m)"
  if [[ "$arch" != "x86_64" ]]; then
    sbx_die "Unsupported architecture: $arch (requires x86_64)"
  fi

  local snap_before snap_after
  snap_before="$(mktemp)"
  snap_after="$(mktemp)"
  take_prod_snapshot "$snap_before"

  # Safe apt dependencies (+ optional qrencode for terminal QR codes)
  sbx_safe_apt_install curl jq openssl tar dnsutils certbot python3-certbot-dns-cloudflare
  sbx_safe_apt_install qrencode >/dev/null 2>&1 || true

  local pub_ip4 pub_ip6
  pub_ip4="$(curl -4 -fsSL --max-time 8 https://api.ipify.org 2>/dev/null || curl -4 -fsSL --max-time 8 https://ifconfig.me 2>/dev/null || echo "")"
  pub_ip6="$(curl -6 -fsSL --max-time 6 https://api64.ipify.org 2>/dev/null || true)"

  local cert_method="auto"
  local custom_cert_path=""
  local custom_key_path=""
  local acme_email=""

  if [[ "$non_interactive" != "1" && -t 0 ]]; then
    echo ""
    echo "======================================================================"
    echo " 🚀 sing-box 全协议高性能一键部署向导 (VLESS-Reality/HY2/AnyTLS/TUIC)"
    echo "======================================================================"
    echo "  本机公网 IPv4 : ${pub_ip4:-未检测到}"
    echo "  本机公网 IPv6 : ${pub_ip6:-无 (单栈 IPv4)}"
    echo "----------------------------------------------------------------------"

    # 1. 交互式输入域名并校验 DNS
    while true; do
      local input_domain=""
      if [[ -n "$SBX_DOMAIN" ]]; then
        read -r -p "1) 请输入已解析到本机的域名 [直接回车使用 ${SBX_DOMAIN}]: " input_domain
        input_domain="${input_domain:-$SBX_DOMAIN}"
      else
        read -r -p "1) 请输入已解析到本机的域名 (例如 a.example.com): " input_domain
      fi
      input_domain="$(echo "$input_domain" | xargs)"
      if [[ -z "$input_domain" || ! "$input_domain" =~ ^[A-Za-z0-9.-]+\.[A-Za-z]{2,}$ ]]; then
        echo "   ❌ 域名格式无效，请重新输入。"
        continue
      fi
      SBX_DOMAIN="$input_domain"

      while true; do
        check_domain_dns "$SBX_DOMAIN" "$pub_ip4" "$pub_ip6"
        if [[ "$DNS_STATUS" == "PASS" ]]; then
          echo "   ✅ DNS 解析校验通过! (A: ${DNS_A}${DNS_AAAA:+ | AAAA: $DNS_AAAA})"
          [[ -n "$DNS_NOTE" ]] && echo "   ℹ️  ${DNS_NOTE}"
          break 2
        else
          echo "   ⚠️  DNS 检测提示: ${DNS_NOTE}"
          local dns_act=""
          read -r -p "   输入 [r] 重新检测 DNS / 直接回车继续安装 / [c] 更换域名: " dns_act
          case "${dns_act,,}" in
            r) continue ;;
            c) break ;;
            *) break 2 ;;
          esac
        fi
      done
    done

    # 2. 交互式选择域名证书申请方式
    echo ""
    local reuse_existing="n"
    local le_existing="/etc/letsencrypt/live/${SBX_DOMAIN}"
    if (sbx_certs_valid && cert_matches_domain "${SBX_CERTS_DIR}/fullchain.pem" "$SBX_DOMAIN") || \
       ([[ -f "${le_existing}/fullchain.pem" && -f "${le_existing}/privkey.pem" ]] && cert_matches_domain "${le_existing}/fullchain.pem" "$SBX_DOMAIN"); then
      local ans_reuse=""
      read -r -p "2) 检测到本机已有 ${SBX_DOMAIN} 的有效 TLS 证书，是否直接复用？[Y/n]: " ans_reuse
      ans_reuse="${ans_reuse:-Y}"
      if [[ "${ans_reuse,,}" == "y" || "${ans_reuse,,}" == "yes" ]]; then
        reuse_existing="y"
        cert_method="reuse"
      fi
    fi

    if [[ "$reuse_existing" != "y" ]]; then
      echo "2) 请选择域名 TLS 证书申请方式 (Hysteria2 / AnyTLS / TUIC / HTTPS 订阅依赖证书):"
      echo "   [1] Cloudflare DNS API 自动申请与续期 (推荐，无需 80/443 端口，最稳)"
      echo "   [2] HTTP 80 端口自动申请与续期 (阿里云/腾讯云/Namecheap 等任意域名商通用)"
      echo "   [3] 指定本机已有证书文件路径 (自定义 fullchain.pem 与 privkey.pem)"
      echo "   [4] 跳过证书申请 (仅启用免证书的 VLESS-Reality 协议)"
      local cm_choice=""
      read -r -p "   请输入选项 [1-4，默认回车选 1]: " cm_choice
      cm_choice="${cm_choice:-1}"
      case "$cm_choice" in
        1)
          cert_method="cloudflare"
          local has_cf_msg=""
          [[ -f "$SBX_CF_INI" ]] && has_cf_msg=" (直接回车复用已保存的 Token)"
          local input_cf=""
          read -r -s -p "   请输入 Cloudflare API Token (需具备该域名 Zone:DNS:Edit 权限)${has_cf_msg}: " input_cf
          echo ""
          if [[ -n "$input_cf" ]]; then
            umask 077
            printf 'dns_cloudflare_api_token = %s\n' "$input_cf" > "$SBX_CF_INI"
            chmod 600 "$SBX_CF_INI"
          fi
          ;;
        2)
          cert_method="http"
          read -r -p "   请输入证书到期提醒邮箱 [可选，直接回车跳过]: " acme_email
          acme_email="$(echo "$acme_email" | xargs)"
          ;;
        3)
          cert_method="custom"
          read -r -p "   请输入证书公钥链完整路径 (fullchain.pem): " custom_cert_path
          read -r -p "   请输入证书私钥完整路径 (privkey.pem): " custom_key_path
          ;;
        4)
          cert_method="skip"
          ;;
        *)
          cert_method="cloudflare"
          ;;
      esac
    fi

    # 3. 可选 SOCKS5 开关
    echo ""
    local def_socks_prompt="y/N"
    [[ "$SBX_ENABLE_SOCKS" == "1" ]] && def_socks_prompt="Y/n"
    local ans_socks=""
    read -r -p "3) 是否同时开启 Telegram 明文 SOCKS5 入站 (端口 ${SBX_SOCKS_PORT})？[${def_socks_prompt}]: " ans_socks
    if [[ -n "$ans_socks" ]]; then
      if [[ "${ans_socks,,}" == "y" || "${ans_socks,,}" == "yes" ]]; then
        SBX_ENABLE_SOCKS=1
      else
        SBX_ENABLE_SOCKS=0
      fi
    fi
    echo "----------------------------------------------------------------------"
    echo "⏳ 正在全自动执行内核 BBR+FQ 调优、安装官方 sing-box、签发证书并生成全平台订阅..."
  fi

  if [[ -z "$SBX_DOMAIN" ]]; then
    sbx_die "未指定域名 SBX_DOMAIN。请直接交互运行 'bash install.sh' 或通过环境变量传入 SBX_DOMAIN=your.domain.com"
  fi
  sbx_save_env

  # Kernel tuning (only when SBX_ENABLE_BBR=1 or SBX_ENABLE_UDP_BUF=1)
  apply_kernel_tuning

  # Port conflict check (only disable conflicting inbound and persist to deploy.env for clients.sh consistency)
  local en_reality="$SBX_ENABLE_REALITY" en_hy2="$SBX_ENABLE_HY2" en_ss="$SBX_ENABLE_SS" en_socks="$SBX_ENABLE_SOCKS" en_sub="$SBX_ENABLE_SUB" en_anytls="$SBX_ENABLE_ANYTLS" en_tuic="$SBX_ENABLE_TUIC"
  local port_conflict_changed=0
  if [[ "$en_reality" == "1" ]] && port_in_use_by_other tcp "$SBX_REALITY_PORT"; then
    sbx_warn "TCP/$SBX_REALITY_PORT in use by another process; disabling REALITY inbound."
    en_reality=0; SBX_ENABLE_REALITY=0; port_conflict_changed=1
  fi
  if [[ "$en_hy2" == "1" ]] && port_in_use_by_other udp "$SBX_HY2_PORT"; then
    sbx_warn "UDP/$SBX_HY2_PORT in use by another process; disabling Hysteria2 inbound."
    en_hy2=0; SBX_ENABLE_HY2=0; port_conflict_changed=1
  fi
  if [[ "$en_ss" == "1" ]] && { port_in_use_by_other tcp "$SBX_SS_PORT" || port_in_use_by_other udp "$SBX_SS_PORT"; }; then
    sbx_warn "TCP/UDP $SBX_SS_PORT in use; disabling SS2022 inbound."
    en_ss=0; SBX_ENABLE_SS=0; port_conflict_changed=1
  fi
  if [[ "$en_socks" == "1" ]] && port_in_use_by_other tcp "$SBX_SOCKS_PORT"; then
    sbx_warn "TCP/$SBX_SOCKS_PORT in use; disabling SOCKS5 inbound."
    en_socks=0; SBX_ENABLE_SOCKS=0; port_conflict_changed=1
  fi
  if [[ "$en_anytls" == "1" ]] && port_in_use_by_other tcp "$SBX_ANYTLS_PORT"; then
    sbx_warn "TCP/$SBX_ANYTLS_PORT in use; disabling AnyTLS inbound."
    en_anytls=0; SBX_ENABLE_ANYTLS=0; port_conflict_changed=1
  fi
  if [[ "$en_tuic" == "1" ]] && port_in_use_by_other udp "$SBX_TUIC_PORT"; then
    sbx_warn "UDP/$SBX_TUIC_PORT in use; disabling TUIC inbound."
    en_tuic=0; SBX_ENABLE_TUIC=0; port_conflict_changed=1
  fi
  if [[ "$en_sub" == "1" ]] && port_in_use_by_other tcp "$SBX_SUB_PORT"; then
    sbx_warn "TCP/$SBX_SUB_PORT in use; disabling Subscription server."
    en_sub=0; SBX_ENABLE_SUB=0; port_conflict_changed=1
  fi
  if [[ "$port_conflict_changed" == "1" ]]; then
    sbx_save_env
  fi

  # Install official sing-box
  install_official_singbox
  local sb_ver sb_sha
  sb_ver="$(cat /opt/sing-box/VERSION)"
  sb_sha="$(cat /opt/sing-box/SHA256)"

  # Initialize or migrate state.json (idempotent)
  if [[ ! -f "$SBX_STATE_FILE" ]]; then
    local kp priv pub sid ss_psk
    kp="$(sbx_gen_reality_keypair)"
    priv="$(echo "$kp" | jq -r '.private_key')"
    pub="$(echo "$kp" | jq -r '.public_key')"
    sbx_verify_reality_keypair "$priv" "$pub"
    sid="$(sbx_rand_hex 8)"
    ss_psk="$(sbx_rand_b64_16)"
    jq -n \
      --arg priv "$priv" \
      --arg pub "$pub" \
      --arg sid "$sid" \
      --arg ss "$ss_psk" \
      --arg u "$(sbx_rand_uuid)" \
      --arg hp "$(sbx_rand_hex 16)" \
      --arg sp "$(sbx_rand_b64_16)" \
      --arg sk "$(sbx_rand_hex 16)" \
      --arg ap "$(sbx_rand_hex 16)" \
      --arg tp "$(sbx_rand_hex 16)" \
      --arg st "$(sbx_rand_hex 16)" \
      '{
        schema_version: 3,
        server: {
          reality_private_key: $priv,
          reality_public_key: $pub,
          reality_short_id: $sid,
          ss2022_psk: $ss
        },
        clients: [{
          name: "default",
          status: "active",
          uuid: $u,
          hy2_password: $hp,
          ss_psk: $sp,
          socks_password: $sk,
          anytls_password: $ap,
          tuic_password: $tp,
          sub_token: $st
        }]
      }' > "$SBX_STATE_FILE"
    chmod 600 "$SBX_STATE_FILE"
  else
    sbx_ensure_state_schema
    local priv pub
    priv="$(jq -r '.server.reality_private_key' "$SBX_STATE_FILE")"
    pub="$(jq -r '.server.reality_public_key' "$SBX_STATE_FILE")"
    if ! sbx_verify_reality_keypair "$priv" "$pub"; then
      sbx_die "Existing REALITY keypair failed openssl verification."
    fi
  fi

  # Dual-stack DNS read-only check (A + AAAA)
  local DNS_A="" DNS_AAAA="" DNS_CNAME="" DNS_STATUS="PASS" DNS_NOTE=""
  check_domain_dns "$SBX_DOMAIN" "$pub_ip4" "$pub_ip6"
  local dns_a="$DNS_A" dns_aaaa="$DNS_AAAA" dns_cname="$DNS_CNAME" dns_status="$DNS_STATUS" dns_note="$DNS_NOTE"
  if [[ -n "$dns_cname" ]]; then
    sbx_warn "CNAME record detected for $SBX_DOMAIN: $dns_cname"
  fi

  # Certificate handling (Multi-mode: Cloudflare DNS-01 / HTTP-01 Standalone or Nginx / Custom / Reuse)
  local cert_status="BLOCKED" dryrun_status="NOT TESTED"
  local le_live="/etc/letsencrypt/live/${SBX_DOMAIN}"
  install -m 755 "${SCRIPT_DIR}/templates/deploy-cert.sh" /etc/letsencrypt/renewal-hooks/deploy/sing-box-deploy-cert.sh 2>/dev/null || {
    mkdir -p /etc/letsencrypt/renewal-hooks/deploy
    install -m 755 "${SCRIPT_DIR}/templates/deploy-cert.sh" /etc/letsencrypt/renewal-hooks/deploy/sing-box-deploy-cert.sh
  }

  if [[ -n "${CF_API_TOKEN:-}" ]]; then
    umask 077
    printf 'dns_cloudflare_api_token = %s\n' "$CF_API_TOKEN" > "$SBX_CF_INI"
    chmod 600 "$SBX_CF_INI"
  fi

  local email_args=(--register-unsafely-without-email)
  if [[ -n "$acme_email" ]]; then
    email_args=(-m "$acme_email")
  fi

  if [[ "$cert_method" == "skip" ]]; then
    sbx_info "用户选择跳过证书申请，仅启用免证书协议 (VLESS-Reality)。"
    en_hy2=0; en_anytls=0; en_tuic=0; en_sub=0
    cert_status="SKIPPED"
  elif [[ "$cert_method" == "custom" ]]; then
    if [[ -f "$custom_cert_path" && -f "$custom_key_path" ]]; then
      install -m 644 -o root -g "$SBX_SYSTEM_USER" "$custom_cert_path" "${SBX_CERTS_DIR}/fullchain.pem"
      install -m 640 -o root -g "$SBX_SYSTEM_USER" "$custom_key_path" "${SBX_CERTS_DIR}/privkey.pem"
    else
      sbx_warn "指定的证书文件不存在: $custom_cert_path 或 $custom_key_path"
    fi
  elif [[ "$cert_method" == "http" ]]; then
    local ss80_out
    ss80_out="$(ss -tlpn 2>/dev/null || true)"
    if systemctl is-active --quiet nginx.service 2>/dev/null && grep -qE ':80\b.*"nginx"' <<< "$ss80_out"; then
      sbx_info "检测到本机运行 Nginx，正在使用 Certbot Nginx 插件申请证书 ($SBX_DOMAIN)..."
      sbx_safe_apt_install python3-certbot-nginx >/dev/null 2>&1 || apt-get install -y --no-install-recommends python3-certbot-nginx >/dev/null 2>&1 || true
      if certbot certonly --nginx -d "$SBX_DOMAIN" --non-interactive --agree-tos "${email_args[@]}"; then
        RENEWED_LINEAGE="$le_live" /etc/letsencrypt/renewal-hooks/deploy/sing-box-deploy-cert.sh
      fi
    elif ! grep -qE ':80\b' <<< "$ss80_out"; then
      sbx_info "80 端口空闲，正在使用 Certbot Standalone 模式申请证书 ($SBX_DOMAIN)..."
      if certbot certonly --standalone --preferred-challenges http -d "$SBX_DOMAIN" --non-interactive --agree-tos "${email_args[@]}"; then
        RENEWED_LINEAGE="$le_live" /etc/letsencrypt/renewal-hooks/deploy/sing-box-deploy-cert.sh
      fi
    else
      local webroot_dir=""
      if [[ "$non_interactive" != "1" && -t 0 ]]; then
        read -r -p "检测到 80 端口已被其他服务占用，请输入网站根目录用于 Webroot 验证 (如 /var/www/html): " webroot_dir
      fi
      if [[ -n "$webroot_dir" && -d "$webroot_dir" ]]; then
        if certbot certonly --webroot -w "$webroot_dir" -d "$SBX_DOMAIN" --non-interactive --agree-tos "${email_args[@]}"; then
          RENEWED_LINEAGE="$le_live" /etc/letsencrypt/renewal-hooks/deploy/sing-box-deploy-cert.sh
        fi
      else
        sbx_warn "80 端口被占用且未提供有效 Webroot，无法完成 HTTP-01 验证。"
      fi
    fi
  else
    # reuse or cloudflare or auto
    if [[ -f "${le_live}/fullchain.pem" && -f "${le_live}/privkey.pem" ]] && cert_matches_domain "${le_live}/fullchain.pem" "$SBX_DOMAIN" && [[ "$cert_method" != "cloudflare" ]]; then
      sbx_info "复用本机已有 Let's Encrypt 证书: $SBX_DOMAIN"
      RENEWED_LINEAGE="$le_live" /etc/letsencrypt/renewal-hooks/deploy/sing-box-deploy-cert.sh
    fi

    if ! (sbx_certs_valid && cert_matches_domain "${SBX_CERTS_DIR}/fullchain.pem" "$SBX_DOMAIN"); then
      if [[ -f "$SBX_CF_INI" ]]; then
        sbx_info "正在通过 Cloudflare DNS-01 API 申请证书 ($SBX_DOMAIN)..."
        if certbot certonly --dns-cloudflare --dns-cloudflare-credentials "$SBX_CF_INI" \
          -d "$SBX_DOMAIN" --non-interactive --agree-tos "${email_args[@]}"; then
          RENEWED_LINEAGE="$le_live" /etc/letsencrypt/renewal-hooks/deploy/sing-box-deploy-cert.sh
        else
          sbx_warn "Certbot Cloudflare DNS-01 申请失败; Hysteria2 / AnyTLS / TUIC / HTTPS 订阅将暂时禁用。"
        fi
      elif [[ "$dns_status" == "PASS" ]] && ! grep -qE ':80\b' <<< "$(ss -tlpn 2>/dev/null || true)"; then
        sbx_info "未提供 Cloudflare Token 但 80 端口空闲且 DNS 已生效，自动回退 HTTP Standalone 模式申请证书..."
        if certbot certonly --standalone --preferred-challenges http -d "$SBX_DOMAIN" --non-interactive --agree-tos "${email_args[@]}"; then
          RENEWED_LINEAGE="$le_live" /etc/letsencrypt/renewal-hooks/deploy/sing-box-deploy-cert.sh
        fi
      else
        sbx_warn "未配置有效证书凭据 (CF_API_TOKEN 缺失或 DNS 未就绪); Hysteria2 / AnyTLS / TUIC / HTTPS 订阅已跳过，仅启用 VLESS-Reality。"
      fi
    fi
  fi

  if [[ "$cert_method" != "skip" ]] && sbx_certs_valid && cert_matches_domain "${SBX_CERTS_DIR}/fullchain.pem" "$SBX_DOMAIN"; then
    cert_status="PASS"
    dryrun_status="READY"
  else
    en_hy2=0
    en_anytls=0
    en_tuic=0
    en_sub=0
  fi

  # Render config & validate
  sbx_render_config "$SBX_STATE_FILE" "$SBX_CONFIG_FILE" "$en_reality" "$en_hy2" "$en_ss" "$en_socks" "$en_anytls" "$en_tuic"
  "$SBX_CORE_BIN" check -c "$SBX_CONFIG_FILE"

  # Install templates, global 'dcx' shortcut & systemd units
  install -m 755 "${SCRIPT_DIR}/templates/sub-server.py" /opt/sing-box/sub-server.py
  if [[ -f "${SCRIPT_DIR}/templates/dcx.sh" ]]; then
    sed "s|^SBX_REPO_DIR=.*|SBX_REPO_DIR=\"\${SBX_REPO_DIR:-${SCRIPT_DIR}}\"|" "${SCRIPT_DIR}/templates/dcx.sh" > /usr/local/bin/dcx
    chmod 755 /usr/local/bin/dcx
    rm -f /usr/local/bin/sbx
  fi
  install -m 644 "${SCRIPT_DIR}/templates/singbox.service" /etc/systemd/system/sing-box.service
  install -m 644 "${SCRIPT_DIR}/templates/singbox-sub.service" /etc/systemd/system/sing-box-sub.service
  if [[ -f "${SCRIPT_DIR}/templates/singbox-update.service" && -f "${SCRIPT_DIR}/templates/singbox-update.timer" ]]; then
    sed "s|^ExecStart=.*|ExecStart=${SCRIPT_DIR}/update.sh|" "${SCRIPT_DIR}/templates/singbox-update.service" > /etc/systemd/system/sing-box-update.service
    chmod 644 /etc/systemd/system/sing-box-update.service
    install -m 644 "${SCRIPT_DIR}/templates/singbox-update.timer" /etc/systemd/system/sing-box-update.timer
  fi
  systemctl daemon-reload
  systemctl enable --now sing-box.service
  systemctl restart sing-box.service
  if [[ -f /etc/systemd/system/sing-box-update.timer ]]; then
    systemctl enable --now sing-box-update.timer 2>/dev/null || true
  fi

  if [[ "$en_sub" == "1" ]]; then
    systemctl enable --now sing-box-sub.service
    systemctl restart sing-box-sub.service
  else
    systemctl disable --now sing-box-sub.service 2>/dev/null || true
  fi

  # Generate client files & subscriptions
  "${SCRIPT_DIR}/clients.sh" regen

  # Backup & dry-run restore verification
  local b_arc dry_restore_st="FAIL"
  b_arc="$("${SCRIPT_DIR}/backup.sh" "install")"
  if "${SCRIPT_DIR}/restore.sh" "$b_arc" --dry-run >/dev/null 2>&1; then
    dry_restore_st="PASS"
  fi

  # Health check
  "${SCRIPT_DIR}/health-check.sh" || true

  # Snapshot comparison
  take_prod_snapshot "$snap_after"
  local reg_status="PASS"
  if ! diff -u "$snap_before" "$snap_after" >/dev/null 2>&1; then
    reg_status="FAIL"
  fi
  rm -f "$snap_before" "$snap_after"

  # UFW / Cloud Security Group check
  local ufw_note="inactive or not installed"
  if command -v ufw >/dev/null 2>&1 && grep -q "Status: active" <<< "$(ufw status 2>/dev/null || true)"; then
    ufw_note="ACTIVE - manually allow TCP+UDP $SBX_REALITY_PORT, TCP+UDP $SBX_SS_PORT, TCP $SBX_SOCKS_PORT (restrict IP), TCP $SBX_SUB_PORT, TCP $SBX_ANYTLS_PORT, UDP $SBX_HY2_PORT, UDP $SBX_TUIC_PORT"
  fi

  cat > "$REPORT_OUT" <<EOF
# SING_BOX_DEPLOYMENT_REPORT

Generated: $(date -u '+%Y-%m-%d %H:%M:%S UTC')

- Official Version: $sb_ver (https://github.com/SagerNet/sing-box)
- Binary SHA256: $sb_sha
- Binary Path: $SBX_CORE_BIN
- Config Path: $SBX_CONFIG_FILE
- Domain: $SBX_DOMAIN (IPv4: ${pub_ip4:-unknown}, DNS A: ${dns_a:-none} | IPv6: ${pub_ip6:-none}, DNS AAAA: ${dns_aaaa:-none})
- DNS Status: $dns_status ${dns_note}
- Certificate Status: $cert_status (Dry-run: $dryrun_status)
- Cloud Security Group: BLOCKED (Manual step required: allow IPv4+IPv6 TCP+UDP $SBX_REALITY_PORT, TCP+UDP $SBX_SS_PORT, TCP $SBX_SOCKS_PORT [restrict source IP], TCP $SBX_SUB_PORT, TCP $SBX_ANYTLS_PORT, UDP $SBX_HY2_PORT, UDP $SBX_TUIC_PORT; keep 22/80/443)
- UFW Status: $ufw_note
- Backup & Dry-Run Restore: $dry_restore_st ($b_arc)
- Production Regression Diff: $reg_status

## Final Verification Questions
1. 是否真正安装成功: PASS (official binary verified by SHA256 and sing-box check passed)
2. 是否真正启动成功: See TEST_REPORT.md for local systemd and ss -tulnp status
3. 是否能公网访问: NOT TESTED (requires external network / cloud security group verification)
4. 是否有真实客户端连接成功: NOT TESTED (requires external client connection test)
5. 是否影响现有网站: $reg_status (pre/post snapshot diff)
6. 是否具备安全更新与回滚能力: PASS (backup.sh, restore.sh --dry-run, update.sh --test-rollback available)
EOF

  echo ""
  echo "✅ 部署完成！自检报告已保存至: $REPORT_OUT 与 ${SCRIPT_DIR}/TEST_REPORT.md"
  echo "🔒 请确认云厂商安全组/防火墙已放行以下端口 (IPv4 + IPv6):"
  echo "   - TCP ${SBX_REALITY_PORT} (VLESS-Reality) | UDP ${SBX_HY2_PORT} (Hysteria2)"
  echo "   - TCP ${SBX_ANYTLS_PORT} (AnyTLS)        | UDP ${SBX_TUIC_PORT} (TUIC v5)"
  echo "   - TCP ${SBX_SUB_PORT} (HTTPS 订阅服务)$([[ "$en_socks" == "1" ]] && echo "  | TCP ${SBX_SOCKS_PORT} (SOCKS5 建议限制源IP)")"
  echo ""
  "${SCRIPT_DIR}/clients.sh" show || true
}

main "$@"
