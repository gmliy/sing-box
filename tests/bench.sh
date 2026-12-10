#!/usr/bin/env bash
# Diagnostic & benchmark script (read-only; makes NO sysctl/firewall changes)

set -Eeuo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=lib/common.sh
source "${ROOT_DIR}/lib/common.sh"

sbx_load_env

if (( $# > 0 )); then
  CANDIDATES=("$@")
else
  CANDIDATES=(www.microsoft.com www.apple.com cdn.cloudflare.net)
fi

echo "=== 1. Current Kernel Network Parameters ==="
sysctl net.ipv4.tcp_congestion_control net.core.default_qdisc net.ipv4.tcp_fastopen net.ipv4.tcp_mtu_probing net.ipv4.tcp_slow_start_after_idle net.core.rmem_max net.core.wmem_max net.ipv4.tcp_rmem net.ipv4.tcp_wmem 2>/dev/null || true

echo "=== 2. REALITY Masquerade Target TLS1.3 + h2 + Latency Check ==="
for host in "${CANDIDATES[@]}"; do
  tls_info="$(echo | timeout 5 openssl s_client -connect "${host}:443" -servername "$host" -tls1_3 -alpn h2 2>/dev/null | grep -E 'Protocol|ALPN protocol' | tr '\n' ' ' || true)"
  rtt="$(ping -c 3 -W 2 "$host" 2>/dev/null | awk -F'/' 'END{if(NF>=5) print $5" ms"; else print "N/A"}')"
  loss="$(ping -c 3 -W 2 "$host" 2>/dev/null | grep -oE '[0-9]+% packet loss' || echo "N/A")"
  echo "Target=$host | RTT=$rtt | Loss=$loss | TLS=${tls_info:-FAIL}"
done

echo "=== 3. Local Protocol Listening Summary ==="
if command -v ss >/dev/null 2>&1; then
  ss -tulnp 2>/dev/null | grep -E ":(${SBX_REALITY_PORT}|${SBX_HY2_PORT}|${SBX_SS_PORT}|${SBX_SOCKS_PORT}|${SBX_SUB_PORT}|${SBX_ANYTLS_PORT}|${SBX_TUIC_PORT})\b" || echo "No matching sockets listening."
fi
