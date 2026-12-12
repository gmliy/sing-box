#!/usr/bin/env bash
# Common library for sing-box deployment and management

set -Eeuo pipefail

SBX_CORE_BIN="${SBX_CORE_BIN:-/opt/sing-box/sing-box}"
SBX_ETC_DIR="${SBX_ETC_DIR:-/etc/sing-box}"
SBX_DEPLOY_ENV="${SBX_DEPLOY_ENV:-${SBX_ETC_DIR}/deploy.env}"
SBX_CONFIG_FILE="${SBX_CONFIG_FILE:-${SBX_ETC_DIR}/config.json}"
SBX_SECRETS_DIR="${SBX_SECRETS_DIR:-${SBX_ETC_DIR}/secrets}"
SBX_STATE_FILE="${SBX_STATE_FILE:-${SBX_SECRETS_DIR}/state.json}"
SBX_CF_INI="${SBX_CF_INI:-${SBX_SECRETS_DIR}/cloudflare.ini}"
SBX_CERTS_DIR="${SBX_CERTS_DIR:-${SBX_ETC_DIR}/certs}"
SBX_CLIENTS_DIR="${SBX_CLIENTS_DIR:-/root/sing-box-clients}"
SBX_SUB_DIR="${SBX_SUB_DIR:-/var/lib/sing-box-sub}"
SBX_BACKUP_DIR="${SBX_BACKUP_DIR:-/var/backups/sing-box}"
SBX_LOG_DIR="${SBX_LOG_DIR:-/var/log/sing-box-deploy}"
SBX_SYSTEM_USER="${SBX_SYSTEM_USER:-sing-box}"
SBX_LOCK_FILE="${SBX_LOCK_FILE:-/run/sing-box-deploy.lock}"

sbx_ts() {
  date '+%Y-%m-%d %H:%M:%S'
}

sbx_log() {
  local level="$1"
  shift
  local msg="$*"
  local line="[$(sbx_ts)] [$level] $msg"
  echo "$line" >&2
  if [[ -d "$SBX_LOG_DIR" && -w "$SBX_LOG_DIR" ]]; then
    echo "$line" >> "${SBX_LOG_DIR}/deploy.log" 2>/dev/null || true
  fi
}

sbx_info() { sbx_log "INFO" "$*"; }
sbx_warn() { sbx_log "WARN" "$*"; }
sbx_err()  { sbx_log "ERROR" "$*"; }

sbx_die() {
  sbx_err "$*"
  exit 1
}

sbx_on_err() {
  local exit_code="$1"
  local line_no="$2"
  local cmd="$3"
  sbx_err "Command failed (exit=$exit_code) at ${BASH_SOURCE[1]:-unknown}:$line_no: $cmd"
}

sbx_setup_trap() {
  trap 'sbx_on_err $? $LINENO "$BASH_COMMAND"' ERR
}

sbx_require_root() {
  if [[ "${EUID:-$(id -u)}" -ne 0 ]]; then
    sbx_die "Please run as root (use sudo)."
  fi
}

sbx_acquire_lock() {
  if [[ "${SBX_LOCK_HELD:-0}" == "1" ]]; then
    return 0
  fi
  mkdir -p "$(dirname "$SBX_LOCK_FILE")" 2>/dev/null || true
  exec 9>"$SBX_LOCK_FILE"
  if ! flock -n 9; then
    sbx_die "Another sing-box script is already running (lock: $SBX_LOCK_FILE)."
  fi
  export SBX_LOCK_HELD=1
}

# Load variables with priority: CLI env > /etc/sing-box/deploy.env > defaults
sbx_load_env() {
  local vars=(
    SBX_DOMAIN SBX_SITE_URL
    SBX_REALITY_PORT SBX_HY2_PORT SBX_SS_PORT SBX_SOCKS_PORT SBX_SUB_PORT SBX_ANYTLS_PORT SBX_TUIC_PORT
    SBX_REALITY_DEST SBX_NODE_PREFIX SBX_RESOLVE_STRATEGY
    SBX_ENABLE_REALITY SBX_ENABLE_HY2 SBX_ENABLE_SS SBX_ENABLE_SOCKS SBX_ENABLE_SUB SBX_ENABLE_ANYTLS SBX_ENABLE_TUIC
    SBX_ENABLE_IPV6_NODES SBX_IPV6_ADDR SBX_SUB_BASE64_IPV6
    SBX_ENABLE_ADBLOCK SBX_BLOCK_QUIC SBX_SSH_PORTS
    SBX_HY2_SALAMANDER SBX_HY2_SALAMANDER_PASS
    SBX_HY2_UP_MBPS SBX_HY2_DOWN_MBPS SBX_HY2_HOP_PORTS SBX_HY2_MASQUERADE SBX_ANYTLS_MIN_IDLE
    SBX_ENABLE_BBR SBX_ENABLE_UDP_BUF
  )
  local v
  for v in "${vars[@]}"; do
    if [[ -n "${!v+x}" ]]; then
      eval "__CLI_${v}=\"\${${v}}\""
    fi
  done

  if [[ -f "$SBX_DEPLOY_ENV" ]]; then
    # shellcheck source=/dev/null
    source "$SBX_DEPLOY_ENV"
  fi

  for v in "${vars[@]}"; do
    local cli_var="__CLI_${v}"
    if [[ -n "${!cli_var+x}" ]]; then
      eval "${v}=\"\${${cli_var}}\""
      unset "$cli_var"
    fi
  done

  SBX_DOMAIN="${SBX_DOMAIN:-}"
  SBX_SITE_URL="${SBX_SITE_URL:-}"
  SBX_REALITY_PORT="${SBX_REALITY_PORT:-8443}"
  SBX_HY2_PORT="${SBX_HY2_PORT:-8443}"
  SBX_SS_PORT="${SBX_SS_PORT:-8444}"
  SBX_SOCKS_PORT="${SBX_SOCKS_PORT:-8445}"
  SBX_SUB_PORT="${SBX_SUB_PORT:-8446}"
  SBX_ANYTLS_PORT="${SBX_ANYTLS_PORT:-8447}"
  SBX_TUIC_PORT="${SBX_TUIC_PORT:-8448}"
  SBX_REALITY_DEST="${SBX_REALITY_DEST:-www.apple.com}"
  SBX_NODE_PREFIX="${SBX_NODE_PREFIX:-auto}"
  SBX_RESOLVE_STRATEGY="${SBX_RESOLVE_STRATEGY:-prefer_ipv4}"
  SBX_ENABLE_REALITY="${SBX_ENABLE_REALITY:-1}"
  SBX_ENABLE_HY2="${SBX_ENABLE_HY2:-1}"
  SBX_ENABLE_SS="${SBX_ENABLE_SS:-0}"
  SBX_ENABLE_SOCKS="${SBX_ENABLE_SOCKS:-1}"
  SBX_ENABLE_SUB="${SBX_ENABLE_SUB:-1}"
  SBX_ENABLE_ANYTLS="${SBX_ENABLE_ANYTLS:-1}"
  SBX_ENABLE_TUIC="${SBX_ENABLE_TUIC:-1}"
  SBX_ENABLE_IPV6_NODES="${SBX_ENABLE_IPV6_NODES:-1}"
  SBX_IPV6_ADDR="${SBX_IPV6_ADDR:-}"
  SBX_SUB_BASE64_IPV6="${SBX_SUB_BASE64_IPV6:-0}"
  SBX_ENABLE_ADBLOCK="${SBX_ENABLE_ADBLOCK:-1}"
  SBX_BLOCK_QUIC="${SBX_BLOCK_QUIC:-1}"
  SBX_SSH_PORTS="${SBX_SSH_PORTS:-}"
  SBX_HY2_SALAMANDER="${SBX_HY2_SALAMANDER:-0}"
  SBX_HY2_SALAMANDER_PASS="${SBX_HY2_SALAMANDER_PASS:-}"
  # Leave empty by default so Hysteria2 uses native adaptive BBR (avoids 100Mbps cap & mobile Brutal oversending)
  SBX_HY2_UP_MBPS="${SBX_HY2_UP_MBPS:-}"
  SBX_HY2_DOWN_MBPS="${SBX_HY2_DOWN_MBPS:-}"
  SBX_HY2_HOP_PORTS="${SBX_HY2_HOP_PORTS:-}"
  SBX_HY2_MASQUERADE="${SBX_HY2_MASQUERADE:-https://www.bing.com}"
  SBX_ANYTLS_MIN_IDLE="${SBX_ANYTLS_MIN_IDLE:-2}"
  SBX_ENABLE_BBR="${SBX_ENABLE_BBR:-1}"
  SBX_ENABLE_UDP_BUF="${SBX_ENABLE_UDP_BUF:-1}"

  export SBX_DOMAIN SBX_SITE_URL SBX_REALITY_PORT SBX_HY2_PORT SBX_SS_PORT
  export SBX_SOCKS_PORT SBX_SUB_PORT SBX_ANYTLS_PORT SBX_TUIC_PORT SBX_REALITY_DEST SBX_NODE_PREFIX SBX_RESOLVE_STRATEGY
  export SBX_ENABLE_REALITY SBX_ENABLE_HY2 SBX_ENABLE_SS SBX_ENABLE_SOCKS SBX_ENABLE_SUB SBX_ENABLE_ANYTLS SBX_ENABLE_TUIC
  export SBX_ENABLE_IPV6_NODES SBX_IPV6_ADDR SBX_SUB_BASE64_IPV6
  export SBX_ENABLE_ADBLOCK SBX_BLOCK_QUIC SBX_SSH_PORTS
  export SBX_HY2_SALAMANDER SBX_HY2_SALAMANDER_PASS
  export SBX_HY2_UP_MBPS SBX_HY2_DOWN_MBPS SBX_HY2_HOP_PORTS SBX_HY2_MASQUERADE SBX_ANYTLS_MIN_IDLE SBX_ENABLE_BBR SBX_ENABLE_UDP_BUF
}

sbx_save_env() {
  mkdir -p "$SBX_ETC_DIR"
  cat > "$SBX_DEPLOY_ENV" <<EOF
SBX_DOMAIN=$(printf '%q' "$SBX_DOMAIN")
SBX_SITE_URL=$(printf '%q' "$SBX_SITE_URL")
SBX_REALITY_PORT=$(printf '%q' "$SBX_REALITY_PORT")
SBX_HY2_PORT=$(printf '%q' "$SBX_HY2_PORT")
SBX_SS_PORT=$(printf '%q' "$SBX_SS_PORT")
SBX_SOCKS_PORT=$(printf '%q' "$SBX_SOCKS_PORT")
SBX_SUB_PORT=$(printf '%q' "$SBX_SUB_PORT")
SBX_ANYTLS_PORT=$(printf '%q' "$SBX_ANYTLS_PORT")
SBX_TUIC_PORT=$(printf '%q' "$SBX_TUIC_PORT")
SBX_REALITY_DEST=$(printf '%q' "$SBX_REALITY_DEST")
SBX_NODE_PREFIX=$(printf '%q' "$SBX_NODE_PREFIX")
SBX_RESOLVE_STRATEGY=$(printf '%q' "$SBX_RESOLVE_STRATEGY")
SBX_ENABLE_REALITY=$(printf '%q' "$SBX_ENABLE_REALITY")
SBX_ENABLE_HY2=$(printf '%q' "$SBX_ENABLE_HY2")
SBX_ENABLE_SS=$(printf '%q' "$SBX_ENABLE_SS")
SBX_ENABLE_SOCKS=$(printf '%q' "$SBX_ENABLE_SOCKS")
SBX_ENABLE_SUB=$(printf '%q' "$SBX_ENABLE_SUB")
SBX_ENABLE_ANYTLS=$(printf '%q' "$SBX_ENABLE_ANYTLS")
SBX_ENABLE_TUIC=$(printf '%q' "$SBX_ENABLE_TUIC")
SBX_ENABLE_IPV6_NODES=$(printf '%q' "$SBX_ENABLE_IPV6_NODES")
SBX_IPV6_ADDR=$(printf '%q' "$SBX_IPV6_ADDR")
SBX_SUB_BASE64_IPV6=$(printf '%q' "$SBX_SUB_BASE64_IPV6")
SBX_ENABLE_ADBLOCK=$(printf '%q' "$SBX_ENABLE_ADBLOCK")
SBX_BLOCK_QUIC=$(printf '%q' "$SBX_BLOCK_QUIC")
SBX_SSH_PORTS=$(printf '%q' "$SBX_SSH_PORTS")
SBX_HY2_SALAMANDER=$(printf '%q' "$SBX_HY2_SALAMANDER")
SBX_HY2_SALAMANDER_PASS=$(printf '%q' "$SBX_HY2_SALAMANDER_PASS")
SBX_HY2_UP_MBPS=$(printf '%q' "$SBX_HY2_UP_MBPS")
SBX_HY2_DOWN_MBPS=$(printf '%q' "$SBX_HY2_DOWN_MBPS")
SBX_HY2_HOP_PORTS=$(printf '%q' "$SBX_HY2_HOP_PORTS")
SBX_HY2_MASQUERADE=$(printf '%q' "$SBX_HY2_MASQUERADE")
SBX_ANYTLS_MIN_IDLE=$(printf '%q' "$SBX_ANYTLS_MIN_IDLE")
SBX_ENABLE_BBR=$(printf '%q' "$SBX_ENABLE_BBR")
SBX_ENABLE_UDP_BUF=$(printf '%q' "$SBX_ENABLE_UDP_BUF")
EOF
  chmod 640 "$SBX_DEPLOY_ENV"
}

sbx_validate_port() {
  local p="$1"
  local name="$2"
  if [[ ! "$p" =~ ^[0-9]+$ ]] || (( p < 1 || p > 65535 )); then
    sbx_die "Invalid port for $name: $p"
  fi
}

sbx_validate_client_name() {
  local name="$1"
  if [[ ! "$name" =~ ^[A-Za-z0-9][A-Za-z0-9_-]{0,31}$ ]]; then
    return 1
  fi
  return 0
}

sbx_validate_ports_no_conflict() {
  sbx_validate_port "$SBX_REALITY_PORT" "SBX_REALITY_PORT"
  sbx_validate_port "$SBX_HY2_PORT" "SBX_HY2_PORT"
  sbx_validate_port "$SBX_SS_PORT" "SBX_SS_PORT"
  sbx_validate_port "$SBX_SOCKS_PORT" "SBX_SOCKS_PORT"
  sbx_validate_port "$SBX_SUB_PORT" "SBX_SUB_PORT"
  sbx_validate_port "$SBX_ANYTLS_PORT" "SBX_ANYTLS_PORT"
  sbx_validate_port "$SBX_TUIC_PORT" "SBX_TUIC_PORT"

  local tcp_ports=("$SBX_REALITY_PORT")
  local udp_ports=("$SBX_HY2_PORT")
  if [[ "$SBX_ENABLE_SS" == "1" ]]; then
    tcp_ports+=("$SBX_SS_PORT")
    udp_ports+=("$SBX_SS_PORT")
  fi
  if [[ "$SBX_ENABLE_SOCKS" == "1" ]]; then
    tcp_ports+=("$SBX_SOCKS_PORT")
  fi
  if [[ "$SBX_ENABLE_SUB" == "1" ]]; then
    tcp_ports+=("$SBX_SUB_PORT")
  fi
  if [[ "$SBX_ENABLE_ANYTLS" == "1" ]]; then
    tcp_ports+=("$SBX_ANYTLS_PORT")
  fi
  if [[ "$SBX_ENABLE_TUIC" == "1" ]]; then
    udp_ports+=("$SBX_TUIC_PORT")
  fi

  local i j
  for ((i=0; i<${#tcp_ports[@]}; i++)); do
    for ((j=i+1; j<${#tcp_ports[@]}; j++)); do
      if [[ "${tcp_ports[$i]}" == "${tcp_ports[$j]}" ]]; then
        sbx_die "TCP port conflict detected: ${tcp_ports[$i]}"
      fi
    done
  done
  for ((i=0; i<${#udp_ports[@]}; i++)); do
    for ((j=i+1; j<${#udp_ports[@]}; j++)); do
      if [[ "${udp_ports[$i]}" == "${udp_ports[$j]}" ]]; then
        sbx_die "UDP port conflict detected: ${udp_ports[$i]}"
      fi
    done
  done
}

sbx_init_dirs() {
  if ! id "$SBX_SYSTEM_USER" >/dev/null 2>&1; then
    useradd --system --no-create-home --shell /usr/sbin/nologin "$SBX_SYSTEM_USER"
  fi
  mkdir -p /opt/sing-box "$SBX_ETC_DIR" "$SBX_SECRETS_DIR" "$SBX_CERTS_DIR" \
           "$SBX_CLIENTS_DIR" "$SBX_SUB_DIR" "$SBX_BACKUP_DIR" "$SBX_LOG_DIR"
  chown root:"$SBX_SYSTEM_USER" "$SBX_ETC_DIR" "$SBX_CERTS_DIR" "$SBX_SUB_DIR"
  chmod 750 "$SBX_ETC_DIR" "$SBX_CERTS_DIR" "$SBX_SUB_DIR"
  chmod 700 "$SBX_SECRETS_DIR" "$SBX_CLIENTS_DIR" "$SBX_BACKUP_DIR"
  chmod 750 "$SBX_LOG_DIR"
}

sbx_safe_apt_install() {
  local pkgs=("$@")
  local missing=()
  local p
  for p in "${pkgs[@]}"; do
    if ! dpkg -s "$p" >/dev/null 2>&1; then
      missing+=("$p")
    fi
  done
  if (( ${#missing[@]} == 0 )); then
    sbx_info "All required apt packages already installed: ${pkgs[*]}"
    return 0
  fi

  sbx_info "Checking apt simulation for: ${missing[*]}"
  local sim_out=""
  if ! sim_out="$(apt-get -s install --no-install-recommends "${missing[@]}" 2>&1)"; then
    sbx_warn "apt-get simulation failed, running apt-get update and retrying once..."
    apt-get update -qq
    if ! sim_out="$(apt-get -s install --no-install-recommends "${missing[@]}" 2>&1)"; then
      sbx_err "apt-get simulation failed after update: $sim_out"
      return 2
    fi
  fi

  if echo "$sim_out" | grep -qE '^Remv '; then
    sbx_err "BLOCKED: apt simulation indicates package removal:"
    echo "$sim_out" | grep -E '^Remv ' >&2
    return 2
  fi
  # Match "Inst <pkg> [" strictly so "[all]" architecture tag is never misread as upgrade
  if echo "$sim_out" | grep -qE '^Inst [^ ]+ \['; then
    sbx_err "BLOCKED: apt simulation indicates package upgrade:"
    echo "$sim_out" | grep -E '^Inst [^ ]+ \[' >&2
    return 2
  fi

  sbx_info "Installing packages with --no-install-recommends: ${missing[*]}"
  DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=l NEEDRESTART_SUSPEND=1 \
    apt-get install -y --no-install-recommends "${missing[@]}"
}

sbx_gen_reality_keypair() {
  python3 - << 'EOF'
import base64, json, subprocess, tempfile, os

with tempfile.TemporaryDirectory() as d:
    priv_pem = os.path.join(d, "priv.pem")
    subprocess.run(["openssl", "genpkey", "-algorithm", "X25519", "-out", priv_pem], check=True)
    priv_der = subprocess.check_output(["openssl", "pkey", "-in", priv_pem, "-outform", "DER"])
    pub_der = subprocess.check_output(["openssl", "pkey", "-in", priv_pem, "-pubout", "-outform", "DER"])
    raw_priv = priv_der[-32:]
    raw_pub = pub_der[-32:]
    b64u = lambda b: base64.urlsafe_b64encode(b).rstrip(b"=").decode("ascii")
    print(json.dumps({"private_key": b64u(raw_priv), "public_key": b64u(raw_pub)}))
EOF
}

sbx_verify_reality_keypair() {
  local priv_b64u="$1"
  local pub_b64u="$2"
  python3 - "$priv_b64u" "$pub_b64u" << 'EOF'
import base64, subprocess, sys, tempfile, os

priv_s, pub_s = sys.argv[1], sys.argv[2]
def b64u_dec(s):
    pad = "=" * ((4 - len(s) % 4) % 4)
    return base64.urlsafe_b64decode(s + pad)

raw_priv = b64u_dec(priv_s)
raw_pub = b64u_dec(pub_s)
if len(raw_priv) != 32 or len(raw_pub) != 32:
    sys.exit(1)

# PKCS#8 prefix for X25519 private key
pkcs8_prefix = bytes.fromhex("302e020100300506032b656e04220420")
priv_der = pkcs8_prefix + raw_priv

with tempfile.TemporaryDirectory() as d:
    priv_path = os.path.join(d, "priv.der")
    with open(priv_path, "wb") as f:
        f.write(priv_der)
    pub_der = subprocess.check_output(
        ["openssl", "pkey", "-inform", "DER", "-in", priv_path, "-pubout", "-outform", "DER"],
        stderr=subprocess.DEVNULL,
    )
    derived_pub = pub_der[-32:]
    if derived_pub != raw_pub:
        sys.exit(1)
EOF
}

sbx_rand_hex() {
  local bytes="${1:-16}"
  openssl rand -hex "$bytes"
}

sbx_rand_b64_16() {
  openssl rand -base64 16
}

sbx_rand_uuid() {
  python3 -c 'import uuid; print(str(uuid.uuid4()))'
}

sbx_resolve_node_prefix() {
  local raw="${SBX_NODE_PREFIX:-}"
  if [[ -z "$raw" ]]; then
    echo ""
    return 0
  fi
  if [[ "${raw,,}" != "auto" ]]; then
    echo "$raw"
    return 0
  fi
  local cache_file="${SBX_ETC_DIR}/node_prefix.cache"
  python3 - "$cache_file" << 'PYEOF'
import json, os, re, sys, urllib.request

cache_file = sys.argv[1]

COUNTRY_ZH = {
    "AU": "澳大利亚", "NZ": "新西兰", "JP": "日本", "KR": "韩国", "SG": "新加坡",
    "HK": "香港", "TW": "台湾", "MO": "澳门", "MY": "马来西亚", "TH": "泰国",
    "ID": "印尼", "PH": "菲律宾", "VN": "越南", "IN": "印度", "AE": "阿联酋",
    "US": "美国", "CA": "加拿大", "MX": "墨西哥", "BR": "巴西", "CL": "智利",
    "GB": "英国", "UK": "英国", "DE": "德国", "FR": "法国", "NL": "荷兰",
    "CH": "瑞士", "SE": "瑞典", "FI": "芬兰", "NO": "挪威", "DK": "丹麦",
    "IE": "爱尔兰", "IT": "意大利", "ES": "西班牙", "PT": "葡萄牙", "AT": "奥地利",
    "PL": "波兰", "RU": "俄罗斯", "TR": "土耳其", "ZA": "南非",
}

CITY_ZH = {
    "sydney": "悉尼", "melbourne": "墨尔本", "brisbane": "布里斯班", "perth": "珀斯",
    "auckland": "奥克兰", "tokyo": "东京", "osaka": "大阪", "seoul": "首尔",
    "busan": "釜山", "singapore": "新加坡", "hong kong": "香港", "central": "香港",
    "taipei": "台北", "kaohsiung": "高雄", "kuala lumpur": "吉隆坡", "bangkok": "曼谷",
    "jakarta": "雅加达", "manila": "马尼拉", "mumbai": "孟买", "dubai": "迪拜",
    "los angeles": "洛杉矶", "san jose": "圣何塞", "san francisco": "旧金山",
    "santa clara": "硅谷", "sunnyvale": "硅谷", "seattle": "西雅图", "portland": "波特兰",
    "boardman": "俄勒冈", "dallas": "达拉斯", "chicago": "芝加哥", "ashburn": "弗吉尼亚",
    "new york": "纽约", "newark": "纽瓦克", "miami": "迈阿密", "atlanta": "亚特兰大",
    "phoenix": "凤凰城", "salt lake city": "盐湖城", "toronto": "多伦多",
    "vancouver": "温哥华", "montreal": "蒙特利尔", "london": "伦敦",
    "manchester": "曼彻斯特", "frankfurt": "法兰克福", "frankfurt am main": "法兰克福",
    "munich": "慕尼黑", "berlin": "柏林", "paris": "巴黎", "marseille": "马赛",
    "amsterdam": "阿姆斯特丹", "zurich": "苏黎世", "stockholm": "斯德哥尔摩",
    "helsinki": "赫尔辛基", "dublin": "都柏林", "milan": "米兰", "madrid": "马德里",
    "warsaw": "华沙", "moscow": "莫斯科", "istanbul": "伊斯坦布尔", "sao paulo": "圣保罗",
}

AWS_REGION_ZH = {
    "ap-southeast-2": "澳大利亚-悉尼", "ap-southeast-4": "澳大利亚-墨尔本",
    "ap-northeast-1": "日本-东京", "ap-northeast-3": "日本-大阪",
    "ap-northeast-2": "韩国-首尔", "ap-southeast-1": "新加坡",
    "ap-east-1": "香港", "ap-south-1": "印度-孟买",
    "us-west-1": "美国-硅谷", "us-west-2": "美国-俄勒冈",
    "us-east-1": "美国-弗吉尼亚", "us-east-2": "美国-俄亥俄",
    "ca-central-1": "加拿大-蒙特利尔", "eu-central-1": "德国-法兰克福",
    "eu-west-1": "爱尔兰-都柏林", "eu-west-2": "英国-伦敦",
    "eu-west-3": "法国-巴黎", "eu-north-1": "瑞典-斯德哥尔摩",
}

TRAD_TO_SIMP = str.maketrans(
    "亞國灣東倫磯聖蘭爾紐約邁達華溫澤島門奧클頓馬韓臺",
    "亚国湾东伦矶圣兰尔纽约迈达华温泽岛门奥克顿马韩台"
)

def clean(s):
    s = (s or "").strip().translate(TRAD_TO_SIMP)
    s = re.sub(r"[\s/]+", "-", s)
    s = re.sub(r"[^\w\u4e00-\u9fff-]", "", s)
    return s.strip("-")

def format_loc(cc, country, city):
    cc = (cc or "").upper()
    c_zh = COUNTRY_ZH.get(cc) or clean(country)
    city_raw = (city or "").strip()
    city_zh = CITY_ZH.get(city_raw.lower()) or clean(city_raw)
    if c_zh and city_zh:
        if city_zh in c_zh or c_zh in city_zh:
            return c_zh
        return f"{c_zh}-{city_zh}"
    return c_zh or city_zh or ""

res = ""
try:
    req = urllib.request.Request(
        "http://ip-api.com/json/?lang=zh-CN&fields=status,country,countryCode,city",
        headers={"User-Agent": "curl/8.0"},
    )
    with urllib.request.urlopen(req, timeout=3) as r:
        d = json.loads(r.read().decode("utf-8"))
        if d.get("status") == "success":
            res = format_loc(d.get("countryCode"), d.get("country"), d.get("city"))
except Exception:
    pass

if not res:
    try:
        req = urllib.request.Request("https://ipinfo.io/json", headers={"User-Agent": "curl/8.0"})
        with urllib.request.urlopen(req, timeout=3) as r:
            d = json.loads(r.read().decode("utf-8"))
            res = format_loc(d.get("country"), d.get("country"), d.get("city"))
    except Exception:
        pass

if not res:
    try:
        tok_req = urllib.request.Request(
            "http://169.254.169.254/latest/api/token",
            method="PUT",
            headers={"X-aws-ec2-metadata-token-ttl-seconds": "30"},
        )
        with urllib.request.urlopen(tok_req, timeout=1) as tr:
            tok = tr.read().decode("utf-8")
        reg_req = urllib.request.Request(
            "http://169.254.169.254/latest/meta-data/placement/region",
            headers={"X-aws-ec2-metadata-token": tok},
        )
        with urllib.request.urlopen(reg_req, timeout=1) as rr:
            reg = rr.read().decode("utf-8").strip()
            res = AWS_REGION_ZH.get(reg, "")
    except Exception:
        pass

if res:
    try:
        dname = os.path.dirname(cache_file)
        if os.path.isdir(dname) and os.access(dname, os.W_OK):
            with open(cache_file, "w", encoding="utf-8") as cf:
                cf.write(res + "\n")
    except OSError:
        pass
elif os.path.isfile(cache_file):
    try:
        with open(cache_file, "r", encoding="utf-8") as cf:
            res = cf.read().strip()
    except OSError:
        pass

print(res)
PYEOF
}

sbx_detect_server_ipv6() {
  local domain="${1:-$SBX_DOMAIN}"
  if [[ "${SBX_ENABLE_IPV6_NODES:-1}" != "1" ]]; then
    echo ""
    return 0
  fi
  python3 - "$domain" "${SBX_IPV6_ADDR:-}" << 'PYEOF'
import ipaddress, subprocess, sys

domain, explicit_v6 = sys.argv[1], sys.argv[2].strip()
cf_v6 = [
    ipaddress.ip_network("2400:cb00::/32"),
    ipaddress.ip_network("2606:4700::/32"),
    ipaddress.ip_network("2803:f800::/32"),
    ipaddress.ip_network("2405:b500::/32"),
    ipaddress.ip_network("2405:8100::/32"),
    ipaddress.ip_network("2a06:98c0::/29"),
    ipaddress.ip_network("2c0f:f248::/32"),
]

def valid_v6(s):
    try:
        ip = ipaddress.IPv6Address(s.strip())
        if not ip.is_global:
            return ""
        for net in cf_v6:
            if ip in net:
                return ""
        return str(ip)
    except ValueError:
        return ""

if explicit_v6:
    print(valid_v6(explicit_v6))
    sys.exit(0)

candidates = []
try:
    out = subprocess.check_output(
        ["dig", "+time=2", "+tries=1", "+short", "AAAA", domain, "@1.1.1.1"],
        stderr=subprocess.DEVNULL,
        timeout=3,
    ).decode("utf-8")
    candidates.extend(out.splitlines())
except Exception:
    pass

for c in candidates:
    v = valid_v6(c)
    if v:
        print(v)
        sys.exit(0)
print("")
PYEOF
}

sbx_node_name() {
  local proto="$1"
  local prefix="${2-${SBX_NODE_PREFIX:-}}"
  if [[ -n "$prefix" ]]; then
    echo "${prefix}-${proto}"
  else
    echo "${proto}"
  fi
}

sbx_ensure_state_schema() {
  if [[ ! -f "$SBX_STATE_FILE" ]]; then
    return 0
  fi
  python3 - "$SBX_STATE_FILE" << 'EOF'
import json, os, secrets, sys

path = sys.argv[1]
with open(path, "r", encoding="utf-8") as f:
    st = json.load(f)

st["schema_version"] = 3
srv = st.setdefault("server", {})
srv.setdefault("ss2022_psk", "")
srv.setdefault("reality_private_key", "")
srv.setdefault("reality_public_key", "")
srv.setdefault("reality_short_id", "")

clients = st.setdefault("clients", [])
for c in clients:
    c.setdefault("status", "active")
    c.setdefault("sub_token", "")
    c.setdefault("ss_psk", "")
    c.setdefault("hy2_password", "")
    c.setdefault("socks_password", "")
    if not c.get("anytls_password"):
        c["anytls_password"] = secrets.token_hex(16)
    if not c.get("tuic_password"):
        c["tuic_password"] = secrets.token_hex(16)

tmp = path + ".tmp"
with open(tmp, "w", encoding="utf-8") as f:
    json.dump(st, f, indent=2)
os.chmod(tmp, 0o600)
os.replace(tmp, path)
EOF
}

sbx_certs_valid() {
  local cert="${SBX_CERTS_DIR}/fullchain.pem"
  local key="${SBX_CERTS_DIR}/privkey.pem"
  if [[ ! -f "$cert" || ! -f "$key" ]]; then
    return 1
  fi
  local c_mod k_mod
  c_mod="$(openssl x509 -noout -modulus -in "$cert" 2>/dev/null | openssl md5 || true)"
  k_mod="$(openssl rsa -noout -modulus -in "$key" 2>/dev/null | openssl md5 || true)"
  # Fallback for ECDSA keys
  if [[ -z "$c_mod" || -z "$k_mod" || "$c_mod" != "$k_mod" ]]; then
    local c_pub k_pub
    c_pub="$(openssl x509 -in "$cert" -pubkey -noout 2>/dev/null | openssl sha256 || true)"
    k_pub="$(openssl pkey -in "$key" -pubout 2>/dev/null | openssl sha256 || true)"
    if [[ -z "$c_pub" || "$c_pub" != "$k_pub" ]]; then
      return 1
    fi
  fi
  if ! openssl x509 -checkend 86400 -noout -in "$cert" >/dev/null 2>&1; then
    return 1
  fi
  return 0
}

sbx_render_config() {
  local state_file="${1:-$SBX_STATE_FILE}"
  local out_file="${2:-$SBX_CONFIG_FILE}"
  local enable_reality="${3:-1}"
  local enable_hy2="${4:-0}"
  local enable_ss="${5:-$SBX_ENABLE_SS}"
  local enable_socks="${6:-$SBX_ENABLE_SOCKS}"
  local enable_anytls="${7:-0}"
  local enable_tuic="${8:-0}"

  if [[ ! -f "$state_file" ]]; then
    sbx_die "State file not found: $state_file"
  fi

  local cert_path="${SBX_CERTS_DIR}/fullchain.pem"
  local key_path="${SBX_CERTS_DIR}/privkey.pem"

  local tmp
  tmp="$(mktemp)"
  jq -n \
    --slurpfile st "$state_file" \
    --argjson en_reality "$enable_reality" \
    --argjson en_hy2 "$enable_hy2" \
    --argjson en_ss "$enable_ss" \
    --argjson en_socks "$enable_socks" \
    --argjson en_anytls "$enable_anytls" \
    --argjson en_tuic "$enable_tuic" \
    --argjson reality_port "$SBX_REALITY_PORT" \
    --argjson hy2_port "$SBX_HY2_PORT" \
    --argjson ss_port "$SBX_SS_PORT" \
    --argjson socks_port "$SBX_SOCKS_PORT" \
    --argjson anytls_port "$SBX_ANYTLS_PORT" \
    --argjson tuic_port "$SBX_TUIC_PORT" \
    --arg reality_dest "$SBX_REALITY_DEST" \
    --arg resolve_strategy "${SBX_RESOLVE_STRATEGY:-}" \
    --arg cert_path "$cert_path" \
    --arg key_path "$key_path" \
    --argjson hy2_salamander "${SBX_HY2_SALAMANDER:-0}" \
    --arg hy2_salamander_pass "${SBX_HY2_SALAMANDER_PASS:-}" \
    --arg hy2_up "${SBX_HY2_UP_MBPS:-}" \
    --arg hy2_down "${SBX_HY2_DOWN_MBPS:-}" \
    --arg hy2_masq "${SBX_HY2_MASQUERADE-https://www.bing.com}" \
    '
    ($st[0]) as $s |
    ($s.clients | map(select(.status == "active"))) as $active |
    {
      log: {
        level: "warn",
        timestamp: true
      },
      dns: {
        servers: [
          {
            type: "local",
            tag: "dns-local"
          }
        ],
        optimistic: true,
        cache_capacity: 8192
      },
      inbounds: (
        (if $en_reality == 1 then [{
          type: "vless",
          tag: "vless-reality-in",
          listen: "::",
          listen_port: $reality_port,
          tcp_fast_open: true,
          users: ($active | map({
            name: .name,
            uuid: .uuid,
            flow: "xtls-rprx-vision"
          })),
          tls: {
            enabled: true,
            server_name: $reality_dest,
            reality: {
              enabled: true,
              handshake: {
                server: $reality_dest,
                server_port: 443
              },
              private_key: $s.server.reality_private_key,
              short_id: [$s.server.reality_short_id]
            }
          }
        }] else [] end)
        +
        (if $en_hy2 == 1 then [{
          type: "hysteria2",
          tag: "hysteria2-in",
          listen: "::",
          listen_port: $hy2_port,
          users: ($active | map({
            name: .name,
            password: .hy2_password
          })),
          tls: {
            enabled: true,
            alpn: ["h3"],
            certificate_path: $cert_path,
            key_path: $key_path
          }
        }
        | (if ($hy2_salamander == 1 and $hy2_salamander_pass != "") then .obfs = {type: "salamander", password: $hy2_salamander_pass} else . end)
        | (if ($hy2_up != "" and ($hy2_up | test("^[0-9]+$"))) then .up_mbps = ($hy2_up | tonumber) else . end)
        | (if ($hy2_down != "" and ($hy2_down | test("^[0-9]+$"))) then .down_mbps = ($hy2_down | tonumber) else . end)
        | (if ($hy2_up == "" and $hy2_down == "") then .ignore_client_bandwidth = true else . end)
        | (if ($hy2_masq != "") then .masquerade = $hy2_masq else . end)
        ] else [] end)
        +
        (if $en_ss == 1 then [{
          type: "shadowsocks",
          tag: "ss2022-in",
          listen: "::",
          listen_port: $ss_port,
          tcp_fast_open: true,
          method: "2022-blake3-aes-128-gcm",
          password: $s.server.ss2022_psk,
          users: ($active | map({
            name: .name,
            password: .ss_psk
          }))
        }] else [] end)
        +
        (if $en_socks == 1 then [{
          type: "socks",
          tag: "socks5-in",
          listen: "::",
          listen_port: $socks_port,
          users: ($active | map({
            username: .name,
            password: .socks_password
          }))
        }] else [] end)
        +
        (if $en_anytls == 1 then [{
          type: "anytls",
          tag: "anytls-in",
          listen: "::",
          listen_port: $anytls_port,
          tcp_fast_open: true,
          users: ($active | map({
            name: .name,
            password: .anytls_password
          })),
          tls: {
            enabled: true,
            alpn: ["h2", "http/1.1"],
            certificate_path: $cert_path,
            key_path: $key_path
          }
        }] else [] end)
        +
        (if $en_tuic == 1 then [{
          type: "tuic",
          tag: "tuic-in",
          listen: "::",
          listen_port: $tuic_port,
          users: ($active | map({
            name: .name,
            uuid: .uuid,
            password: .tuic_password
          })),
          congestion_control: "bbr",
          auth_timeout: "5s",
          zero_rtt_handshake: true,
          heartbeat: "20s",
          tls: {
            enabled: true,
            alpn: ["h3"],
            certificate_path: $cert_path,
            key_path: $key_path
          }
        }] else [] end)
      ),
      outbounds: [
        {
          type: "direct",
          tag: "direct"
        }
      ],
      route: {
        default_domain_resolver: "dns-local",
        rules: [
          {
            action: "sniff",
            sniffer: ["bittorrent"],
            timeout: "100ms"
          },
          {
            port: [25],
            action: "reject"
          },
          {
            protocol: ["bittorrent"],
            action: "reject"
          },
          (
            { action: "resolve" }
            | (if $resolve_strategy != "" then .strategy = $resolve_strategy else . end)
          ),
          {
            ip_is_private: true,
            action: "reject"
          }
        ],
        final: "direct"
      }
    }
    ' > "$tmp"

  mv "$tmp" "$out_file"
  if id "$SBX_SYSTEM_USER" >/dev/null 2>&1; then
    chown root:"$SBX_SYSTEM_USER" "$out_file" 2>/dev/null || true
  fi
  chmod 640 "$out_file"
}

sbx_urlencode() {
  python3 -c 'import urllib.parse, sys; print(urllib.parse.quote(sys.argv[1], safe=""))' "$1"
}

sbx_generate_client_artifacts() {
  local state_file="${1:-$SBX_STATE_FILE}"
  local clients_dir="${2:-$SBX_CLIENTS_DIR}"
  local sub_dir="${3:-$SBX_SUB_DIR}"
  local server_addr="${4:-$SBX_DOMAIN}"
  local hy2_enabled="${5:-1}"
  local ss_enabled="${6:-$SBX_ENABLE_SS}"
  local socks_enabled="${7:-$SBX_ENABLE_SOCKS}"
  local sub_enabled="${8:-$SBX_ENABLE_SUB}"
  local anytls_enabled="${9:-0}"
  local tuic_enabled="${10:-0}"

  mkdir -p "$clients_dir" "$sub_dir"
  # Clean existing sub_dir token folders so revoked/deleted clients are immediately invalidated
  find "$sub_dir" -mindepth 1 -maxdepth 1 -exec rm -rf {} + 2>/dev/null || true

  local effective_prefix server_ipv6 ssh_ports_json
  effective_prefix="$(sbx_resolve_node_prefix)"
  server_ipv6="$(sbx_detect_server_ipv6 "$SBX_DOMAIN")"
  ssh_ports_json="$(python3 - "${SBX_SSH_PORTS:-}" << 'PYEOF'
import json, re, sys
raw = sys.argv[1] if len(sys.argv) > 1 else ""
ports = [22]
for tok in re.split(r"[\s,;]+", raw.strip()):
    if tok.isdigit():
        p = int(tok)
        if 1 <= p <= 65535 and p not in ports:
            ports.append(p)
print(json.dumps(ports))
PYEOF
)"

  if [[ "$sub_enabled" == "1" ]]; then
    local sub_title="${effective_prefix:-$SBX_DOMAIN}"
    printf '%s\n' "$sub_title" > "${sub_dir}/.profile_title"
    if id "$SBX_SYSTEM_USER" >/dev/null 2>&1; then
      chown root:"$SBX_SYSTEM_USER" "${sub_dir}/.profile_title" 2>/dev/null || true
    fi
    chmod 640 "${sub_dir}/.profile_title"
  fi

  local tag_vless tag_hy2 tag_ss tag_anytls tag_tuic
  tag_vless="$(sbx_node_name "VLESS-Reality" "$effective_prefix")"
  tag_hy2="$(sbx_node_name "Hysteria2" "$effective_prefix")"
  tag_ss="$(sbx_node_name "Shadowsocks-2022" "$effective_prefix")"
  tag_anytls="$(sbx_node_name "AnyTLS" "$effective_prefix")"
  tag_tuic="$(sbx_node_name "TUIC" "$effective_prefix")"

  local pbk sid ss_server_psk
  pbk="$(jq -r '.server.reality_public_key' "$state_file")"
  sid="$(jq -r '.server.reality_short_id' "$state_file")"
  ss_server_psk="$(jq -r '.server.ss2022_psk' "$state_file")"

  local active_names
  active_names="$(jq -r '.clients[] | select(.status == "active") | .name' "$state_file")"

  local name
  for name in $active_names; do
    local uuid hy2_pass ss_psk socks_pass anytls_pass tuic_pass sub_token
    uuid="$(jq -r --arg n "$name" '.clients[] | select(.name == $n) | .uuid' "$state_file")"
    hy2_pass="$(jq -r --arg n "$name" '.clients[] | select(.name == $n) | .hy2_password' "$state_file")"
    ss_psk="$(jq -r --arg n "$name" '.clients[] | select(.name == $n) | .ss_psk' "$state_file")"
    socks_pass="$(jq -r --arg n "$name" '.clients[] | select(.name == $n) | .socks_password' "$state_file")"
    anytls_pass="$(jq -r --arg n "$name" '.clients[] | select(.name == $n) | .anytls_password' "$state_file")"
    tuic_pass="$(jq -r --arg n "$name" '.clients[] | select(.name == $n) | .tuic_password' "$state_file")"
    sub_token="$(jq -r --arg n "$name" '.clients[] | select(.name == $n) | .sub_token' "$state_file")"

    local enc_vless enc_hy2 enc_ss enc_anytls enc_tuic enc_ss_cred enc_hy2_pass enc_anytls_pass enc_tuic_pass enc_socks_user enc_socks_pass
    enc_vless="$(sbx_urlencode "$tag_vless")"
    enc_hy2="$(sbx_urlencode "$tag_hy2")"
    enc_ss="$(sbx_urlencode "$tag_ss")"
    enc_anytls="$(sbx_urlencode "$tag_anytls")"
    enc_tuic="$(sbx_urlencode "$tag_tuic")"
    enc_ss_cred="$(sbx_urlencode "${ss_server_psk}:${ss_psk}")"
    enc_hy2_pass="$(sbx_urlencode "$hy2_pass")"
    enc_anytls_pass="$(sbx_urlencode "$anytls_pass")"
    enc_tuic_pass="$(sbx_urlencode "$tuic_pass")"
    enc_socks_user="$(sbx_urlencode "$name")"
    enc_socks_pass="$(sbx_urlencode "$socks_pass")"

    local vless_uri hy2_uri hy2_query ss_uri anytls_uri tuic_uri tg_uri
    vless_uri="vless://${uuid}@${server_addr}:${SBX_REALITY_PORT}?encryption=none&flow=xtls-rprx-vision&security=reality&sni=${SBX_REALITY_DEST}&fp=chrome&pbk=${pbk}&sid=${sid}&type=tcp#${enc_vless}"
    hy2_query="sni=${SBX_DOMAIN}&alpn=h3"
    if [[ "${SBX_HY2_DOWN_MBPS:-}" =~ ^[0-9]+$ ]]; then
      hy2_query="${hy2_query}&upmbps=${SBX_HY2_DOWN_MBPS}"
    fi
    if [[ "${SBX_HY2_UP_MBPS:-}" =~ ^[0-9]+$ ]]; then
      hy2_query="${hy2_query}&downmbps=${SBX_HY2_UP_MBPS}"
    fi
    if [[ "${SBX_HY2_SALAMANDER:-0}" == "1" && -n "${SBX_HY2_SALAMANDER_PASS:-}" ]]; then
      local enc_obfs
      enc_obfs="$(sbx_urlencode "$SBX_HY2_SALAMANDER_PASS")"
      hy2_query="${hy2_query}&obfs=salamander&obfs-password=${enc_obfs}"
    fi
    if [[ "${SBX_HY2_HOP_PORTS:-}" =~ ^[0-9]+[:-][0-9]+$ ]]; then
      hy2_query="${hy2_query}&mport=${SBX_HY2_HOP_PORTS/:/-}"
    fi
    hy2_uri="hysteria2://${enc_hy2_pass}@${SBX_DOMAIN}:${SBX_HY2_PORT}/?${hy2_query}#${enc_hy2}"
    local ss_userinfo_b64
    ss_userinfo_b64="$(printf '%s' "2022-blake3-aes-128-gcm:${ss_server_psk}:${ss_psk}" | base64 -w 0 | tr '+/' '-_' | tr -d '=')"
    ss_uri="ss://${ss_userinfo_b64}@${server_addr}:${SBX_SS_PORT}#${enc_ss}"
    local enc_anytls_alpn
    enc_anytls_alpn="$(sbx_urlencode "h2,http/1.1")"
    anytls_uri="anytls://${enc_anytls_pass}@${SBX_DOMAIN}:${SBX_ANYTLS_PORT}/?sni=${SBX_DOMAIN}&fp=chrome&alpn=${enc_anytls_alpn}#${enc_anytls}"
    tuic_uri="tuic://${uuid}:${enc_tuic_pass}@${SBX_DOMAIN}:${SBX_TUIC_PORT}?congestion_control=bbr&alpn=h3&sni=${SBX_DOMAIN}&udp_relay_mode=native&reduce_rtt=1&allow_insecure=0#${enc_tuic}"
    tg_uri="https://t.me/socks?server=${server_addr}&port=${SBX_SOCKS_PORT}&user=${enc_socks_user}&pass=${enc_socks_pass}"

    local cdir="${clients_dir}/${name}"
    mkdir -p "$cdir"
    chmod 700 "$cdir"

    {
      echo "$vless_uri"
      if [[ "$hy2_enabled" == "1" ]]; then
        echo "$hy2_uri"
      fi
      if [[ "$ss_enabled" == "1" ]]; then
        echo "$ss_uri"
      fi
      if [[ "$anytls_enabled" == "1" ]]; then
        echo "$anytls_uri"
      fi
      if [[ "$tuic_enabled" == "1" ]]; then
        echo "$tuic_uri"
      fi
      if [[ -n "$server_ipv6" && "${SBX_SUB_BASE64_IPV6:-0}" == "1" ]]; then
        local enc_vless_v6 enc_hy2_v6 enc_ss_v6 enc_anytls_v6 enc_tuic_v6
        enc_vless_v6="$(sbx_urlencode "${tag_vless}-IPv6")"
        enc_hy2_v6="$(sbx_urlencode "${tag_hy2}-IPv6")"
        enc_ss_v6="$(sbx_urlencode "${tag_ss}-IPv6")"
        enc_anytls_v6="$(sbx_urlencode "${tag_anytls}-IPv6")"
        enc_tuic_v6="$(sbx_urlencode "${tag_tuic}-IPv6")"
        echo "vless://${uuid}@[${server_ipv6}]:${SBX_REALITY_PORT}?encryption=none&flow=xtls-rprx-vision&security=reality&sni=${SBX_REALITY_DEST}&fp=chrome&pbk=${pbk}&sid=${sid}&type=tcp#${enc_vless_v6}"
        if [[ "$hy2_enabled" == "1" ]]; then
          echo "hysteria2://${enc_hy2_pass}@[${server_ipv6}]:${SBX_HY2_PORT}/?${hy2_query}#${enc_hy2_v6}"
        fi
        if [[ "$ss_enabled" == "1" ]]; then
          echo "ss://${ss_userinfo_b64}@[${server_ipv6}]:${SBX_SS_PORT}#${enc_ss_v6}"
        fi
        if [[ "$anytls_enabled" == "1" ]]; then
          echo "anytls://${enc_anytls_pass}@[${server_ipv6}]:${SBX_ANYTLS_PORT}/?sni=${SBX_DOMAIN}&fp=chrome&alpn=${enc_anytls_alpn}#${enc_anytls_v6}"
        fi
        if [[ "$tuic_enabled" == "1" ]]; then
          echo "tuic://${uuid}:${enc_tuic_pass}@[${server_ipv6}]:${SBX_TUIC_PORT}?congestion_control=bbr&alpn=h3&sni=${SBX_DOMAIN}&udp_relay_mode=native&reduce_rtt=1&allow_insecure=0#${enc_tuic_v6}"
        fi
      fi
    } > "${cdir}/links.txt"
    chmod 600 "${cdir}/links.txt"

    if [[ "$socks_enabled" == "1" ]]; then
      echo "$tg_uri" > "${cdir}/telegram-socks5.txt"
      chmod 600 "${cdir}/telegram-socks5.txt"
    else
      rm -f "${cdir}/telegram-socks5.txt"
    fi

    # Build sing-box >= 1.14 client JSON (dual-stack TUN anti-leak + ipv4_only DNS + optimistic cache + AI/Media/Proxy grouping)
    jq -n \
      --arg server_addr "$server_addr" \
      --arg server_ipv6 "$server_ipv6" \
      --arg domain "$SBX_DOMAIN" \
      --arg reality_dest "$SBX_REALITY_DEST" \
      --arg pbk "$pbk" \
      --arg sid "$sid" \
      --arg uuid "$uuid" \
      --arg hy2_pass "$hy2_pass" \
      --arg anytls_pass "$anytls_pass" \
      --arg tuic_pass "$tuic_pass" \
      --arg ss_cred "${ss_server_psk}:${ss_psk}" \
      --arg tag_vless "$tag_vless" \
      --arg tag_hy2 "$tag_hy2" \
      --arg tag_ss "$tag_ss" \
      --arg tag_anytls "$tag_anytls" \
      --arg tag_tuic "$tag_tuic" \
      --argjson reality_port "$SBX_REALITY_PORT" \
      --argjson hy2_port "$SBX_HY2_PORT" \
      --argjson ss_port "$SBX_SS_PORT" \
      --argjson anytls_port "$SBX_ANYTLS_PORT" \
      --argjson tuic_port "$SBX_TUIC_PORT" \
      --argjson hy2_en "$hy2_enabled" \
      --argjson ss_en "$ss_enabled" \
      --argjson anytls_en "$anytls_enabled" \
      --argjson tuic_en "$tuic_enabled" \
      --argjson adblock_en "${SBX_ENABLE_ADBLOCK:-1}" \
      --argjson block_quic "${SBX_BLOCK_QUIC:-1}" \
      --argjson hy2_sal "${SBX_HY2_SALAMANDER:-0}" \
      --arg hy2_sal_pass "${SBX_HY2_SALAMANDER_PASS:-}" \
      --arg hy2_up "${SBX_HY2_UP_MBPS:-}" \
      --arg hy2_down "${SBX_HY2_DOWN_MBPS:-}" \
      --arg hy2_hop "${SBX_HY2_HOP_PORTS:-}" \
      --argjson anytls_min_idle "${SBX_ANYTLS_MIN_IDLE:-2}" \
      --argjson ssh_ports "$ssh_ports_json" \
      '
      ($tag_vless + "-IPv6") as $tag_vless_v6 |
      ($tag_hy2 + "-IPv6") as $tag_hy2_v6 |
      ($tag_ss + "-IPv6") as $tag_ss_v6 |
      ($tag_anytls + "-IPv6") as $tag_anytls_v6 |
      ($tag_tuic + "-IPv6") as $tag_tuic_v6 |
      (
        [$tag_vless]
        + (if $hy2_en == 1 then [$tag_hy2] else [] end)
        + (if $ss_en == 1 then [$tag_ss] else [] end)
        + (if $anytls_en == 1 then [$tag_anytls] else [] end)
        + (if $tuic_en == 1 then [$tag_tuic] else [] end)
      ) as $v4_node_tags |
      (
        if $server_ipv6 != "" then (
          [$tag_vless_v6]
          + (if $hy2_en == 1 then [$tag_hy2_v6] else [] end)
          + (if $ss_en == 1 then [$tag_ss_v6] else [] end)
          + (if $anytls_en == 1 then [$tag_anytls_v6] else [] end)
          + (if $tuic_en == 1 then [$tag_tuic_v6] else [] end)
        ) else [] end
      ) as $v6_node_tags |
      ($v4_node_tags + $v6_node_tags) as $node_tags |
      (
        [$tag_vless]
        + (if $anytls_en == 1 then [$tag_anytls] else [] end)
        + (if $ss_en == 1 then [$tag_ss] else [] end)
      ) as $v4_tcp_tags |
      (
        (if $hy2_en == 1 then [$tag_hy2] else [] end)
        + (if $tuic_en == 1 then [$tag_tuic] else [] end)
      ) as $v4_udp_tags |
      (($v4_udp_tags | length) > 0) as $has_udp |
      {
        server: "dns-direct",
        strategy: (if $server_ipv6 != "" then "ipv4_only" else "prefer_ipv4" end)
      } as $node_resolver |
      {
        server: "dns-direct",
        strategy: "prefer_ipv4"
      } as $direct_resolver |
      [
        "cn",
        "mzstatic.com",
        "cdn-apple.com",
        "aaplimg.com",
        "icloud-content.com",
        "windowsupdate.com",
        "update.microsoft.com",
        "delivery.mp.microsoft.com",
        "dl.delivery.mp.microsoft.com",
        "download.microsoft.com",
        "download.visualstudio.microsoft.com",
        "visualstudio.microsoft.com",
        "officecdn.microsoft.com.edgesuite.net",
        "baidupcs.com",
        "aliyundrive.com",
        "alipan.com",
        "quark.cn",
        "115.com",
        "xunlei.com",
        "steamcontent.com",
        "steamserver.net",
        "bilivideo.com",
        "bilivideo.cn",
        "acgvideo.com",
        "hdslb.com",
        "biliapi.net",
        "biliapi.com",
        "alicdn.com",
        "tbcdn.cn",
        "taobao.com",
        "tmall.com",
        "jd.com",
        "360buyimg.com",
        "qq.com",
        "qpic.cn",
        "qlogo.cn",
        "gtimg.cn",
        "gtimg.com",
        "myqcloud.com",
        "servicewechat.com",
        "tenpay.com",
        "bytedance.com",
        "byteimg.com",
        "bytednsdoc.com",
        "snssdk.com",
        "zijieapi.com",
        "douyin.com",
        "douyinvod.com",
        "douyincdn.com",
        "pstatp.com",
        "iqiyi.com",
        "iqiyipic.com",
        "71.am",
        "youku.com",
        "ykimg.com",
        "mgtv.com",
        "xiaohongshu.com",
        "xhscdn.com",
        "zhihu.com",
        "zhimg.com",
        "meituan.com",
        "meituan.net",
        "pinduoduo.com",
        "yangkeduo.com",
        "weibo.com",
        "sinaimg.cn",
        "csdn.net",
        "bdstatic.com",
        "baidu.com",
        "163.com",
        "126.net",
        "netease.com",
        "mi.com",
        "xiaomi.com",
        "oppo.com",
        "huawei.com"
      ] as $cn_suffixes |
      [
        "cursor.com",
        "cursor.sh",
        "cursorapi.com",
        "perplexity.ai",
        "pplx.ai",
        "x.ai",
        "grok.com",
        "huggingface.co",
        "hf.co",
        "openrouter.ai",
        "groq.com",
        "poe.com",
        "githubcopilot.com",
        "copilot-proxy.githubusercontent.com",
        "oaistatic.com",
        "oaiusercontent.com",
        "claudeusercontent.com",
        "discord.com",
        "discordapp.com",
        "discord.gg",
        "discord.media",
        "cdn.discordapp.com"
      ] as $ai_suffixes |
      [
        "spotify.com",
        "scdn.co",
        "pscdn.co",
        "spoti.fi",
        "twitch.tv",
        "ttvnw.net",
        "jtvnw.net",
        "ext-twitch.tv"
      ] as $media_suffixes |
      {
        log: {
          level: "warn",
          timestamp: true
        },
        http_clients: [
          {
            tag: "proxy-http",
            detour: "proxy"
          }
        ],
        dns: {
          servers: [
            {
              tag: "dns-remote",
              type: "https",
              server: "1.1.1.1",
              detour: "proxy"
            },
            {
              tag: "dns-direct",
              type: "https",
              server: "223.5.5.5"
            },
            {
              tag: "dns-local",
              type: "local"
            }
          ],
          rules: (
            [
              {
                domain: [$domain],
                server: "dns-direct"
              }
            ]
            + (if $adblock_en == 1 then [{
              rule_set: ["geosite-category-ads-all"],
              action: "reject"
            }] else [] end)
            + [
              {
                rule_set: ["geosite-private"],
                server: "dns-local"
              },
              {
                rule_set: ["geosite-cn", "geosite-apple@cn", "geosite-icloud@cn", "geosite-category-games@cn"],
                server: "dns-direct"
              },
              {
                domain_suffix: $cn_suffixes,
                server: "dns-direct"
              },
              {
                domain_suffix: ($ai_suffixes + $media_suffixes),
                server: "dns-remote"
              },
              {
                rule_set: [
                  "geosite-openai",
                  "geosite-anthropic",
                  "geosite-google-gemini",
                  "geosite-youtube",
                  "geosite-netflix",
                  "geosite-disney",
                  "geosite-tiktok",
                  "geosite-google",
                  "geosite-github",
                  "geosite-twitter",
                  "geosite-instagram",
                  "geosite-facebook",
                  "geosite-reddit",
                  "geosite-telegram",
                  "geosite-geolocation-!cn"
                ],
                server: "dns-remote"
              }
            ]
          ),
          strategy: "ipv4_only",
          reverse_mapping: true,
          optimistic: true,
          cache_capacity: 4096,
          timeout: "5s",
          final: "dns-remote"
        },
        inbounds: [
          {
            type: "tun",
            tag: "tun-in",
            address: ["172.19.0.1/30", "fdfe:dcba:9876::1/126"],
            mtu: 1400,
            auto_route: true,
            strict_route: true
          },
          {
            type: "mixed",
            tag: "mixed-in",
            listen: "127.0.0.1",
            listen_port: 7890
          }
        ],
        outbounds: (
          [
            {
              type: "selector",
              tag: "proxy",
              outbounds: (["auto-tcp", "auto"] + (if $has_udp then ["auto-udp"] else [] end) + (if $server_ipv6 != "" then ["ipv6"] else [] end) + $node_tags),
              default: "auto-tcp"
            },
            {
              type: "urltest",
              tag: "auto",
              outbounds: $v4_node_tags,
              url: "https://www.gstatic.com/generate_204",
              interval: "5m",
              tolerance: 150,
              idle_timeout: "20m",
              interrupt_exist_connections: false
            },
            {
              type: "vless",
              tag: $tag_vless,
              server: $server_addr,
              server_port: $reality_port,
              uuid: $uuid,
              flow: "xtls-rprx-vision",
              tcp_keep_alive: "30s",
              tcp_keep_alive_interval: "15s",
              connect_timeout: "5s",
              domain_resolver: $node_resolver,
              tls: {
                enabled: true,
                server_name: $reality_dest,
                utls: {
                  enabled: true,
                  fingerprint: "chrome"
                },
                reality: {
                  enabled: true,
                  public_key: $pbk,
                  short_id: $sid
                }
              }
            }
          ]
          +
          (if $hy2_en == 1 then [
            {
              type: "hysteria2",
              tag: $tag_hy2,
              server: $domain,
              server_port: $hy2_port,
              password: $hy2_pass,
              connect_timeout: "5s",
              domain_resolver: $node_resolver,
              tls: {
                enabled: true,
                server_name: $domain,
                alpn: ["h3"]
              }
            }
            | (if ($hy2_hop != "" and ($hy2_hop | test("^[0-9]+[:-][0-9]+$"))) then del(.server_port) | .server_ports = [($hy2_hop | sub("-"; ":"))] | .hop_interval = "30s" else . end)
            | (if ($hy2_down != "" and ($hy2_down | test("^[0-9]+$"))) then .up_mbps = ($hy2_down | tonumber) else . end)
            | (if ($hy2_up != "" and ($hy2_up | test("^[0-9]+$"))) then .down_mbps = ($hy2_up | tonumber) else . end)
            | (if ($hy2_sal == 1 and $hy2_sal_pass != "") then .obfs = {type: "salamander", password: $hy2_sal_pass} else . end)
          ] else [] end)
          +
          (if $ss_en == 1 then [{
            type: "shadowsocks",
            tag: $tag_ss,
            server: $server_addr,
            server_port: $ss_port,
            method: "2022-blake3-aes-128-gcm",
            password: $ss_cred,
            tcp_keep_alive: "30s",
            tcp_keep_alive_interval: "15s",
            connect_timeout: "5s",
            domain_resolver: $node_resolver
          }] else [] end)
          +
          (if $anytls_en == 1 then [{
            type: "anytls",
            tag: $tag_anytls,
            server: $domain,
            server_port: $anytls_port,
            password: $anytls_pass,
            idle_session_check_interval: "20s",
            idle_session_timeout: "45s",
            min_idle_session: $anytls_min_idle,
            tcp_keep_alive: "30s",
            tcp_keep_alive_interval: "15s",
            connect_timeout: "5s",
            domain_resolver: $node_resolver,
            tls: {
              enabled: true,
              server_name: $domain,
              alpn: ["h2", "http/1.1"],
              utls: {
                enabled: true,
                fingerprint: "chrome"
              }
            }
          }] else [] end)
          +
          (if $tuic_en == 1 then [{
            type: "tuic",
            tag: $tag_tuic,
            server: $domain,
            server_port: $tuic_port,
            uuid: $uuid,
            password: $tuic_pass,
            congestion_control: "bbr",
            udp_relay_mode: "native",
            zero_rtt_handshake: true,
            heartbeat: "20s",
            connect_timeout: "5s",
            domain_resolver: $node_resolver,
            tls: {
              enabled: true,
              server_name: $domain,
              alpn: ["h3"]
            }
          }] else [] end)
          +
          (if $server_ipv6 != "" then (
            [{
              type: "vless",
              tag: $tag_vless_v6,
              server: $server_ipv6,
              server_port: $reality_port,
              uuid: $uuid,
              flow: "xtls-rprx-vision",
              tcp_keep_alive: "30s",
              tcp_keep_alive_interval: "15s",
              connect_timeout: "5s",
              tls: {
                enabled: true,
                server_name: $reality_dest,
                utls: {
                  enabled: true,
                  fingerprint: "chrome"
                },
                reality: {
                  enabled: true,
                  public_key: $pbk,
                  short_id: $sid
                }
              }
            }]
            +
            (if $hy2_en == 1 then [
              {
                type: "hysteria2",
                tag: $tag_hy2_v6,
                server: $server_ipv6,
                server_port: $hy2_port,
                password: $hy2_pass,
                connect_timeout: "5s",
                tls: {
                  enabled: true,
                  server_name: $domain,
                  alpn: ["h3"]
                }
              }
              | (if ($hy2_hop != "" and ($hy2_hop | test("^[0-9]+[:-][0-9]+$"))) then del(.server_port) | .server_ports = [($hy2_hop | sub("-"; ":"))] | .hop_interval = "30s" else . end)
              | (if ($hy2_down != "" and ($hy2_down | test("^[0-9]+$"))) then .up_mbps = ($hy2_down | tonumber) else . end)
              | (if ($hy2_up != "" and ($hy2_up | test("^[0-9]+$"))) then .down_mbps = ($hy2_up | tonumber) else . end)
              | (if ($hy2_sal == 1 and $hy2_sal_pass != "") then .obfs = {type: "salamander", password: $hy2_sal_pass} else . end)
            ] else [] end)
            +
            (if $ss_en == 1 then [{
              type: "shadowsocks",
              tag: $tag_ss_v6,
              server: $server_ipv6,
              server_port: $ss_port,
              method: "2022-blake3-aes-128-gcm",
              password: $ss_cred,
              tcp_keep_alive: "30s",
              tcp_keep_alive_interval: "15s",
              connect_timeout: "5s"
            }] else [] end)
            +
            (if $anytls_en == 1 then [{
              type: "anytls",
              tag: $tag_anytls_v6,
              server: $server_ipv6,
              server_port: $anytls_port,
              password: $anytls_pass,
              idle_session_check_interval: "20s",
              idle_session_timeout: "45s",
              min_idle_session: $anytls_min_idle,
              tcp_keep_alive: "30s",
              tcp_keep_alive_interval: "15s",
              connect_timeout: "5s",
              tls: {
                enabled: true,
                server_name: $domain,
                alpn: ["h2", "http/1.1"],
                utls: {
                  enabled: true,
                  fingerprint: "chrome"
                }
              }
            }] else [] end)
            +
            (if $tuic_en == 1 then [{
              type: "tuic",
              tag: $tag_tuic_v6,
              server: $server_ipv6,
              server_port: $tuic_port,
              uuid: $uuid,
              password: $tuic_pass,
              congestion_control: "bbr",
              udp_relay_mode: "native",
              zero_rtt_handshake: true,
              heartbeat: "20s",
              connect_timeout: "5s",
              tls: {
                enabled: true,
                server_name: $domain,
                alpn: ["h3"]
              }
            }] else [] end)
          ) else [] end)
          +
          [
            {
              type: "urltest",
              tag: "auto-tcp",
              outbounds: $v4_tcp_tags,
              url: "https://www.gstatic.com/generate_204",
              interval: "5m",
              tolerance: 150,
              idle_timeout: "20m",
              interrupt_exist_connections: false
            }
          ]
          +
          (if $has_udp then [{
            type: "urltest",
            tag: "auto-udp",
            outbounds: $v4_udp_tags,
            url: "https://www.gstatic.com/generate_204",
            interval: "5m",
            tolerance: 150,
            idle_timeout: "20m",
            interrupt_exist_connections: false
          }] else [] end)
          +
          [
            {
              type: "selector",
              tag: "ssh",
              outbounds: ([$tag_vless] + ($v4_tcp_tags | map(select(. != $tag_vless))) + ["auto-tcp", "direct"] + (if $server_ipv6 != "" then [$tag_vless_v6] else [] end)),
              default: $tag_vless
            },
            {
              type: "selector",
              tag: "media",
              outbounds: ((if $has_udp then ["auto-udp", "auto-tcp", "auto"] else ["auto-tcp", "auto"] end) + (if $server_ipv6 != "" then ["ipv6"] else [] end) + $node_tags),
              default: (if $has_udp then "auto-udp" else "auto-tcp" end)
            },
            {
              type: "selector",
              tag: "ai",
              outbounds: (["auto-tcp", "auto"] + (if $server_ipv6 != "" then ["ipv6"] else [] end) + $node_tags),
              default: "auto-tcp"
            }
          ]
          +
          (if $server_ipv6 != "" then [{
            type: "selector",
            tag: "ipv6",
            outbounds: $v6_node_tags,
            default: $tag_vless_v6
          }] else [] end)
          +
          [
            {
              type: "direct",
              tag: "direct",
              domain_resolver: $direct_resolver
            }
          ]
        ),
        route: {
          default_domain_resolver: $direct_resolver,
          default_http_client: "proxy-http",
          rule_set: (
            (if $adblock_en == 1 then [{
              tag: "geosite-category-ads-all",
              type: "remote",
              format: "binary",
              url: "https://raw.githubusercontent.com/SagerNet/sing-geosite/rule-set/geosite-category-ads-all.srs",
              update_interval: "24h"
            }] else [] end)
            + [
              {
                tag: "geosite-private",
                type: "remote",
                format: "binary",
                url: "https://raw.githubusercontent.com/SagerNet/sing-geosite/rule-set/geosite-private.srs",
                update_interval: "24h"
              },
              {
                tag: "geosite-cn",
                type: "remote",
                format: "binary",
                url: "https://raw.githubusercontent.com/SagerNet/sing-geosite/rule-set/geosite-cn.srs",
                update_interval: "24h"
              },
              {
                tag: "geosite-geolocation-!cn",
                type: "remote",
                format: "binary",
                url: "https://raw.githubusercontent.com/SagerNet/sing-geosite/rule-set/geosite-geolocation-!cn.srs",
                update_interval: "24h"
              },
              {
                tag: "geoip-cn",
                type: "remote",
                format: "binary",
                url: "https://raw.githubusercontent.com/SagerNet/sing-geoip/rule-set/geoip-cn.srs",
                update_interval: "24h"
              },
              {
                tag: "geosite-apple@cn",
                type: "remote",
                format: "binary",
                url: "https://raw.githubusercontent.com/SagerNet/sing-geosite/rule-set/geosite-apple@cn.srs",
                update_interval: "24h"
              },
              {
                tag: "geosite-icloud@cn",
                type: "remote",
                format: "binary",
                url: "https://raw.githubusercontent.com/SagerNet/sing-geosite/rule-set/geosite-icloud@cn.srs",
                update_interval: "24h"
              },
              {
                tag: "geosite-category-games@cn",
                type: "remote",
                format: "binary",
                url: "https://raw.githubusercontent.com/SagerNet/sing-geosite/rule-set/geosite-category-games@cn.srs",
                update_interval: "24h"
              },
              {
                tag: "geosite-openai",
                type: "remote",
                format: "binary",
                url: "https://raw.githubusercontent.com/SagerNet/sing-geosite/rule-set/geosite-openai.srs",
                update_interval: "24h"
              },
              {
                tag: "geosite-anthropic",
                type: "remote",
                format: "binary",
                url: "https://raw.githubusercontent.com/SagerNet/sing-geosite/rule-set/geosite-anthropic.srs",
                update_interval: "24h"
              },
              {
                tag: "geosite-google-gemini",
                type: "remote",
                format: "binary",
                url: "https://raw.githubusercontent.com/SagerNet/sing-geosite/rule-set/geosite-google-gemini.srs",
                update_interval: "24h"
              },
              {
                tag: "geosite-youtube",
                type: "remote",
                format: "binary",
                url: "https://raw.githubusercontent.com/SagerNet/sing-geosite/rule-set/geosite-youtube.srs",
                update_interval: "24h"
              },
              {
                tag: "geosite-netflix",
                type: "remote",
                format: "binary",
                url: "https://raw.githubusercontent.com/SagerNet/sing-geosite/rule-set/geosite-netflix.srs",
                update_interval: "24h"
              },
              {
                tag: "geosite-disney",
                type: "remote",
                format: "binary",
                url: "https://raw.githubusercontent.com/SagerNet/sing-geosite/rule-set/geosite-disney.srs",
                update_interval: "24h"
              },
              {
                tag: "geosite-tiktok",
                type: "remote",
                format: "binary",
                url: "https://raw.githubusercontent.com/SagerNet/sing-geosite/rule-set/geosite-tiktok.srs",
                update_interval: "24h"
              },
              {
                tag: "geosite-google",
                type: "remote",
                format: "binary",
                url: "https://raw.githubusercontent.com/SagerNet/sing-geosite/rule-set/geosite-google.srs",
                update_interval: "24h"
              },
              {
                tag: "geosite-github",
                type: "remote",
                format: "binary",
                url: "https://raw.githubusercontent.com/SagerNet/sing-geosite/rule-set/geosite-github.srs",
                update_interval: "24h"
              },
              {
                tag: "geosite-twitter",
                type: "remote",
                format: "binary",
                url: "https://raw.githubusercontent.com/SagerNet/sing-geosite/rule-set/geosite-twitter.srs",
                update_interval: "24h"
              },
              {
                tag: "geosite-instagram",
                type: "remote",
                format: "binary",
                url: "https://raw.githubusercontent.com/SagerNet/sing-geosite/rule-set/geosite-instagram.srs",
                update_interval: "24h"
              },
              {
                tag: "geosite-facebook",
                type: "remote",
                format: "binary",
                url: "https://raw.githubusercontent.com/SagerNet/sing-geosite/rule-set/geosite-facebook.srs",
                update_interval: "24h"
              },
              {
                tag: "geosite-reddit",
                type: "remote",
                format: "binary",
                url: "https://raw.githubusercontent.com/SagerNet/sing-geosite/rule-set/geosite-reddit.srs",
                update_interval: "24h"
              },
              {
                tag: "geosite-telegram",
                type: "remote",
                format: "binary",
                url: "https://raw.githubusercontent.com/SagerNet/sing-geosite/rule-set/geosite-telegram.srs",
                update_interval: "24h"
              },
              {
                tag: "geoip-telegram",
                type: "remote",
                format: "binary",
                url: "https://raw.githubusercontent.com/MetaCubeX/meta-rules-dat/sing/geo/geoip/telegram.srs",
                update_interval: "24h"
              }
            ]
          ),
          rules: (
            [
              {
                action: "sniff",
                timeout: "100ms"
              },
              {
                type: "logical",
                mode: "or",
                rules: [
                  {
                    protocol: "dns"
                  },
                  {
                    port: 53
                  }
                ],
                action: "hijack-dns"
              },
              {
                domain: [$domain],
                outbound: "direct"
              }
            ]
            + (if $adblock_en == 1 then [{
              rule_set: "geosite-category-ads-all",
              action: "reject"
            }] else [] end)
            + [
              {
                ip_is_private: true,
                outbound: "direct"
              },
              {
                rule_set: "geosite-private",
                outbound: "direct"
              },
              {
                protocol: "bittorrent",
                outbound: "direct"
              },
              {
                rule_set: ["geosite-cn", "geosite-apple@cn", "geosite-icloud@cn", "geosite-category-games@cn"],
                outbound: "direct"
              },
              {
                domain_suffix: $cn_suffixes,
                outbound: "direct"
              }
            ]
            + (if $block_quic == 1 then [{
              type: "logical",
              mode: "and",
              rules: [
                {
                  type: "logical",
                  mode: "or",
                  rules: [
                    {
                      domain_suffix: ($ai_suffixes + $media_suffixes)
                    },
                    {
                      rule_set: [
                        "geosite-openai",
                        "geosite-anthropic",
                        "geosite-google-gemini",
                        "geosite-youtube",
                        "geosite-netflix",
                        "geosite-disney",
                        "geosite-tiktok",
                        "geosite-google",
                        "geosite-github",
                        "geosite-twitter",
                        "geosite-instagram",
                        "geosite-facebook",
                        "geosite-reddit",
                        "geosite-telegram",
                        "geosite-geolocation-!cn"
                      ]
                    }
                  ]
                },
                {
                  type: "logical",
                  mode: "or",
                  rules: [
                    {
                      protocol: "quic"
                    },
                    {
                      network: "udp",
                      port: 443
                    }
                  ]
                }
              ],
              action: "reject"
            }] else [] end)
            + [
              {
                network: "tcp",
                port: $ssh_ports,
                outbound: "ssh"
              },
              {
                domain_suffix: $ai_suffixes,
                outbound: "ai"
              },
              {
                rule_set: ["geosite-openai", "geosite-anthropic", "geosite-google-gemini"],
                outbound: "ai"
              },
              {
                domain_suffix: $media_suffixes,
                outbound: "media"
              },
              {
                rule_set: ["geosite-youtube", "geosite-netflix", "geosite-disney", "geosite-tiktok"],
                outbound: "media"
              },
              {
                rule_set: [
                  "geosite-google",
                  "geosite-github",
                  "geosite-twitter",
                  "geosite-instagram",
                  "geosite-facebook",
                  "geosite-reddit",
                  "geosite-telegram"
                ],
                outbound: "proxy"
              },
              {
                rule_set: "geosite-geolocation-!cn",
                outbound: "proxy"
              },
              {
                rule_set: "geoip-telegram",
                outbound: "proxy"
              },
              {
                rule_set: "geoip-cn",
                outbound: "direct"
              }
            ]
          ),
          final: "proxy",
          auto_detect_interface: true
        },
        experimental: {
          cache_file: {
            enabled: true,
            store_dns: true
          },
          clash_api: {
            external_controller: "127.0.0.1:9090"
          }
        }
      }
      ' > "${cdir}/singbox.json"
    chmod 600 "${cdir}/singbox.json"

    # Build Clash / Mihomo (Clash Meta) YAML
    python3 - "${cdir}/clash.yaml" \
      "$server_addr" "$server_ipv6" "$SBX_DOMAIN" "$SBX_REALITY_DEST" "$pbk" "$sid" "$uuid" \
      "$hy2_pass" "$anytls_pass" "$tuic_pass" "${ss_server_psk}:${ss_psk}" \
      "$tag_vless" "$tag_hy2" "$tag_ss" "$tag_anytls" "$tag_tuic" \
      "$SBX_REALITY_PORT" "$SBX_HY2_PORT" "$SBX_SS_PORT" "$SBX_ANYTLS_PORT" "$SBX_TUIC_PORT" \
      "$hy2_enabled" "$ss_enabled" "$anytls_enabled" "$tuic_enabled" \
      "${SBX_HY2_SALAMANDER:-0}" "${SBX_HY2_SALAMANDER_PASS:-}" \
      "${SBX_HY2_UP_MBPS:-}" "${SBX_HY2_DOWN_MBPS:-}" "${SBX_HY2_HOP_PORTS:-}" \
      "${SBX_ANYTLS_MIN_IDLE:-2}" \
      "${SBX_ENABLE_ADBLOCK:-1}" "${SBX_BLOCK_QUIC:-1}" "$ssh_ports_json" << 'PYEOF'
import json, re, sys

(
    out_path, server_addr, server_ipv6, domain, reality_dest, pbk, sid, uuid,
    hy2_pass, anytls_pass, tuic_pass, ss_cred,
    tag_vless, tag_hy2, tag_ss, tag_anytls, tag_tuic,
    reality_port, hy2_port, ss_port, anytls_port, tuic_port,
    hy2_en, ss_en, anytls_en, tuic_en,
    hy2_sal, hy2_sal_pass, hy2_up, hy2_down, hy2_hop,
    anytls_min_idle,
    adblock_en, block_quic, ssh_ports_json
) = sys.argv[1:]
ssh_ports = json.loads(ssh_ports_json)

q = lambda s: json.dumps(str(s), ensure_ascii=False)

cn_suffixes = [
    "cn", "mzstatic.com", "cdn-apple.com", "aaplimg.com", "icloud-content.com",
    "windowsupdate.com", "update.microsoft.com", "delivery.mp.microsoft.com",
    "dl.delivery.mp.microsoft.com", "download.microsoft.com",
    "download.visualstudio.microsoft.com", "visualstudio.microsoft.com",
    "officecdn.microsoft.com.edgesuite.net",
    "baidupcs.com", "aliyundrive.com", "alipan.com", "quark.cn",
    "115.com", "xunlei.com", "steamcontent.com", "steamserver.net",
    "bilivideo.com", "bilivideo.cn", "acgvideo.com", "hdslb.com", "biliapi.net",
    "biliapi.com", "alicdn.com", "tbcdn.cn", "taobao.com", "tmall.com",
    "jd.com", "360buyimg.com", "qq.com", "qpic.cn", "qlogo.cn",
    "gtimg.cn", "gtimg.com", "myqcloud.com", "servicewechat.com", "tenpay.com",
    "bytedance.com", "byteimg.com", "bytednsdoc.com", "snssdk.com", "zijieapi.com",
    "douyin.com", "douyinvod.com", "douyincdn.com", "pstatp.com",
    "iqiyi.com", "iqiyipic.com", "71.am", "youku.com", "ykimg.com", "mgtv.com",
    "xiaohongshu.com", "xhscdn.com", "zhihu.com", "zhimg.com",
    "meituan.com", "meituan.net", "pinduoduo.com", "yangkeduo.com",
    "weibo.com", "sinaimg.cn", "csdn.net",
    "bdstatic.com", "baidu.com", "163.com", "126.net",
    "netease.com", "mi.com", "xiaomi.com", "oppo.com", "huawei.com",
]

ai_suffixes = [
    "cursor.com", "cursor.sh", "cursorapi.com",
    "perplexity.ai", "pplx.ai", "x.ai", "grok.com",
    "huggingface.co", "hf.co", "openrouter.ai", "groq.com", "poe.com",
    "githubcopilot.com", "copilot-proxy.githubusercontent.com",
    "oaistatic.com", "oaiusercontent.com", "claudeusercontent.com",
    "discord.com", "discordapp.com", "discord.gg", "discord.media", "cdn.discordapp.com",
]

media_suffixes = [
    "spotify.com", "scdn.co", "pscdn.co", "spoti.fi",
    "twitch.tv", "ttvnw.net", "jtvnw.net", "ext-twitch.tv",
]

proxies = []
v4_node_names = []
v6_node_names = []
v4_tcp_node_names = []
v4_udp_node_names = []

def add_nodes(is_v6=False):
    sfx = "-IPv6" if is_v6 else ""
    host_main = server_ipv6 if is_v6 else server_addr
    host_tls = server_ipv6 if is_v6 else domain
    ip_ver = "ipv6" if is_v6 else ("ipv4" if server_ipv6 else "")
    target_list = v6_node_names if is_v6 else v4_node_names

    def with_ipver(d):
        if ip_ver:
            d["ip-version"] = ip_ver
        return d

    n_vless = tag_vless + sfx
    target_list.append(n_vless)
    if not is_v6:
        v4_tcp_node_names.append(n_vless)
    proxies.append(with_ipver({
        "name": n_vless,
        "type": "vless",
        "server": host_main,
        "port": int(reality_port),
        "uuid": uuid,
        "network": "tcp",
        "tls": True,
        "udp": True,
        "flow": "xtls-rprx-vision",
        "servername": reality_dest,
        "reality-opts": {
            "public-key": pbk,
            "short-id": sid,
        },
        "client-fingerprint": "chrome",
    }))

    if hy2_en == "1":
        n_hy2 = tag_hy2 + sfx
        target_list.append(n_hy2)
        if not is_v6:
            v4_udp_node_names.append(n_hy2)
        p = with_ipver({
            "name": n_hy2,
            "type": "hysteria2",
            "server": host_tls,
            "port": int(hy2_port),
            "password": hy2_pass,
            "sni": domain,
            "alpn": ["h3"],
            "udp": True,
        })
        if re.match(r"^[0-9]+[:-][0-9]+$", hy2_hop):
            p["ports"] = hy2_hop.replace(":", "-")
        if hy2_down.isdigit():
            p["up"] = f"{hy2_down} Mbps"
        if hy2_up.isdigit():
            p["down"] = f"{hy2_up} Mbps"
        if hy2_sal == "1" and hy2_sal_pass:
            p["obfs"] = "salamander"
            p["obfs-password"] = hy2_sal_pass
        proxies.append(p)

    if ss_en == "1":
        n_ss = tag_ss + sfx
        target_list.append(n_ss)
        if not is_v6:
            v4_tcp_node_names.append(n_ss)
        proxies.append(with_ipver({
            "name": n_ss,
            "type": "ss",
            "server": host_main,
            "port": int(ss_port),
            "cipher": "2022-blake3-aes-128-gcm",
            "password": ss_cred,
            "udp": True,
        }))

    if anytls_en == "1":
        n_anytls = tag_anytls + sfx
        target_list.append(n_anytls)
        if not is_v6:
            v4_tcp_node_names.append(n_anytls)
        proxies.append(with_ipver({
            "name": n_anytls,
            "type": "anytls",
            "server": host_tls,
            "port": int(anytls_port),
            "password": anytls_pass,
            "sni": domain,
            "client-fingerprint": "chrome",
            "alpn": ["h2", "http/1.1"],
            "idle-session-check-interval": 20,
            "idle-session-timeout": 45,
            "min-idle-session": int(anytls_min_idle) if anytls_min_idle.isdigit() else 2,
            "udp": True,
        }))

    if tuic_en == "1":
        n_tuic = tag_tuic + sfx
        target_list.append(n_tuic)
        if not is_v6:
            v4_udp_node_names.append(n_tuic)
        proxies.append(with_ipver({
            "name": n_tuic,
            "type": "tuic",
            "server": host_tls,
            "port": int(tuic_port),
            "uuid": uuid,
            "password": tuic_pass,
            "sni": domain,
            "alpn": ["h3"],
            "congestion-controller": "bbr",
            "udp-relay-mode": "native",
            "heartbeat-interval": 20000,
            "request-timeout": 5000,
            "max-udp-relay-packet-size": 1380,
            "reduce-rtt": True,
            "fast-open": True,
            "udp": True,
        }))

add_nodes(False)
if server_ipv6:
    add_nodes(True)

node_names = v4_node_names + v6_node_names
fallback_order = list(v4_tcp_node_names) + [n for n in v4_node_names if n not in v4_tcp_node_names]
has_udp = len(v4_udp_node_names) > 0

lines = [
    "# Clash / Mihomo (Clash Meta) configuration",
    "mixed-port: 7890",
    "allow-lan: false",
    "mode: rule",
    "log-level: warning",
    f"ipv6: {'true' if server_ipv6 else 'false'}",
    "unified-delay: true",
    "tcp-concurrent: true",
    "disable-keep-alive: false",
    "keep-alive-idle: 30",
    "keep-alive-interval: 15",
    "global-client-fingerprint: chrome",
    "geodata-mode: true",
    "geo-auto-update: true",
    "geo-update-interval: 24",
    "geox-url:",
    '  geoip: "https://testingcf.jsdelivr.net/gh/MetaCubeX/meta-rules-dat@release/geoip.dat"',
    '  geosite: "https://testingcf.jsdelivr.net/gh/MetaCubeX/meta-rules-dat@release/geosite.dat"',
    '  mmdb: "https://testingcf.jsdelivr.net/gh/MetaCubeX/meta-rules-dat@release/country.mmdb"',
    '  asn: "https://testingcf.jsdelivr.net/gh/MetaCubeX/meta-rules-dat@release/GeoLite2-ASN.mmdb"',
    "",
    "profile:",
    "  store-selected: true",
    "  store-fake-ip: true",
    "",
    "tun:",
    "  enable: false",
    "  stack: mixed",
    "  auto-route: true",
    "  auto-detect-interface: true",
    "  mtu: 1400",
    "  inet6-address:",
    '    - "fdfe:dcba:9876::1/126"',
    "  dns-hijack:",
    '    - "any:53"',
    '    - "tcp://any:53"',
    "",
    "sniffer:",
    "  enable: true",
    "  parse-pure-ip: true",
    "  override-destination: true",
    "  sniff:",
    "    HTTP:",
    "      ports: [80, 8080-8880]",
    "      override-destination: true",
    "    TLS:",
    "      ports: [443, 8443]",
    "    QUIC:",
    "      ports: [443, 8443]",
    "  skip-domain:",
    '    - "Mijia Cloud"',
    '    - "+.push.apple.com"',
    '    - "+.wechat.com"',
    '    - "+.weixin.qq.com"',
    "",
    "dns:",
    "  enable: true",
    "  cache-algorithm: arc",
    "  ipv6: false",
    "  respect-rules: true",
    "  enhanced-mode: fake-ip",
    "  fake-ip-range: 198.18.0.1/16",
    "  fake-ip-filter:",
    '    - "*.lan"',
    '    - "*.local"',
    '    - "*.localdomain"',
    '    - "*.home.arpa"',
    '    - "*.arpa"',
    '    - "router.asus.com"',
    '    - "miwifi.com"',
    '    - "tplogin.cn"',
    '    - "falogin.cn"',
    '    - "tendawifi.com"',
    '    - "hiwifi.com"',
    '    - "console.gl-inet.com"',
    '    - "time.*.com"',
    '    - "time.*.gov"',
    '    - "time.*.edu.cn"',
    '    - "time.*.apple.com"',
    '    - "ntp.*.com"',
    '    - "*.ntp.org"',
    '    - "pool.ntp.org"',
    '    - "+.stun.*.*"',
    '    - "+.stun.*.*.*"',
    '    - "+.srv.nintendo.net"',
    '    - "+.stun.playstation.net"',
    '    - "xbox.*.microsoft.com"',
    '    - "+.xboxlive.com"',
    '    - "+.battlenet.com.cn"',
    '    - "localhost.ptlogin2.qq.com"',
    '    - "localhost.sec.qq.com"',
    '    - "+.weixin.qq.com"',
    '    - "+.wechat.com"',
    '    - "+.dingtalk.com"',
    '    - "+.feishu.cn"',
    '    - "+.larksuite.com"',
    '    - "+.tencentmeeting.com"',
    '    - "+.wemeet.tencent.com"',
    '    - "+.msftconnecttest.com"',
    '    - "+.msftncsi.com"',
    '    - "connectivitycheck.gstatic.com"',
    '    - "captive.apple.com"',
    '    - "geosite:private"',
    '    - "geosite:cn"',
    '    - "geosite:apple@cn"',
    '    - "geosite:icloud@cn"',
]
for sfx in cn_suffixes:
    lines.append(f'    - "+.{sfx}"')

lines.extend([
    "  default-nameserver:",
    "    - 223.5.5.5",
    "    - 119.29.29.29",
    "  proxy-server-nameserver:",
    "    - https://223.5.5.5/dns-query",
    "    - https://1.12.12.12/dns-query",
    "  direct-nameserver:",
    "    - system",
    "    - https://223.5.5.5/dns-query",
    "    - https://1.12.12.12/dns-query",
    "  nameserver-policy:",
    f"    {q(domain)}:",
    "      - https://223.5.5.5/dns-query",
    "      - https://1.12.12.12/dns-query",
    '    "geosite:private": system',
    '    "geosite:cn,apple@cn,icloud@cn,category-games@cn":',
    "      - https://223.5.5.5/dns-query",
    "      - https://1.12.12.12/dns-query",
])
for sfx in cn_suffixes:
    lines.append(f'    "+.{sfx}":')
    lines.append("      - https://223.5.5.5/dns-query")
    lines.append("      - https://1.12.12.12/dns-query")

lines.extend([
    "  nameserver:",
    "    - https://1.1.1.1/dns-query#Proxy",
    "    - https://8.8.8.8/dns-query#Proxy",
    "",
    "proxies:",
])

for p in proxies:
    lines.append(f"  - {json.dumps(p, ensure_ascii=False)}")

lines.extend([
    "",
    "proxy-groups:",
    "  - name: Proxy",
    "    type: select",
    "    proxies:",
    "      - Auto-TCP",
    "      - Fallback",
    "      - Auto",
])
if has_udp:
    lines.append("      - Auto-UDP")
if server_ipv6:
    lines.append("      - IPv6")
for n in node_names:
    lines.append(f"      - {q(n)}")

lines.extend([
    "  - name: Fallback",
    "    type: fallback",
    "    url: https://www.gstatic.com/generate_204",
    "    interval: 300",
    "    max-failed-times: 2",
    "    timeout: 5000",
    "    lazy: true",
    "    proxies:",
])
for n in fallback_order:
    lines.append(f"      - {q(n)}")

lines.extend([
    "  - name: Auto",
    "    type: url-test",
    "    url: https://www.gstatic.com/generate_204",
    "    interval: 300",
    "    tolerance: 150",
    "    max-failed-times: 2",
    "    timeout: 5000",
    "    lazy: true",
    "    proxies:",
])
for n in v4_node_names:
    lines.append(f"      - {q(n)}")

lines.extend([
    "  - name: Auto-TCP",
    "    type: url-test",
    "    url: https://www.gstatic.com/generate_204",
    "    interval: 300",
    "    tolerance: 150",
    "    max-failed-times: 2",
    "    timeout: 5000",
    "    lazy: true",
    "    proxies:",
])
for n in v4_tcp_node_names:
    lines.append(f"      - {q(n)}")

if has_udp:
    lines.extend([
        "  - name: Auto-UDP",
        "    type: url-test",
        "    url: https://www.gstatic.com/generate_204",
        "    interval: 300",
        "    tolerance: 150",
        "    max-failed-times: 2",
        "    timeout: 5000",
        "    lazy: true",
        "    proxies:",
    ])
    for n in v4_udp_node_names:
        lines.append(f"      - {q(n)}")

ssh_proxies = [tag_vless] + [n for n in v4_tcp_node_names if n != tag_vless] + ["Auto-TCP", "DIRECT"]
if server_ipv6:
    ssh_proxies.append(tag_vless + "-IPv6")
lines.extend([
    "  - name: SSH",
    "    type: select",
    "    proxies:",
])
for n in ssh_proxies:
    lines.append(f"      - {q(n)}" if n not in ("Auto-TCP", "DIRECT") else f"      - {n}")

lines.extend([
    "  - name: Media",
    "    type: select",
    "    proxies:",
])
if has_udp:
    lines.append("      - Auto-UDP")
lines.extend([
    "      - Auto-TCP",
    "      - Auto",
    "      - Fallback",
    "      - Proxy",
])
if server_ipv6:
    lines.append("      - IPv6")
for n in node_names:
    lines.append(f"      - {q(n)}")

lines.extend([
    "  - name: AI",
    "    type: select",
    "    proxies:",
    "      - Auto-TCP",
    "      - Fallback",
    "      - Proxy",
])
if server_ipv6:
    lines.append("      - IPv6")
for n in node_names:
    lines.append(f"      - {q(n)}")

if server_ipv6:
    lines.extend([
        "  - name: IPv6",
        "    type: select",
        "    proxies:",
    ])
    for n in v6_node_names:
        lines.append(f"      - {q(n)}")

lines.extend([
    "",
    "rules:",
    f"  - DOMAIN,{domain},DIRECT",
])
if adblock_en == "1":
    lines.append("  - GEOSITE,category-ads-all,REJECT")

lines.extend([
    "  - IP-CIDR,127.0.0.0/8,DIRECT,no-resolve",
    "  - IP-CIDR,10.0.0.0/8,DIRECT,no-resolve",
    "  - IP-CIDR,172.16.0.0/12,DIRECT,no-resolve",
    "  - IP-CIDR,192.168.0.0/16,DIRECT,no-resolve",
    "  - IP-CIDR6,fc00::/7,DIRECT,no-resolve",
    "  - IP-CIDR6,fe80::/10,DIRECT,no-resolve",
    "  - GEOSITE,private,DIRECT",
    "  - GEOSITE,category-public-tracker,DIRECT",
    "  - GEOSITE,cn,DIRECT",
    "  - GEOSITE,apple@cn,DIRECT",
    "  - GEOSITE,icloud@cn,DIRECT",
    "  - GEOSITE,category-games@cn,DIRECT",
])
for sfx in cn_suffixes:
    lines.append(f"  - DOMAIN-SUFFIX,{sfx},DIRECT")

if block_quic == "1":
    lines.append("  - AND,((NETWORK,UDP),(DST-PORT,443),(NOT,((GEOSITE,cn)))),REJECT")

for p in ssh_ports:
    lines.append(f"  - AND,((NETWORK,TCP),(DST-PORT,{p})),SSH")

for sfx in ai_suffixes:
    lines.append(f"  - DOMAIN-SUFFIX,{sfx},AI")
lines.extend([
    "  - GEOSITE,openai,AI",
    "  - GEOSITE,anthropic,AI",
    "  - GEOSITE,google-gemini,AI",
])
for sfx in media_suffixes:
    lines.append(f"  - DOMAIN-SUFFIX,{sfx},Media")
lines.extend([
    "  - GEOSITE,youtube,Media",
    "  - GEOSITE,netflix,Media",
    "  - GEOSITE,disney,Media",
    "  - GEOSITE,tiktok,Media",
    "  - GEOSITE,google,Proxy",
    "  - GEOSITE,github,Proxy",
    "  - GEOSITE,twitter,Proxy",
    "  - GEOSITE,instagram,Proxy",
    "  - GEOSITE,facebook,Proxy",
    "  - GEOSITE,reddit,Proxy",
    "  - GEOSITE,telegram,Proxy",
    "  - GEOSITE,geolocation-!cn,Proxy",
    "  - GEOIP,TELEGRAM,Proxy,no-resolve",
    "  - GEOIP,CN,DIRECT",
    "  - MATCH,Proxy",
    "",
])

with open(out_path, "w", encoding="utf-8") as f:
    f.write("\n".join(lines))
PYEOF
    chmod 600 "${cdir}/clash.yaml"

    # Build Shadowrocket managed routing & DNS configuration (for universal subscription users)
    cat > "${cdir}/shadowrocket.conf" <<SREOF
# Shadowrocket managed routing & DNS configuration (generated by sing-box-deployment)
[General]
bypass-system = true
skip-proxy = 192.168.0.0/16, 10.0.0.0/8, 172.16.0.0/12, 127.0.0.1, localhost, *.local
tun-excluded-routes = 10.0.0.0/8, 100.64.0.0/10, 127.0.0.0/8, 169.254.0.0/16, 172.16.0.0/12, 192.168.0.0/16, 224.0.0.0/4, 255.255.255.255/32
dns-server = https://223.5.5.5/dns-query, https://1.12.12.12/dns-query
fallback-dns-server = https://1.1.1.1/dns-query, https://8.8.8.8/dns-query
ipv6 = false
prefer-ipv6 = false
private-ip-answer = true
dns-direct-system = false
icmp-auto-reply = true
always-reject-url-rewrite = false

[Rule]
DOMAIN,${SBX_DOMAIN},DIRECT
SREOF
    if [[ "${SBX_ENABLE_ADBLOCK:-1}" == "1" ]]; then
      cat >> "${cdir}/shadowrocket.conf" <<'SREOF'
RULE-SET,https://testingcf.jsdelivr.net/gh/blackmatrix7/ios_rule_script@master/rule/Shadowrocket/Advertising/Advertising.list,REJECT
SREOF
    fi
    cat >> "${cdir}/shadowrocket.conf" <<'SREOF'
IP-CIDR,127.0.0.0/8,DIRECT,no-resolve
IP-CIDR,10.0.0.0/8,DIRECT,no-resolve
IP-CIDR,172.16.0.0/12,DIRECT,no-resolve
IP-CIDR,192.168.0.0/16,DIRECT,no-resolve
IP-CIDR,100.64.0.0/10,DIRECT,no-resolve
IP-CIDR6,fc00::/7,DIRECT,no-resolve
IP-CIDR6,fe80::/10,DIRECT,no-resolve
DOMAIN-SUFFIX,local,DIRECT
DOMAIN-SUFFIX,lan,DIRECT
DOMAIN-SUFFIX,cn,DIRECT
DOMAIN-SUFFIX,mzstatic.com,DIRECT
DOMAIN-SUFFIX,cdn-apple.com,DIRECT
DOMAIN-SUFFIX,aaplimg.com,DIRECT
DOMAIN-SUFFIX,icloud-content.com,DIRECT
DOMAIN-SUFFIX,windowsupdate.com,DIRECT
DOMAIN-SUFFIX,update.microsoft.com,DIRECT
DOMAIN-SUFFIX,delivery.mp.microsoft.com,DIRECT
DOMAIN-SUFFIX,dl.delivery.mp.microsoft.com,DIRECT
DOMAIN-SUFFIX,download.microsoft.com,DIRECT
DOMAIN-SUFFIX,download.visualstudio.microsoft.com,DIRECT
DOMAIN-SUFFIX,visualstudio.microsoft.com,DIRECT
DOMAIN-SUFFIX,officecdn.microsoft.com.edgesuite.net,DIRECT
RULE-SET,https://testingcf.jsdelivr.net/gh/blackmatrix7/ios_rule_script@master/rule/Shadowrocket/ChinaMax/ChinaMax_Domain.list,DIRECT
DOMAIN-SUFFIX,baidupcs.com,DIRECT
DOMAIN-SUFFIX,aliyundrive.com,DIRECT
DOMAIN-SUFFIX,alipan.com,DIRECT
DOMAIN-SUFFIX,quark.cn,DIRECT
DOMAIN-SUFFIX,115.com,DIRECT
DOMAIN-SUFFIX,xunlei.com,DIRECT
DOMAIN-SUFFIX,steamcontent.com,DIRECT
DOMAIN-SUFFIX,steamserver.net,DIRECT
DOMAIN-SUFFIX,bilivideo.com,DIRECT
DOMAIN-SUFFIX,bilivideo.cn,DIRECT
DOMAIN-SUFFIX,acgvideo.com,DIRECT
DOMAIN-SUFFIX,hdslb.com,DIRECT
DOMAIN-SUFFIX,biliapi.net,DIRECT
DOMAIN-SUFFIX,biliapi.com,DIRECT
DOMAIN-SUFFIX,alicdn.com,DIRECT
DOMAIN-SUFFIX,tbcdn.cn,DIRECT
DOMAIN-SUFFIX,taobao.com,DIRECT
DOMAIN-SUFFIX,tmall.com,DIRECT
DOMAIN-SUFFIX,jd.com,DIRECT
DOMAIN-SUFFIX,360buyimg.com,DIRECT
DOMAIN-SUFFIX,qq.com,DIRECT
DOMAIN-SUFFIX,qpic.cn,DIRECT
DOMAIN-SUFFIX,qlogo.cn,DIRECT
DOMAIN-SUFFIX,gtimg.cn,DIRECT
DOMAIN-SUFFIX,gtimg.com,DIRECT
DOMAIN-SUFFIX,myqcloud.com,DIRECT
DOMAIN-SUFFIX,servicewechat.com,DIRECT
DOMAIN-SUFFIX,tenpay.com,DIRECT
DOMAIN-SUFFIX,bytedance.com,DIRECT
DOMAIN-SUFFIX,byteimg.com,DIRECT
DOMAIN-SUFFIX,bytednsdoc.com,DIRECT
DOMAIN-SUFFIX,snssdk.com,DIRECT
DOMAIN-SUFFIX,zijieapi.com,DIRECT
DOMAIN-SUFFIX,douyin.com,DIRECT
DOMAIN-SUFFIX,douyinvod.com,DIRECT
DOMAIN-SUFFIX,douyincdn.com,DIRECT
DOMAIN-SUFFIX,pstatp.com,DIRECT
DOMAIN-SUFFIX,iqiyi.com,DIRECT
DOMAIN-SUFFIX,iqiyipic.com,DIRECT
DOMAIN-SUFFIX,71.am,DIRECT
DOMAIN-SUFFIX,youku.com,DIRECT
DOMAIN-SUFFIX,ykimg.com,DIRECT
DOMAIN-SUFFIX,mgtv.com,DIRECT
DOMAIN-SUFFIX,xiaohongshu.com,DIRECT
DOMAIN-SUFFIX,xhscdn.com,DIRECT
DOMAIN-SUFFIX,zhihu.com,DIRECT
DOMAIN-SUFFIX,zhimg.com,DIRECT
DOMAIN-SUFFIX,meituan.com,DIRECT
DOMAIN-SUFFIX,meituan.net,DIRECT
DOMAIN-SUFFIX,pinduoduo.com,DIRECT
DOMAIN-SUFFIX,yangkeduo.com,DIRECT
DOMAIN-SUFFIX,weibo.com,DIRECT
DOMAIN-SUFFIX,sinaimg.cn,DIRECT
DOMAIN-SUFFIX,csdn.net,DIRECT
DOMAIN-SUFFIX,bdstatic.com,DIRECT
DOMAIN-SUFFIX,baidu.com,DIRECT
DOMAIN-SUFFIX,163.com,DIRECT
DOMAIN-SUFFIX,126.net,DIRECT
DOMAIN-SUFFIX,netease.com,DIRECT
DOMAIN-SUFFIX,mi.com,DIRECT
DOMAIN-SUFFIX,xiaomi.com,DIRECT
DOMAIN-SUFFIX,oppo.com,DIRECT
DOMAIN-SUFFIX,huawei.com,DIRECT
DOMAIN-SUFFIX,openai.com,PROXY
DOMAIN-SUFFIX,chatgpt.com,PROXY
DOMAIN-SUFFIX,anthropic.com,PROXY
DOMAIN-SUFFIX,claude.ai,PROXY
DOMAIN-SUFFIX,cursor.com,PROXY
DOMAIN-SUFFIX,cursor.sh,PROXY
DOMAIN-SUFFIX,cursorapi.com,PROXY
DOMAIN-SUFFIX,perplexity.ai,PROXY
DOMAIN-SUFFIX,pplx.ai,PROXY
DOMAIN-SUFFIX,x.ai,PROXY
DOMAIN-SUFFIX,grok.com,PROXY
DOMAIN-SUFFIX,huggingface.co,PROXY
DOMAIN-SUFFIX,hf.co,PROXY
DOMAIN-SUFFIX,openrouter.ai,PROXY
DOMAIN-SUFFIX,groq.com,PROXY
DOMAIN-SUFFIX,poe.com,PROXY
DOMAIN-SUFFIX,githubcopilot.com,PROXY
DOMAIN-SUFFIX,discord.com,PROXY
DOMAIN-SUFFIX,discordapp.com,PROXY
DOMAIN-SUFFIX,discord.gg,PROXY
DOMAIN-SUFFIX,gemini.google.com,PROXY
DOMAIN-SUFFIX,googleapis.com,PROXY
DOMAIN-SUFFIX,google.com,PROXY
DOMAIN-SUFFIX,youtube.com,PROXY
DOMAIN-SUFFIX,googlevideo.com,PROXY
DOMAIN-SUFFIX,ytimg.com,PROXY
DOMAIN-SUFFIX,spotify.com,PROXY
DOMAIN-SUFFIX,scdn.co,PROXY
DOMAIN-SUFFIX,twitch.tv,PROXY
DOMAIN-SUFFIX,ttvnw.net,PROXY
DOMAIN-SUFFIX,github.com,PROXY
DOMAIN-SUFFIX,githubusercontent.com,PROXY
DOMAIN-SUFFIX,x.com,PROXY
DOMAIN-SUFFIX,twitter.com,PROXY
DOMAIN-SUFFIX,twimg.com,PROXY
DOMAIN-SUFFIX,instagram.com,PROXY
DOMAIN-SUFFIX,facebook.com,PROXY
DOMAIN-SUFFIX,reddit.com,PROXY
DOMAIN-SUFFIX,netflix.com,PROXY
DOMAIN-SUFFIX,nflxvideo.net,PROXY
DOMAIN-SUFFIX,tiktok.com,PROXY
DOMAIN-SUFFIX,t.me,PROXY
DOMAIN-SUFFIX,telegram.org,PROXY
RULE-SET,https://testingcf.jsdelivr.net/gh/blackmatrix7/ios_rule_script@master/rule/Shadowrocket/ChinaIPs/ChinaIPs.list,DIRECT
GEOIP,CN,DIRECT
FINAL,PROXY
SREOF
    chmod 600 "${cdir}/shadowrocket.conf"

    if [[ "$sub_enabled" == "1" && -n "$sub_token" ]]; then
      local tdir="${sub_dir}/${sub_token}"
      mkdir -p "$tdir"
      base64 -w 0 "${cdir}/links.txt" > "${tdir}/base64.txt"
      cp "${cdir}/singbox.json" "${tdir}/singbox.json"
      cp "${cdir}/clash.yaml" "${tdir}/clash.yaml"
      cp "${cdir}/shadowrocket.conf" "${tdir}/shadowrocket.conf"
      if id "$SBX_SYSTEM_USER" >/dev/null 2>&1; then
        chown -R root:"$SBX_SYSTEM_USER" "$tdir" 2>/dev/null || true
      fi
      chmod 750 "$tdir"
      chmod 640 "${tdir}/base64.txt" "${tdir}/singbox.json" "${tdir}/clash.yaml" "${tdir}/shadowrocket.conf"

      {
        echo "# Contains connection credentials - DO NOT SHARE PUBLICLY"
        echo "BASE64_SUB=https://${SBX_DOMAIN}:${SBX_SUB_PORT}/sub/${sub_token}"
        echo "SINGBOX_SUB=https://${SBX_DOMAIN}:${SBX_SUB_PORT}/sub/${sub_token}/singbox"
        echo "CLASH_SUB=https://${SBX_DOMAIN}:${SBX_SUB_PORT}/sub/${sub_token}/clash"
        echo "SHADOWROCKET_CONF=https://${SBX_DOMAIN}:${SBX_SUB_PORT}/sub/${sub_token}/shadowrocket.conf"
      } > "${cdir}/subscription.txt"
      chmod 600 "${cdir}/subscription.txt"
    fi
  done
}
