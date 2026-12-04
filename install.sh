#!/usr/bin/env bash
# FsTunnel installer 1.1.56; pinned core 5.4.1 + DaggerConnect v5.0.0 transports + IP Spoof
BUNDLE_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)" || exit 1
OFFLINE_SHA256="e70f4c1612e936108bdb17f0d8515342699242cc977b9037ba4a442f0af477fa"
[[ "$(uname -s)" == "Linux" && "$(uname -m)" == "x86_64" ]] || { echo "Linux amd64 is required." >&2; exit 1; }
command -v sha256sum >/dev/null 2>&1 || { echo "sha256sum is required." >&2; exit 1; }
set -o pipefail

SCRIPT_VERSION="1.1.56"
INSTALL_DIR="/root/fstunnel"          # core + app + legacy compatibility files
TUNNEL_DATA_DIR="/etc/fstunnel/tunnels"
TUNNEL_LOG_DIR="/var/log/fstunnel/tunnels"
BIN_PATH="/root/fstunnel/fstunnel" # the core binary
SERVICE_DIR="/etc/systemd/system"
# EZTunnel (github.com/B3hnamR/EZTunnel, AGPL-3.0) is a separate open-source engine,
# kept in its own directory with its own binary and services. Upstream attribution
# remains documented; the interactive FsTunnel UI uses consistent FsTunnel branding.
EZT_DIR="/root/fstunnel/engines/eztunnel"
EZT_BIN="${EZT_DIR}/bin/eztunnel"
EZT_VERSION="v0.12.0"
EZT_ASSET="eztunnel-linux-x86_64.tar.gz"
EZT_CONF_DIR="${EZT_DIR}/configs"
EZT_LOG_DIR="${EZT_DIR}/logs"
DOMAIN="${DOMAIN:-pg.pengucloud.net}"
DOMAIN_MIRROR="${DOMAIN_MIRROR:-pg-ir.pengucloud.net}"
DOMAIN_OLD="validate.pengucloud.net"
DOMAIN_MIRROR_OLD="validate-ir.pengucloud.net"
DL_PORT="${DL_PORT:-2096}"
SELF_URL="https://${DOMAIN}:${DL_PORT}/install.sh"
SELF_URL_MIR="https://${DOMAIN_MIRROR}:${DL_PORT}/install.sh"
# Core file per CPU: x86_64 keeps the plain name, arm64 servers get the -arm64 file.
case "$(uname -m)" in
  x86_64|amd64) CORE_SUF="" ;;
  aarch64|arm64) CORE_SUF="-arm64" ;;
  *) CORE_SUF="unsupported" ;;
esac
CORE_URL="${CORE_URL:-https://${DOMAIN}:${DL_PORT}/fstunnel${CORE_SUF}}"
CORE_URL_MIR="https://${DOMAIN_MIRROR}:${DL_PORT}/fstunnel${CORE_SUF}"

if [[ -t 1 ]]; then
  R=$'\e[31m'; G=$'\e[32m'; Y=$'\e[33m'; B=$'\e[36m'; M=$'\e[35m'; W=$'\e[1;37m'; D=$'\e[2m'; N=$'\e[0m'
else R=""; G=""; Y=""; B=""; M=""; W=""; D=""; N=""; fi
ok(){ echo "  ${G}✔${N} $*"; }
warn(){ echo "  ${Y}▲${N} $*"; }
err(){ echo "  ${R}✖${N} $*" >&2; }
hr(){ printf "  ${D}"; printf "─%.0s" $(seq 1 46); printf "${N}
"; }
pause(){ read -rp "  ${D}↵ press enter to continue${N}" _; }
ask(){ local p="$1" d="${2:-}" a; if [[ -n "$d" ]]; then read -rp "  ${B}›${N} ${p} [${d}]: " a; echo "${a:-$d}"; else read -rp "  ${B}›${N} ${p}: " a; echo "$a"; fi; }

ask_req(){ local p="$1" a; while :; do read -rp "  ${B}›${N} ${p}: " a; if [[ -n "${a// }" ]]; then echo "$a"; return; fi; echo "${R}[x]${N} required — enter a value" >&2; done; }
strip_block(){ local f="$1" tmp; tmp="$(mktemp)"; awk -v sec="[$2]" 'BEGIN{skip=0} $0==sec{skip=1;next} skip==1&&/^\[/{skip=0} skip==0{print}' "$f" > "$tmp" && mv "$tmp" "$f"; }
_ipl_block(){ awk '/^\[xui_iplimit\]/{f=1;next} f&&/^\[/{f=0} f{print}' "$1" 2>/dev/null; }
_ipl_enabled(){ _ipl_block "$1" | grep -q 'enabled *= *true'; }
_ipl_field(){ _ipl_block "$1" | sed -n "s/^ *$2 *= *\"\{0,1\}\([^\"]*\)\"\{0,1\} *\$/\1/p" | head -1; }
# [transport] type for a config ("" if unset).
_tr_type(){ sed -n 's/^ *type *= *"\{0,1\}\([A-Za-z0-9_]*\)"\{0,1\}.*/\1/p' "$1" 2>/dev/null | head -1; }
# true when the config is a no-tun L4 forward (tcpfwd and its wrapped tls/ws/wss/xhttp[s]
# variants): its ban sync rides in-band, with no tun device and no public port.
_is_l4(){ case "$(_tr_type "$1")" in tcpfwd|tcpmux|tls|ws|wss|xhttp|xhttps) return 0;; *) return 1;; esac; }
# the peer's IP as the config knows it: ipx dst_ip, else transport remote (port stripped).
_peer_ip(){ sed -n -e 's/^ *dst_ip *= *"\([^"]*\)".*/\1/p' -e 's/^ *remote *= *"\([^"]*\)".*/\1/p' "$1" 2>/dev/null | head -1 | sed 's/:[0-9]*$//'; }

ask_yn(){
  local p="$1" d="${2:-}" a
  while true; do
    a="$(ask "$p" "$d")"
    case "${a,,}" in
      y|yes) echo "y"; return 0;;
      n|no)  echo "n"; return 0;;
      *) err "invalid answer '${a}' — please enter y or n";;
    esac
  done
}

# Additional, independently managed multiplex transports (GOST, installed on demand).
[[ -f "${BUNDLE_DIR}/gost_mux.sh" && -f "${BUNDLE_DIR}/gost_config.py" ]] || { echo "FsMux support files are missing from this package." >&2; exit 1; }
source "${BUNDLE_DIR}/gost_mux.sh"
[[ -f "${BUNDLE_DIR}/engines/ipspoof/ipspoof.sh" && -f "${BUNDLE_DIR}/engines/ipspoof/probe.py" && -f "${BUNDLE_DIR}/engines/ipspoof/sharelink.py" ]] || { echo "IP Spoof support files are missing from this package." >&2; exit 1; }
source "${BUNDLE_DIR}/engines/ipspoof/ipspoof.sh"

WIZ_VAL=""; WIZ_BACK=0
wask(){   # $1 prompt  $2 default
  local p="$1" d="${2:-}" a
  if [[ -n "$d" ]]; then read -rp "  ${B}›${N} ${p} ${D}(b = back)${N} [${d}]: " a; a="${a:-$d}"
  else read -rp "  ${B}›${N} ${p} ${D}(b = back)${N}: " a; fi
  case "$a" in b|B|back|BACK) WIZ_BACK=1; WIZ_VAL=""; return 0;; esac
  WIZ_BACK=0; WIZ_VAL="$a"
}
wask_req(){   # $1 prompt (required; blank re-asks)
  local p="$1" a
  while :; do
    read -rp "  ${B}›${N} ${p} ${D}(b = back)${N}: " a
    case "$a" in b|B|back|BACK) WIZ_BACK=1; WIZ_VAL=""; return 0;; esac
    if [[ -n "${a// }" ]]; then WIZ_BACK=0; WIZ_VAL="$a"; return 0; fi
    echo "${R}[x]${N} required — enter a value (or b to go back)" >&2
  done
}
wyn(){   # $1 prompt  $2 default  -> WIZ_VAL = y|n
  local p="$1" d="${2:-}" a
  while :; do
    if [[ -n "$d" ]]; then read -rp "  ${B}›${N} ${p} ${D}(b = back)${N} [${d}]: " a; a="${a:-$d}"
    else read -rp "  ${B}›${N} ${p} ${D}(b = back)${N}: " a; fi
    case "$a" in y|Y|yes) WIZ_BACK=0; WIZ_VAL="y"; return 0;; n|N|no) WIZ_BACK=0; WIZ_VAL="n"; return 0;; b|B|back|BACK) WIZ_BACK=1; WIZ_VAL=""; return 0;; *) err "please enter y / n / b";; esac
  done
}

effective_memory_mb(){
  local total_kb total_bytes limit_bytes cgpath controller limit_file
  total_kb="$(awk '/^MemTotal:/ {print $2}' /proc/meminfo 2>/dev/null)"
  [[ "$total_kb" =~ ^[0-9]+$ ]] || total_kb=$((512*1024))
  total_bytes=$((total_kb * 1024))
  while IFS=: read -r _ controller cgpath; do
    if [[ -z "$controller" ]]; then
      limit_file="/sys/fs/cgroup${cgpath}/memory.max"
    elif [[ ",$controller," == *,memory,* ]]; then
      limit_file="/sys/fs/cgroup/memory${cgpath}/memory.limit_in_bytes"
    else
      continue
    fi
    if [[ -r "$limit_file" ]]; then
      read -r limit_bytes < "$limit_file"
      if [[ "$limit_bytes" =~ ^[0-9]+$ ]] && (( limit_bytes > 0 && limit_bytes < total_bytes )); then
        total_bytes="$limit_bytes"
      fi
    fi
  done < /proc/self/cgroup
  echo $((total_bytes / 1024 / 1024))
}

detect_cpu_mem(){
  local cpus mem_mb
  cpus="$(nproc 2>/dev/null || getconf _NPROCESSORS_ONLN 2>/dev/null || echo 1)"
  [[ "$cpus" =~ ^[0-9]+$ && "$cpus" -ge 1 ]] || cpus=1
  mem_mb="$(effective_memory_mb)"
  [[ "$mem_mb" =~ ^[0-9]+$ && "$mem_mb" -ge 1 ]] || mem_mb=512
  echo "$cpus $mem_mb"
}

need_root(){ [[ $EUID -eq 0 ]] || { err "run as root (sudo)"; exit 1; }; }

olddom(){ local u="${1//$DOMAIN_MIRROR/$DOMAIN_MIRROR_OLD}"; echo "${u//$DOMAIN/$DOMAIN_OLD}"; }
fetch2(){
  curl -fsSL --connect-timeout 2 "$1" -o "$3" 2>/dev/null && return 0
  curl -fsSL --connect-timeout 6 "$2" -o "$3" 2>/dev/null && return 0
  curl -fsSL --connect-timeout 6 "$(olddom "$2")" -o "$3" 2>/dev/null && return 0
  curl -fsSL --connect-timeout 6 "$(olddom "$1")" -o "$3"
}

VERSION_URL="https://${DOMAIN}:${DL_PORT}/version"
VERSION_URL_MIR="https://${DOMAIN_MIRROR}:${DL_PORT}/version"
WHOAMI_URL="https://${DOMAIN}:${DL_PORT}/whoami"
WHOAMI_URL_MIR="https://${DOMAIN_MIRROR}:${DL_PORT}/whoami"
SYS_IP=""; SYS_IP6=""; SYS_LOC=""; SYS_DC=""; CORE_LATEST=""
core_version(){ [[ -x "$BIN_PATH" ]] && "$BIN_PATH" -version 2>/dev/null | awk '{print $2}' || echo ""; }
CORE_VER=""; CORE_VER_KEY="-"
refresh_core_version(){ local k; k="$(stat -c '%Y-%s' "$BIN_PATH" 2>/dev/null)"; [[ "$k" == "$CORE_VER_KEY" ]] && return 0; CORE_VER_KEY="$k"; CORE_VER="$(core_version)"; }
core_at_least(){ refresh_core_version; [[ -n "$CORE_VER" && "$(printf '%s\n%s\n' "$1" "$CORE_VER" | sort -V | head -1)" == "$1" ]]; }

load_sysinfo(){
  SYS_IP="$(ip -4 route get 1.1.1.1 2>/dev/null | awk '{for(i=1;i<NF;i++) if($i=="src") {print $(i+1);exit}}')"
  SYS_IP6="$(ip -6 -o addr show scope global 2>/dev/null | awk 'NR==1 {split($4,a,"/");print a[1]}')"
  SYS_LOC="local"; SYS_DC="offline"; CORE_LATEST="v5.4.1"
}

banner(){
  clear 2>/dev/null || true
  local art cver="not installed" ntun nezt npengu nspoof ndagger
  refresh_core_version; [[ -n "$CORE_VER" ]] && cver="$CORE_VER"
  ntun="$(count_tunnels)"; nezt="$(( $(count_ezt) + $(count_gost) ))"; npengu="$(count_pengu)"; nspoof="$(ipspoof_count)"; ndagger="$(count_dagger)"
  echo "${B}${W}"
  cat <<'ART'
    ____     __                         __
   / __/____/ /___  ______  ____  ___  / /
  / /_/ ___/ __/ / / / __ \/ __ \/ _ \/ /
 / __(__  ) /_/ /_/ / / / / / / /  __/ /
/_/ /____/\__/\__,_/_/ /_/_/ /_/\___/_/
ART
  echo "${N}"
  printf "  ${D}"; printf "╭"; printf "─%.0s" $(seq 1 46); printf "╮${N}\n"
  printf "  ${D}│${N} ${W}%-44s${N} ${D}│${N}\n" "fstunnel ${SCRIPT_VERSION}   ·   core ${cver}"
  printf "  ${D}├"; printf "─%.0s" $(seq 1 46); printf "┤${N}\n"
  printf "  ${D}│${N} %-10s ${M}%-33s${N} ${D}│${N}\n" "IPv4" "${SYS_IP:-—}"
  printf "  ${D}│${N} %-10s ${M}%-33s${N} ${D}│${N}\n" "IPv6" "${SYS_IP6:-—}"
  printf "  ${D}│${N} %-10s ${B}%-33s${N} ${D}│${N}\n" "Tunnels" "${ntun} native + $((nezt+npengu+nspoof+ndagger)) extended"
  printf "  ${D}╰"; printf "─%.0s" $(seq 1 46); printf "╯${N}\n\n"
}
count_tunnels(){ list_ids | wc -l; }
list_ids(){ for f in "${SERVICE_DIR}"/fstunnel-*.service; do [[ -e "$f" ]] || continue; case "$f" in *@*) continue;; esac; grep -q "ExecStart=${BIN_PATH} " "$f" 2>/dev/null || continue; basename "$f" | sed "s/^fstunnel-\\(.*\\)\\.service$/\\1/"; done; }
tunnel_dir(){ printf '%s/native/%s' "$TUNNEL_DATA_DIR" "$1"; }
advanced_transport_label(){
  case "${1:-}" in
    tcp) printf 'TCP stream' ;; ws) printf 'WebSocket' ;; wss) printf 'Secure WebSocket' ;;
    http) printf 'HTTP camouflage' ;; https) printf 'HTTPS camouflage' ;;
    xhttp) printf 'XHTTP' ;; xhttps) printf 'XHTTP over TLS' ;; dc6) printf 'IPv6 carrier' ;;
    quantum) printf 'Low-latency UDP' ;; quantum+) printf 'UDP hybrid' ;; nova) printf 'Adaptive multi-lane' ;;
    tun) printf 'Layer-3 tunnel' ;; *) printf 'Advanced transport' ;;
  esac
}
tunnel_log(){ printf '%s/native/%s/service.log' "$TUNNEL_LOG_DIR" "$1"; }
conf_of(){ local d; d="$(tunnel_dir "$1")"; if [[ -f "$d/config.toml" ]]; then echo "$d/config.toml"; elif [[ -f "$d/config.yaml" ]]; then echo "$d/config.yaml"; elif [[ -f "${INSTALL_DIR}/$1.toml" ]]; then echo "${INSTALL_DIR}/$1.toml"; else echo "${INSTALL_DIR}/$1.yaml"; fi; }
log_of(){ if [[ -d "$(tunnel_dir "$1")" || -f "$(tunnel_log "$1")" ]]; then tunnel_log "$1"; else echo "${INSTALL_DIR}/$1.log"; fi; }
source "${BUNDLE_DIR}/guardctl.sh"
svc_of(){ echo "fstunnel-$1"; }
list_ezt_ids(){ for f in "${SERVICE_DIR}"/eztunnel-*.service; do [[ -e "$f" ]] || continue; case "$f" in *@*) continue;; esac; grep -q "ExecStart=${EZT_BIN} " "$f" 2>/dev/null || continue; basename "$f" | sed "s/^eztunnel-\\(.*\\)\\.service\$/\\1/"; done; }
count_ezt(){ list_ezt_ids | wc -l; }
svc_of_ezt(){ echo "eztunnel-$1"; }
list_pengu_ids(){ for f in "${SERVICE_DIR}"/pengutunnel-*.service; do [[ -e "$f" ]] || continue; basename "$f" | sed "s/^pengutunnel-\(.*\)\.service$/\1/"; done | sort -u; }
svc_of_pengu(){ echo "pengutunnel-$1"; }
list_dagger_ids(){ local f id; for f in /etc/fstunnel/daggerconnect/*.json /etc/fstunnel/daggerconnect/*.yaml; do [[ -f "$f" ]] || continue; id="$(basename "$f")"; id="${id%.*}"; id="${id#fstunnel-dc-}"; [[ -f "${SERVICE_DIR}/fstunnel-dc-${id}.service" ]] && printf '%s\n' "$id"; done | sort -u; }
count_dagger(){ list_dagger_ids | wc -l; }
svc_of_dagger(){ echo "fstunnel-dc-$1"; }
count_pengu(){ list_pengu_ids | wc -l; }
log_of_ezt(){ echo "${EZT_LOG_DIR}/$1.log"; }
rm_icmp_rule(){ command -v iptables >/dev/null 2>&1 || return 0; local r; iptables -w 5 -S OUTPUT 2>/dev/null | grep -E "pengutunnel-icmp:$1(\"| |$)" | sed 's/^-A /-D /' | while read -r r; do eval "iptables -w 5 $r" 2>/dev/null; done; }

view_logs(){
  local id="$1" svc="$2" lf; lf="$(log_of "$id")"
  banner
  echo "${B}live log — ${W}${id}${N}${B}   (press ${W}Ctrl-C${N}${B} to return)${N}"; hr
  if [[ -f "$lf" ]]; then
    trap : INT
    tail -n 100 -F "$lf" 2>/dev/null
    trap - INT
  else
    journalctl -u "$svc" -n 80 --no-pager 2>/dev/null || warn "no log yet"
    pause
  fi
}

install_prereqs(){
  if command -v apt-get >/dev/null 2>&1; then
    local miss=()
    command -v curl >/dev/null 2>&1 || miss+=(curl)
    command -v tar  >/dev/null 2>&1 || miss+=(tar)
    command -v ip   >/dev/null 2>&1 || miss+=(iproute2)
    command -v nft  >/dev/null 2>&1 || miss+=(nftables)
    { dpkg -s ca-certificates >/dev/null 2>&1 || [ -f /etc/ssl/certs/ca-certificates.crt ]; } || miss+=(ca-certificates)
    if [ ${#miss[@]} -eq 0 ]; then echo "prerequisites already present"; return; fi
    echo "installing prerequisites: ${miss[*]}"
    DEBIAN_FRONTEND=noninteractive apt-get update -qq
    DEBIAN_FRONTEND=noninteractive apt-get install -y -qq "${miss[@]}" >/dev/null
  elif command -v yum >/dev/null 2>&1; then
    local miss=()
    command -v curl >/dev/null 2>&1 || miss+=(curl)
    command -v tar  >/dev/null 2>&1 || miss+=(tar)
    command -v ip   >/dev/null 2>&1 || miss+=(iproute)
    command -v nft  >/dev/null 2>&1 || miss+=(nftables)
    if [ ${#miss[@]} -eq 0 ]; then echo "prerequisites already present"; return; fi
    yum install -y -q "${miss[@]}" >/dev/null
  fi
}


# ensure_nft: the core (5.3.0+) forwards UDP ports in the kernel through nft, and falls
# back to its slower userspace relay without it. Installing the package changes nothing
# else: the nftables service stays disabled and no rules are loaded or flushed.
ensure_nft(){
  command -v nft >/dev/null 2>&1 && return 0
  echo "installing nftables (kernel UDP forward)..."
  if command -v apt-get >/dev/null 2>&1; then
    DEBIAN_FRONTEND=noninteractive timeout 300 apt-get install -y -qq nftables >/dev/null 2>&1 \
      || { DEBIAN_FRONTEND=noninteractive timeout 300 apt-get update -qq >/dev/null 2>&1; DEBIAN_FRONTEND=noninteractive timeout 300 apt-get install -y -qq nftables >/dev/null 2>&1; }
  elif command -v yum >/dev/null 2>&1; then
    timeout 300 yum install -y -q nftables >/dev/null 2>&1
  fi
  if command -v nft >/dev/null 2>&1; then ok "nftables installed"; else warn "could not install nftables — UDP forwards still work, through the slower userspace relay"; fi
}
any_udp_forward(){ local id; for id in $(list_ids); do grep -q "\"udp/" "$(conf_of "$id")" 2>/dev/null && return 0; done; return 1; }

replace_bin(){
  mkdir -p "$INSTALL_DIR"
  cp -f "$1" "${BIN_PATH}.new" && chmod +x "${BIN_PATH}.new" && mv -f "${BIN_PATH}.new" "$BIN_PATH"
}

install_core(){
  local source="$BUNDLE_DIR/fstunnel" actual
  [[ -f "$source" ]] || { err "Keep install.sh next to the fstunnel binary."; return 1; }
  actual="$(sha256sum "$source" | awk '{print $1}')"
  [[ "$actual" == "$OFFLINE_SHA256" ]] || { err "Binary checksum mismatch — nothing installed."; return 1; }
  mkdir -p "$INSTALL_DIR" || return 1
  if [[ -f "$BIN_PATH" && "$(sha256sum "$BIN_PATH" | awk '{print $1}')" != "$OFFLINE_SHA256" ]]; then
    cp -p "$BIN_PATH" "${BIN_PATH}.backup-$(date -u +%Y%m%dT%H%M%SZ)" || return 1
  fi
  replace_bin "$source" || return 1
  ok "offline core installed: $(core_version)"
}

ensure_core(){
  if [[ -x "$BIN_PATH" && "$(sha256sum "$BIN_PATH" | awk '{print $1}')" == "$OFFLINE_SHA256" ]]; then return 0; fi
  install_prereqs || return 1
  # Atomic binary replacement does not terminate already-running processes. Do not restart
  # healthy tunnels during an installer upgrade; new binary is used on their next start.
  install_core || return 1
}


# Upgrade managed active/failed services without rewriting their configuration.
repair_existing(){
  install_core || return 1
  any_udp_forward && ensure_nft
  install_ui_launcher || { err "Could not install the FsTunnel menu launcher."; return 1; }
  migrate_native_tunnel_data || { err "Tunnel data migration failed; active services were left running."; return 1; }
  upgrade_eztunnel_if_used
  ok "Core installed atomically. Existing unrelated tunnel processes were left untouched."
  return 0
}

gen_psk(){ head -c 32 /dev/urandom | base64; }


wiz_run(){
  local -a _st=("$@") _stk=(); local _i=0 _n=$# _rc
  while (( _i < _n )); do
    WIZ_BACK=0
    "${_st[$_i]}"; _rc=$?
    if (( _rc == 3 )); then _i=$((_i+1)); continue; fi
    if (( _rc == 4 )); then return 0; fi
    if (( WIZ_BACK == 1 )); then
      if (( ${#_stk[@]} > 0 )); then _i=${_stk[$((${#_stk[@]}-1))]}; unset '_stk[$((${#_stk[@]}-1))]'; else return 1; fi
      continue
    fi
    _stk+=("$_i"); _i=$((_i+1))
  done
  return 0
}

_cn_role(){
  if   [[ "$dir" == "3" ]]; then role="dualway"
  elif [[ "$side" == "1" && "$dir" == "1" ]]; then role="server"
  elif [[ "$side" == "1" && "$dir" == "2" ]]; then role="client"
  elif [[ "$side" == "2" && "$dir" == "1" ]]; then role="client"
  else role="server"; fi
}

cn_side(){
  banner
  echo "Where is this server?"
  echo "   ${W}1${N}) Iran · entry point (users connect here)"
  echo "   ${W}2${N}) Kharej · exit point (foreign server)"
  echo "  ${D}(${W}b${N}${D} = back one step)${N}"
  while :; do wask 'select' "${_r_side:-1}"; (( WIZ_BACK )) || break; warn "already at the first step"; done
  _r_side="$WIZ_VAL"; side="$WIZ_VAL"
}
cn_cat(){
  echo; echo "Transport"
  echo "   ${W}1${N}) no-tun    ${D}— port forward: tcpfwd / tls / ws / wss${N}"
  echo "   ${W}2${N}) tun       ${D}— L3 tunnel (tcp / ipx)${N}"
  echo "   ${W}3${N}) dns       ${D}— DNS mimicry        (UDP/53)${N}"
  echo "   ${W}4${N}) ssh       ${D}— SSH mimicry        (TCP/22)${N}"
  echo "   ${W}5${N}) tls       ${D}— port forward over real TLS (no tun)${N}"
  echo "   ${W}6${N}) advanced  ${D}— low-delay / packet / multi-port transport${N}"
  echo "   ${W}7${N}) FsMux     ${D}— TCP / TLS / WS / WSS / HTTP/2 / gRPC / KCP / QUIC multiplexing${N}"
  echo "   ${W}8${N}) advanced transports ${D}— TCP / WS(S) / HTTP(S) / XHTTP(S) / Nova / DC6 / Quantum / TUN${N}"
  wask 'select' "${_r_cat:-2}"; (( WIZ_BACK )) && return 0
  _r_cat="$WIZ_VAL"; cat="$WIZ_VAL"
  if [[ "$cat" == "8" ]]; then GO_DAGGERCONNECT=1; return 4; fi
  if [[ "$cat" == "5" ]]; then GO_L4=1; l4_kind=tls; return 4; fi
  if [[ "$cat" == "6" ]]; then GO_EZT=1; return 4; fi
  if [[ "$cat" == "7" ]]; then GO_GOST=1; return 4; fi
  case "$cat" in 2) cat=3;; 3) cat=4;; 4) cat=5;; esac
  if [[ "$cat" == "1" ]]; then GO_L4=1; l4_kind=tcpfwd; return 4; fi
  is_ipx=0; no_mux=0; no_pool=0; transport=tcp
  if [[ "$cat" == "4" ]]; then transport=dns; no_mux=1; no_pool=1
  elif [[ "$cat" == "5" ]]; then transport=ssh; no_mux=1; no_pool=1; fi
}
cn_ensure(){
  [[ "${GO_GOST:-0}" == "1" || "${GO_EZT:-0}" == "1" || "${GO_L4:-0}" == "1" || "${GO_DAGGERCONNECT:-0}" == "1" ]] && return 3
  [[ "$cat" != "1" ]] && { [[ -x "$BIN_PATH" ]] || { install_prereqs; install_core || { CN_ABORT=1; return 4; }; }; }
  return 3
}
cn_tuntype(){
  [[ "$cat" == "3" ]] || return 3
  echo; echo "Tun protocol"
  echo "   ${W}1${N}) tcp    ${D}— plain TCP over the tun (scaled by pool)${N}"
  echo "   ${W}2${N}) udp    ${D}— plain UDP over the tun (scaled by pool)${N}"
  echo "   ${W}3${N}) back-ipx ${D}— raw IP mimicry (icmp / ipip / ospf / gre / ah / esp)${N}"
  echo "   ${W}4${N}) Header 1 ${D}— custom header (scaled by pool)${N}"
  echo "   ${W}5${N}) Header 2 ${D}— custom header 2 (scaled by pool)${N}"
  echo "   ${W}6${N}) Header 3 ${D}— custom header 3 (scaled by pool)${N}"
  wask 'select' "${_r_tt:-1}"; (( WIZ_BACK )) && return 0
  _r_tt="$WIZ_VAL"
  is_ipx=0; no_mux=1; no_pool=0
  case "$_r_tt" in
    3) is_ipx=1; no_mux=1; no_pool=1; transport=icmp ;;
    2) transport=udp ;;
    4) transport=PGprotocol-NUM1 ;;
    5) transport=PGprotocol-NUM2 ;;
    6) transport=PGprotocol-NUM3 ;;
    *) transport=tcp ;;
  esac
}
cn_ipxproto(){
  [[ "$is_ipx" == "1" ]] || return 3
  echo; echo "Raw IP protocol"
  echo "   ${W}1${N}) icmp    ${W}2${N}) ipip    ${W}3${N}) ospf    ${W}4${N}) gre    ${W}5${N}) ah    ${W}6${N}) esp"
  wask 'select' "${_r_ipx:-1}"; (( WIZ_BACK )) && return 0
  _r_ipx="$WIZ_VAL"
  case "$_r_ipx" in 2) transport=ipip;; 3) transport=ospf;; 4) transport=gre;; 5) transport=ah;; 6) transport=esp;; *) transport=icmp;; esac
}
cn_icmp(){
  [[ "$is_ipx" == "1" && "$transport" == "icmp" ]] || return 3
  echo "  ${D}ICMP type: 0=Echo Reply · 8=Echo Request · 3=Dest Unreachable · 11=Time Exceeded${N}"
  echo "  ${D}each server may use a different type (both on core 3.21.5+). If 0 does not connect"
  echo "  (a firewall drops unasked replies): ${W}8${D} on Kharej + ${W}0${D} on Iran = a real ping + its answer${N}"
  wask 'ICMP type' "${icmp_type:-0}"; (( WIZ_BACK )) && return 0; icmp_type="$WIZ_VAL"
  wask 'ICMP code' "${icmp_code:-0}"; (( WIZ_BACK )) && return 0; icmp_code="$WIZ_VAL"
}
cn_dir(){
  if [[ "$is_ipx" == "1" ]]; then dir=1; _cn_role; return 3; fi
  echo; echo "Direction"
  echo "   ${W}1${N}) reverse ${G}(recommended)${N} — Kharej dials Iran; Iran listens"
  echo "   ${W}2${N}) direct            — Iran dials Kharej"
  if [[ "$transport" == "tcp" || "$transport" == "udp" ]]; then
    echo "   ${W}3${N}) dualway           — both ends dial+listen; upload & download each ride their own fast carrier"
  fi
  wask 'select' "${_r_dir:-1}"; (( WIZ_BACK )) && return 0
  _r_dir="$WIZ_VAL"; dir="$WIZ_VAL"; _cn_role
}
cn_tunname(){ wask 'tun interface name' "${tun_name:-fstun}"; (( WIZ_BACK )) && return 0; tun_name="$WIZ_VAL"; }
cn_mtu(){ wask 'tun MTU' "${mtu:-1380}"; (( WIZ_BACK )) && return 0; mtu="$WIZ_VAL"; [[ "$mtu" =~ ^[0-9]+$ ]] || mtu=1380; }
cn_profile(){ wask 'tuning profile (fast | balance | resource | gaming)' "${tune_profile:-gaming}"; (( WIZ_BACK )) && return 0; tune_profile="$WIZ_VAL"; }
cn_workers(){
  local _cm cpus mem_mb; _cm="$(detect_cpu_mem)"; cpus="${_cm% *}"; mem_mb="${_cm#* }"
  echo "  ${D}workers = max CPU cores the tunnel may use (GOMAXPROCS). 0 = auto —${N}"
  echo "  ${D}scales to this box (cores=${cpus}, ram=${mem_mb}MB) and respects cgroup CPU limits;${N}"
  echo "  ${D}RAM is handled separately via an auto memory limit. Set >0 only to cap CPU.${N}"
  local active_tunnels default_workers
  active_tunnels="$(systemctl list-units --type=service --state=running --no-legend 'fstunnel-*.service' 'eztunnel-*.service' 'gost-*.service' 2>/dev/null | awk '$1 !~ /^fstunnel-guard-/ && $1 !~ /\.firewall\.service$/ {n++} END{print n+0}')"
  [[ "$active_tunnels" =~ ^[0-9]+$ ]] || active_tunnels=0
  default_workers=$(( cpus / (active_tunnels + 1) ))
  (( default_workers < 1 )) && default_workers=1
  (( default_workers > 4 )) && default_workers=4
  wask 'workers (0 = auto; lower values reduce per-tunnel CPU pressure)' "${workers:-$default_workers}"; (( WIZ_BACK )) && return 0; workers="$WIZ_VAL"; [[ "$workers" =~ ^[0-9]+$ ]] || workers="$default_workers"
}
cn_tunaddr(){
  if [[ "$side" == "1" ]]; then wask 'local tun IP (Iran)' "${tun_addr:-10.33.33.1/24}"
  else wask 'local tun IP (Kharej)' "${tun_addr:-10.33.33.2/24}"; fi
  (( WIZ_BACK )) && return 0; tun_addr="$WIZ_VAL"
}
cn_peer(){
  [[ "$is_ipx" == "1" || "$role" == "client" || "$role" == "dualway" ]] || return 3
  wask_req 'peer public IP (the OTHER server)'; (( WIZ_BACK )) && return 0; peer="$WIZ_VAL"
}
cn_ipxextra(){
  [[ "$is_ipx" == "1" ]] || return 3
  local def_ip def_if
  def_if="$(ip route get 1.1.1.1 2>/dev/null | grep -oP 'dev \K\S+' | head -1)"
  def_ip="$(ip route get 1.1.1.1 2>/dev/null | grep -oP 'src \K\S+' | head -1)"
  [[ -n "$def_ip" ]] || def_ip="$(hostname -I 2>/dev/null | awk '{print $1}')"
  wask 'source IP (this server — packets leave FROM it)' "${src_ip:-$def_ip}"; (( WIZ_BACK )) && return 0; src_ip="$WIZ_VAL"
  wask 'bind interface' "${bind_if:-$def_if}"; (( WIZ_BACK )) && return 0; bind_if="$WIZ_VAL"
  echo
  echo "  ${D}Source-IP spoof: forge the source address of carrier packets (helps evade${N}"
  echo "  ${D}a per-source egress policer). Set matching values on BOTH servers:${N}"
  echo "  ${D}this box's SRC = the other box's DST, and vice-versa.${N}"
  wyn 'use source-IP spoof? (y/N)' 'n'; (( WIZ_BACK )) && return 0; use_spoof="$WIZ_VAL"
  if [[ "$use_spoof" == "y" ]]; then
    wask_req 'spoof SRC (the fake source THIS server stamps on its packets)'; (( WIZ_BACK )) && return 0; spoof_src="$WIZ_VAL"
    wask_req 'spoof DST (the fake source you EXPECT from the peer)'; (( WIZ_BACK )) && return 0; spoof_dst="$WIZ_VAL"
  else spoof_src=""; spoof_dst=""; fi
}
cn_portblock(){
  [[ "$is_ipx" == "1" ]] && return 3
  if [[ "$transport" == "dns" ]]; then
    wask 'DNS UDP port' "${port:-53}"; (( WIZ_BACK )) && return 0; port="$WIZ_VAL"
  elif [[ "$transport" == "ssh" ]]; then
    wask 'SSH port (any port — the SSH banner does the mimicry)' "${port:-2020}"; (( WIZ_BACK )) && return 0; port="$WIZ_VAL"
  elif [[ "$role" == "dualway" ]]; then
    echo "  ${D}dualway uses TWO ports: THIS side's LISTEN port (the peer dials in) and the${N}"
    echo "  ${D}PEER's port (we dial out). Same or different is fine — just make sure each${N}"
    echo "  ${D}side's peer-port equals the OTHER side's listen port. Open both on the firewall.${N}"
    wask 'this side LISTEN port (peer dials in here)' "${dw_lport:-443}"; (( WIZ_BACK )) && return 0; dw_lport="$WIZ_VAL"
    wask 'peer port (we dial out to — the peer LISTEN port)' "${dw_rport:-$dw_lport}"; (( WIZ_BACK )) && return 0; dw_rport="$WIZ_VAL"
  elif [[ "$role" == "server" ]]; then
    wask 'listener port (all connections use this one port)' "${port:-443}"; (( WIZ_BACK )) && return 0; port="$WIZ_VAL"
  else
    wask 'peer port (all connections use this one port)' "${port:-443}"; (( WIZ_BACK )) && return 0; port="$WIZ_VAL"
  fi
}
cn_pool(){
  [[ "$no_pool" == "1" ]] && { pool_conn=1; return 3; }
  echo "  ${D}pool connections = independent parallel carriers; more pools can raise CPU/RAM use.${N}"
  echo "  ${D}For dualway this is carriers PER DIRECTION. Set the SAME value on both servers.${N}"
  echo "  ${D}More carriers = smoother through a per-flow rate policer (decorrelated buckets).${N}"
  local active_tunnels default_pool
  active_tunnels="$(systemctl list-units --type=service --state=running --no-legend 'fstunnel-*.service' 'eztunnel-*.service' 'gost-*.service' 2>/dev/null | awk '$1 !~ /^fstunnel-guard-/ && $1 !~ /\.firewall\.service$/ {n++} END{print n+0}')"
  [[ "$active_tunnels" =~ ^[0-9]+$ ]] || active_tunnels=0
  default_pool=$(( cpus / (active_tunnels + 1) ))
  (( default_pool < 1 )) && default_pool=1
  (( default_pool > 4 )) && default_pool=4
  wask 'pool connections' "${pool_conn:-$default_pool}"; (( WIZ_BACK )) && return 0; pool_conn="$WIZ_VAL"
  [[ "$pool_conn" =~ ^[0-9]+$ && "$pool_conn" -ge 1 && "$pool_conn" -le 16 ]] || pool_conn="$default_pool"
}
cn_algo(){
  wask 'encryption (aes-256-gcm | chacha20-poly1305)' "${algo:-aes-256-gcm}"; (( WIZ_BACK )) && return 0; algo="$WIZ_VAL"
  case "$algo" in aes-256-gcm|chacha20-poly1305) ;; *) algo="aes-256-gcm";; esac
}
cn_health(){
  local sidename; [[ "$side" == "1" ]] && sidename="iran" || sidename="kharej"
  wask 'health port (also names the service)' "${health:-1234}"; (( WIZ_BACK )) && return 0; health="$WIZ_VAL"; [[ -n "$health" ]] || health=1234
  id="${sidename}${health}"
}
cn_psk(){
  wask 'shared key (blank = generate)' ""; (( WIZ_BACK )) && return 0; psk="$WIZ_VAL"
  [[ -n "$psk" ]] || { psk="$(gen_psk)"; warn "generated key — copy it to the other server:"; echo "   ${W}${psk}${N}"; }
}
cn_license(){ lic_enabled="false"; lic_key=""; return 3; }

cn_forward(){
  [[ "$side" == "1" ]] || return 3
  local _lip _base _last peer_tun
  _lip="${tun_addr%%/*}"; _base="${_lip%.*}"; _last="${_lip##*.}"
  if [[ "$_last" == "2" ]]; then peer_tun="${_base}.1"; else peer_tun="${_base}.2"; fi
  local pp_gate="n"; fwd_block=""
  local _fspecs=""
  echo "  ${D}Port-forward (optional): expose local TCP and/or UDP ports over the tunnel${N}"
  echo "  ${D}to the far side (${peer_tun}). TCP can keep the real client IP via PROXY v2.${N}"
  echo "  ${D}Enter ports comma-separated — a single port, a range, or PORT=FARPORT:${N}"
  echo "  ${D}  e.g.  2096,2097    or    200-300    or    8000=9000${N}"
  if [[ "$(ask_yn 'Forward TCP ports? (y/n)' 'y')" == "y" ]]; then
    pp_gate="$(ask_yn '  proxy_protocol — send real client IP? (y/n)' 'n')"
    echo "  ${D}Enter port specs (commas ok, e.g. 2096,2097 or 200-300); blank line = done.${N}"
    [[ "$pp_gate" == "y" ]] && echo "  ${D}proxy_protocol is asked for EACH entry (default no); it is set per-port, not globally.${N}"
    while true; do
      local line; line="$(ask '  TCP ports e.g. 2096,2097 or 200-300 (blank = done)' '')"
      [[ -z "$line" ]] && break
      local lpp="false"
      [[ "$pp_gate" == "y" && "$(ask_yn '    proxy_protocol for these? (y/n)' 'n')" == "y" ]] && lpp="true"
      local parts; IFS=',' read -ra parts <<< "$line"
      local s
      for s in "${parts[@]}"; do
        s="$(printf '%s' "$s" | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//')"
        [[ -z "$s" ]] && continue
        if [[ "$lpp" == "true" && "$s" != *proxy_protocol=* && "$s" != *pp=* ]]; then s="$s proxy_protocol=true"; fi
        _fspecs="${_fspecs}  \"${s}\",
"
        ok "  + ${s}"
      done
    done
  fi
  if [[ "$transport" != "dns" && "$transport" != "ssh" ]] && [[ "$(ask_yn 'Forward UDP ports? (y/n)' 'n')" == "y" ]]; then
    echo "  ${D}UDP relays datagrams over the tunnel (e.g. WireGuard 51820, game, DNS).${N}"
    echo "  ${D}proxy_protocol does not apply to UDP. blank line = done.${N}"
    while true; do
      local uline; uline="$(ask '  UDP ports e.g. 51820 or 7000-7100 (blank = done)' '')"
      [[ -z "$uline" ]] && break
      local uparts; IFS=',' read -ra uparts <<< "$uline"
      local us
      for us in "${uparts[@]}"; do
        us="$(printf '%s' "$us" | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//')"
        [[ -z "$us" ]] && continue
        us="${us#udp/}"
        _fspecs="${_fspecs}  \"udp/${us}\",
"
        ok "  + udp/${us}"
      done
    done
  fi
  if [[ -n "$_fspecs" ]]; then
    [[ "$_fspecs" == *"\"udp/"* ]] && ensure_nft
    fwd_block="[forward]
proxy_protocol = false
ports = [
${_fspecs}]
"
  fi
}

configure_daggerconnect(){
  local side="$1" helper="${BUNDLE_DIR}/engines/daggerconnect/fstunnel-entry.sh" rc action
  local dc_installer="${BUNDLE_DIR}/engines/daggerconnect/install.sh" dc_binary="${BUNDLE_DIR}/engines/daggerconnect/DaggerConnect"
  # ZIP downloads (notably GitHub-generated source archives) may lose executable bits.
  # Restore them before checking/launching the bundled transport engine.
  [[ -f "$helper" && -f "$dc_installer" && -f "$dc_binary" ]] || { err "Integrated transport engine files are missing."; pause; return 1; }
  chmod 0755 "$helper" "$dc_installer" "$dc_binary" || { err "Could not set executable permissions on the integrated transport engine."; pause; return 1; }
  [[ -x "$helper" && -x "$dc_binary" ]] || { err "Integrated transport engine is not executable."; pause; return 1; }
  # Iran is the outbound/client endpoint; Kharej is the listening/server endpoint.
  [[ "$side" == "1" ]] && action=client || action=server
  echo
  echo "FsTunnel advanced transport setup"
  echo "  Select the matching Dagger transport on both endpoints."
  echo "  Iran = client (outbound); Kharej = server (listener)."
  echo "  Transport parameters, pools and buffers are configured by the bundled v5 core."
  bash "$helper" "$action"
  rc=$?
  [[ $rc -eq 0 ]] && ok "Transport endpoint setup finished." || err "Transport setup failed (exit ${rc})."
  pause
  return "$rc"
}

configure_new(){
  local side cat transport="tcp" icmp_type=0 icmp_code=0 is_ipx=0 no_mux=1 no_pool=0 dir role
  local tun_addr tun_name mtu mux=1 pool_conn=1 algo port peer id health psk tune_profile workers src_ip bind_if spoof_src="" spoof_dst="" use_spoof
  local dw_lport="" dw_rport="" lic_enabled="false" lic_key="" fwd_block="" GO_L4=0 GO_EZT=0 GO_GOST=0 GO_DAGGERCONNECT=0 CN_ABORT=0
  local l4_kind=tcpfwd
  local _r_side _r_cat _r_tt _r_ipx _r_dir
  wiz_run cn_side cn_cat cn_ensure cn_tuntype cn_ipxproto cn_icmp cn_dir cn_tunname cn_mtu cn_profile cn_workers cn_tunaddr cn_peer cn_ipxextra cn_portblock cn_pool cn_algo cn_health cn_psk cn_license cn_forward || return
  [[ "$CN_ABORT" == "1" ]] && { pause; return; }
  [[ "$GO_L4" == "1" ]] && { configure_l4 "$side" "$l4_kind"; return; }
  [[ "$GO_EZT" == "1" ]] && { configure_ezt "$side"; return; }
  [[ "$GO_GOST" == "1" ]] && { configure_gost_mux "$side"; return; }
  [[ "$GO_DAGGERCONNECT" == "1" ]] && { configure_daggerconnect "$side"; return; }
  mkdir -p "$INSTALL_DIR"
  local conf; conf="$(tunnel_dir "$id")/config.toml"; mkdir -p "$(dirname "$conf")" "$(dirname "$(tunnel_log "$id")")"; touch "$(tunnel_log "$id")"; chmod 600 "$(tunnel_log "$id")"
  {
    echo "[transport]"
    if [[ "$is_ipx" == "1" ]]; then echo "type = \"ipx\""; else echo "type = \"${transport}\""; fi
    echo "mode = \"${role}\""
    if [[ "$is_ipx" == "1" ]]; then echo "rekey_interval = 200"; fi
    if [[ "$is_ipx" != "1" ]]; then
      if [[ "$role" == "dualway" ]]; then
        echo "listen = \"0.0.0.0:${dw_lport}\""
        echo "remote = \"${peer}:${dw_rport}\""
      elif [[ "$role" == "server" ]]; then echo "listen = \"0.0.0.0:${port}\""
      else echo "remote = \"${peer}:${port}\""; fi
      echo "pool_connection = ${pool_conn}"
    fi
    echo ""
    if [[ "$is_ipx" == "1" ]]; then
      echo "[ipx]"
      echo "mode = \"${role}\""
      echo "profile = \"${transport}\""
      echo "listen_ip = \"${src_ip}\""
      echo "dst_ip = \"${peer}\""
      [[ -n "$bind_if" ]] && echo "interface = \"${bind_if}\""
      [[ -n "$spoof_src" ]] && echo "spoof_source = \"${spoof_src}\""
      [[ -n "$spoof_dst" ]] && echo "spoof_peer = \"${spoof_dst}\""
      if [[ "$transport" == "icmp" ]]; then echo "icmp_type = ${icmp_type}"; echo "icmp_code = ${icmp_code}"; fi
      echo ""
    fi
    echo "[tun]"
    echo "name = \"${tun_name}\""
    echo "address = \"${tun_addr}\""
    echo "mtu = ${mtu}"
    echo "health_port = ${health}"
    echo ""
    echo "[security]"
    echo "enable_encryption = true"
    echo "algorithm = \"${algo}\""
    echo "psk = \"${psk}\""
    if [[ "$lic_enabled" == "true" ]]; then
      echo ""
      echo "[license]"
      echo "key = \"${lic_key}\""
    fi
    echo ""
    echo "[health]"
    echo "# heartbeat_interval: how often (seconds) to check the tunnel is alive"
    echo "# heartbeat_timeout: restart the tunnel if it stays down this long (seconds)"
    echo "heartbeat_interval = 10"
    echo "heartbeat_timeout = 25"
    echo ""
    echo "[tuning]"
    echo "auto_tuning = true"
    echo "profile = \"${tune_profile}\""
    echo "workers = ${workers}"
    echo "channel_size = 0"
    echo "so_sndbuf = 0"
    echo "batch_size = 0"
    echo ""
    echo "[logging]"
    echo "level = \"info\""
    if [[ -n "$fwd_block" ]]; then
      printf '%s\n' "$fwd_block"
    fi
  } > "$conf"
  ok "saved ${conf}"

  cat > "${SERVICE_DIR}/$(svc_of "$id").service" <<EOF
[Unit]
Description=fstunnel ${id} (${role})
After=network-online.target
Wants=network-online.target
StartLimitIntervalSec=0
[Service]
Type=simple
ExecStartPre=-/bin/sh -c 'truncate -s 0 $(log_of "$id")'
ExecStart=${BIN_PATH} -config ${conf}
Restart=always
RestartSec=1
RestartPreventExitStatus=78
AmbientCapabilities=CAP_NET_ADMIN CAP_NET_RAW
LimitNOFILE=1048576
StandardOutput=append:$(log_of "$id")
StandardError=append:$(log_of "$id")
[Install]
WantedBy=multi-user.target
EOF
  if [[ "$transport" == "dns" && "$role" == "server" && "$port" == "53" ]]; then
    if ss -ulnp 2>/dev/null | grep -q ':53 '; then
      if systemctl is-active --quiet systemd-resolved; then
        mkdir -p /etc/systemd/resolved.conf.d
        printf '[Resolve]\nDNSStubListener=no\n' > /etc/systemd/resolved.conf.d/fstunnel-nostub.conf
        [[ -e /run/systemd/resolve/resolv.conf ]] && ln -sf /run/systemd/resolve/resolv.conf /etc/resolv.conf
        systemctl restart systemd-resolved; sleep 1
      fi
      if ss -ulnp 2>/dev/null | grep -q ':53 '; then
        warn "UDP/53 still in use — free it manually before the DNS tunnel can bind it"
      else
        ok "freed UDP/53 (disabled systemd-resolved stub listener)"
      fi
    fi
  fi
  systemctl daemon-reload
  systemctl enable --now "$(svc_of "$id")" >/dev/null 2>&1
  install_guard "$(svc_of "$id")" native "$conf"
  sleep 2
  ok "tunnel ${W}${id}${N} (${role}/${transport}) — $(systemctl is-active "$(svc_of "$id")")"
  echo "  ${D}config: ${conf}   log: $(log_of "$id")${N}"
  pause
}

eztunnel_memory_budget_mb(){
  # Allocate at most half of effective RAM across every installed tunnel service.
  # A new EZTunnel tunnel is included before its unit file is created.
  local total_mb="${1:-$(effective_memory_mb)}" include_new="${2:-yes}" tunnel_count budget
  [[ "$total_mb" =~ ^[0-9]+$ && "$total_mb" -ge 1 ]] || total_mb=1024
  tunnel_count=$(( $(list_ids | wc -l) + $(list_gost_ids | wc -l) + $(list_ezt_ids | wc -l) + $(list_pengu_ids | wc -l) + $(list_dagger_ids | wc -l) ))
  [[ "$include_new" == "yes" ]] && tunnel_count=$((tunnel_count + 1))
  (( tunnel_count < 1 )) && tunnel_count=1
  budget=$(( total_mb / 2 / tunnel_count ))
  (( budget < 16 )) && budget=16
  (( budget > 512 )) && budget=512
  if (( total_mb < 32 * tunnel_count )); then
    printf "  WARNING: many installed tunnel services may exceed the shared memory target. Monitor RSS.\n" >&2
  fi
  printf '%s\n' "$budget"
}

rebalance_eztunnel_budgets(){
  local ids budget ram_mb
  local -a id_array=()
  ids="$(list_ezt_ids)"
  [[ -n "$ids" ]] || return 0
  ram_mb="$(effective_memory_mb)"
  budget="$(eztunnel_memory_budget_mb "$ram_mb" no)"
  mapfile -t id_array <<< "$ids"
  python3 "$BUNDLE_DIR/eztunnel_budget.py" --budget "$budget" --ram-mb "$ram_mb" --config-dir "$EZT_CONF_DIR" --ids "${id_array[@]}" || {
    warn "Could not rebalance every extended tunnel config; no running service was restarted."
    return 0
  }
  warn "Running extended tunnel processes keep their current in-memory budget until their next restart."
  return 0
}

ensure_eztunnel(){
  local current_sha expected_sha tmpdir archive actual member magic machine candidate_version backup backup_sha staged stamp sums
  [[ ! -L "$EZT_BIN" && ! -L "${EZT_DIR}/BINARY-SHA256" && ! -L "${EZT_DIR}/UPSTREAM.txt" ]] || { err "refusing symlinked EZTunnel installation files"; return 1; }
  if [[ -x "$EZT_BIN" && -f "${EZT_DIR}/BINARY-SHA256" ]]; then
    current_sha="$(sha256sum "$EZT_BIN" 2>/dev/null | awk '{print $1}')"
    expected_sha="$(awk 'NR==1{print $1}' "${EZT_DIR}/BINARY-SHA256" 2>/dev/null)"
    if [[ "$current_sha" =~ ^[a-f0-9]{64}$ && "$current_sha" == "$expected_sha" ]] && \
       "$EZT_BIN" --version 2>&1 | grep -Fq "eztunnel ${EZT_VERSION#v}"; then
      return 0
    fi
  fi
  echo "  ${D}Installing pinned EZTunnel ${EZT_VERSION} (archive SHA-256 verified).${N}"
  ensure_gost_prereqs || return 1
  mkdir -p "${EZT_DIR}/bin" "${EZT_CONF_DIR}" "${EZT_LOG_DIR}" || { err "cannot create ${EZT_DIR}"; return 1; }
  tmpdir="$(mktemp -d)" || return 1
  archive="${tmpdir}/${EZT_ASSET}"
  sums="${tmpdir}/SHA256SUMS"
  local base="https://github.com/B3hnamR/EZTunnel/releases/download/${EZT_VERSION}"
  if ! curl --fail --show-error --silent --location --proto '=https' --proto-redir '=https' \
      --connect-timeout 15 --max-time 60 --retry 2 --output "$sums" "$base/SHA256SUMS"; then
    rm -rf "$tmpdir"; err "could not download the official EZTunnel checksum manifest"; return 1
  fi
  expected_sha="$(awk -v name="$EZT_ASSET" '$2 == name || $2 == "*" name {print $1}' "$sums")"
  if [[ ! "$expected_sha" =~ ^[a-fA-F0-9]{64}$ ]]; then
    rm -rf "$tmpdir"; err "official EZTunnel SHA256SUMS has no valid checksum for ${EZT_ASSET}"; return 1
  fi
  if ! curl --fail --show-error --silent --location --proto '=https' --proto-redir '=https' \
      --connect-timeout 15 --max-time 300 --retry 2 --output "$archive" \
      "$base/${EZT_ASSET}"; then
    rm -rf "$tmpdir"; err "could not download the pinned EZTunnel release"; return 1
  fi
  actual="$(sha256sum -- "$archive" | awk '{print $1}')"
  if [[ "${actual,,}" != "${expected_sha,,}" ]]; then
    rm -rf "$tmpdir"; err "EZTunnel release checksum mismatch; nothing installed"; return 1
  fi
  member="eztunnel-linux/bin/eztunnel"
  if [[ "$(tar -tzf "$archive" -- "$member" 2>/dev/null)" != "$member" ]] || \
     ! tar -xOzf "$archive" -- "$member" > "${tmpdir}/eztunnel"; then
    rm -rf "$tmpdir"; err "pinned EZTunnel archive has an unexpected layout"; return 1
  fi
  magic="$(od -An -tx1 -N6 -- "${tmpdir}/eztunnel" | tr -d ' \n')"
  machine="$(od -An -tu1 -j18 -N2 -- "${tmpdir}/eztunnel" | xargs)"
  if [[ "$magic" != "7f454c460201" || "$machine" != "62 0" ]]; then
    rm -rf "$tmpdir"; err "EZTunnel release has the wrong ELF format or CPU"; return 1
  fi
  chmod 700 "${tmpdir}/eztunnel"
  candidate_version="$("${tmpdir}/eztunnel" --version 2>/dev/null)"
  if [[ "$candidate_version" != "eztunnel ${EZT_VERSION#v}" ]]; then
    rm -rf "$tmpdir"; err "EZTunnel tag and executable version do not match"; return 1
  fi
  if [[ -e "$EZT_BIN" ]]; then
    current_sha="$(sha256sum "$EZT_BIN" | awk '{print $1}')"
    backup="${EZT_BIN}.backup-${current_sha}"
    if [[ -e "$backup" || -L "$backup" ]]; then
      [[ -f "$backup" && ! -L "$backup" ]] || { rm -rf "$tmpdir"; err "previous EZTunnel backup path is not a regular file"; return 1; }
      backup_sha="$(sha256sum "$backup" | awk '{print $1}')"
      [[ "$backup_sha" == "$current_sha" ]] || { rm -rf "$tmpdir"; err "previous EZTunnel backup checksum mismatch"; return 1; }
    else
      cp -p -- "$EZT_BIN" "$backup" || { rm -rf "$tmpdir"; err "could not preserve the previous EZTunnel binary"; return 1; }
    fi
  fi
  staged="${EZT_BIN}.tmp.$$"
  if ! install -m 0755 -- "${tmpdir}/eztunnel" "$staged" || ! mv -f -- "$staged" "$EZT_BIN"; then
    rm -f -- "$staged"; rm -rf "$tmpdir"; err "could not activate the verified EZTunnel binary"; return 1
  fi
  rm -rf "$tmpdir"
  current_sha="$(sha256sum "$EZT_BIN" | awk '{print $1}')"
  stamp="${EZT_DIR}/BINARY-SHA256.tmp.$$"
  printf '%s  eztunnel\n' "$current_sha" > "$stamp" && chmod 600 "$stamp" && mv -f "$stamp" "${EZT_DIR}/BINARY-SHA256" || { rm -f "$stamp"; err "could not save EZTunnel binary checksum"; return 1; }
  install -m 0644 "${BUNDLE_DIR}/EZTUNNEL-UPSTREAM.txt" "${EZT_DIR}/UPSTREAM.txt" || { err "could not save EZTunnel upstream attribution"; return 1; }
  ok "Extended transport component installed; checksum and architecture verified"
}

upgrade_eztunnel_if_used(){
  local ids
  ids="$(list_ezt_ids)"
  [[ -n "$ids" ]] || return 0
  if ensure_eztunnel; then
    warn "An extended transport component was updated; running services will use it after restart."
  else
    warn "Could not refresh an optional transport component now; the existing installation was left intact."
  fi
  rebalance_eztunnel_budgets
  return 0
}


ezt_game_port_free(){
  local port="$1" role="$2" proto="-lun"
  [[ "$role" == "server" ]] && proto="-ltnu"
  command -v ss >/dev/null 2>&1 || return 0
  ! ss -H "$proto" 2>/dev/null | awk -v p=":${port}" '$4 ~ p"$" {found=1} END{exit !found}'
}

ezt_speed_prompt(){
  local selected
  if [[ "$game_mode" == "y" ]]; then speed_mode=fast3; return 0; fi
  echo; echo "  ${W}KCP/FEC speed mode${N}"
  echo "   ${W}1${N}) default ${D}— upstream defaults${N}"
  echo "   ${W}2${N}) normal  ${D}— lowest CPU, highest latency${N}"
  echo "   ${W}3${N}) fast    ${D}— balanced, batched writes (recommended)${N}"
  echo "   ${W}4${N}) fast2   ${D}— lower delay, more CPU${N}"
  echo "   ${W}5${N}) fast3   ${D}— lowest delay, highest CPU${N}"
  selected=$(ask 'select' '4')
  case "$selected" in 2) speed_mode=normal;; 3) speed_mode=fast;; 4) speed_mode=fast2;; 5) speed_mode=fast3;; *) speed_mode=default;; esac
}

ezt_fec_tuner_prompt(){
  if [[ "$game_mode" == "y" ]]; then fec_tuner=off; return 0; fi
  if [[ "$(ask_yn 'Enable adaptive FEC tuning? (improves path adaptation but uses extra CPU)' 'n')" == "y" ]]; then fec_tuner=auto; else fec_tuner=off; fi
}

ezt_choose_resource_preset(){
  local default_preset=3
  # Low-delay preset is the default; users can still select throughput-oriented presets.
  echo; echo "  ${W}Performance preset (choose the same on both servers)${N}"
  echo "   ${W}1${N}) Balanced ${D}— recommended; controlled CPU/RAM${N}"
  echo "   ${W}2${N}) Many users ${D}— higher concurrency${N}"
  echo "   ${W}3${N}) Gaming / low delay ${D}— prioritizes latency${N}"
  echo "   ${W}4${N}) Streaming / big downloads ${D}— larger throughput windows${N}"
  echo "   ${W}5${N}) Max capacity ${D}— scales limits to server RAM and CPU${N}"
  case "$(ask 'select resource preset' "$default_preset")" in
    2) resource_preset=many-users ;;
    3) resource_preset=gaming ;;
    4) resource_preset=streaming ;;
    5) resource_preset=max-capacity ;;
    *) resource_preset=balanced ;;
  esac
}

configure_ezt(){
  local side="$1" budget ram_mb
  ensure_eztunnel || { pause; return; }
  ram_mb="$(effective_memory_mb)"
  budget="$(eztunnel_memory_budget_mb "$ram_mb")"
  echo; echo "  ${W}FsTunnel extended transports${N}"
  echo "   ${W}1${N}) Parallax Stream ${D}— legacy reliable TCP lanes (preserved)${N}"
  echo "   ${W}2${N}) Parallax V2     ${D}— packet mode, multi-lane KCP/FEC and lane recovery${N}"
  echo "   ${W}3${N}) FEC-UDP         ${D}— UDP + adaptive forward error correction${N}"
  echo "   ${W}4${N}) FEC-RAW-GAMING  ${D}— raw IPv4 + low-delay TUN profile${N}"
  local etr transport parallax_mode="stream" ip_family=4 bind_host="0.0.0.0" game_mode="n" game_port="" game_copies=3 speed_mode="default" fec_tuner="off" tcp_cc="bbr" udp_fw="" resource_preset=balanced
  etr=$(ask 'select' '1')
  case "$etr" in
    2) transport=parallax; parallax_mode=packet ;;
    3) transport=fec-udp ;;
    4) transport=fec-raw-gaming ;;
    *) transport=parallax; parallax_mode=stream ;;
  esac

  echo
  echo "   ${W}1${N}) this server listens (${W}server${N})"
  echo "   ${W}2${N}) this server is the peer (${W}client${N})"
  local rc role; rc=$(ask 'select' "$( [[ "$side" == "1" ]] && echo 1 || echo 2 )")
  [[ "$rc" == "1" ]] && role=server || role=client
  ezt_choose_resource_preset

  if [[ "$transport" != "fec-raw-gaming" ]]; then
    echo; echo "  ${W}Address family${N}"
    echo "   ${W}1${N}) IPv4"
    echo "   ${W}2${N}) IPv6"
    [[ "$(ask 'select' '1')" == "2" ]] && { ip_family=6; bind_host="::"; }
  fi
  local cc_default=1 cc_available
  cc_available="$(sysctl -n net.ipv4.tcp_available_congestion_control 2>/dev/null || true)"
  if ! grep -qw bbr <<<"$cc_available"; then cc_default=2; warn "BBR is not available in this kernel; CUBIC is the safe default."; fi
  echo; echo "  ${W}TCP congestion control (per tunnel)${N}"
  echo "   ${W}1${N}) BBR ${D}— recommended when kernel supports it${N}"
  echo "   ${W}2${N}) CUBIC"
  echo "   ${W}3${N}) system default"
  case "$(ask 'select' "$cc_default")" in 2) tcp_cc=cubic;; 3) tcp_cc=system;; *) if grep -qw bbr <<<"$cc_available"; then tcp_cc=bbr; else tcp_cc=cubic; fi;; esac

  local id; id=$(ask 'tunnel name (letters/digits/-, used in file + service names)' "ezt$(( RANDOM % 900 + 100 ))")
  id=$(echo "$id" | tr -cd 'A-Za-z0-9_-')
  [[ -n "$id" ]] || { err "invalid name"; pause; return; }
  [[ -e "${SERVICE_DIR}/$(svc_of_ezt "$id").service" ]] && { err "an EZTunnel service named '${id}' already exists"; pause; return; }

  local key
  if [[ "$(ask_yn 'generate a new tunnel key? (n = paste the one already used on the other server)' 'y')" == "y" ]]; then
    key=$("$EZT_BIN" key)
    echo "  ${D}tunnel key — copy it to the other server exactly:${N}"
    echo "  ${W}${key}${N}"
  else
    key=$(ask 'paste tunnel key' '')
  fi
  [[ -n "$key" ]] || { err "tunnel key is required"; pause; return; }

  mkdir -p "$EZT_CONF_DIR" "$EZT_LOG_DIR"
  local conf="${EZT_CONF_DIR}/${id}.json" fw_dep="" fw_unit="" fw_proto="tcp"
  local port peer fw maps='[]' targets='[]' tun_name tun_local tun_peer tun_mtu raw_peer raw_local raw_if
  if [[ "$transport" == "fec-raw-gaming" ]]; then
    echo; echo "  ${W}FEC-RAW-GAMING / TUN${N}"
    echo "  ${D}Gaming profile favors low latency over maximum bulk throughput.${N}"
    echo "  ${D}This is a layer-3 tunnel. Both peers need the same physical peer IPs,"
    echo "  ${D}matching tunnel IPs (reversed), and a usable raw-packet interface.${N}"
    peer=$(ask 'other server public IPv4 address' '')
    raw_local=$(ask 'this server public/source IPv4 address' "$(ip route get "$peer" 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="src"){print $(i+1);exit}}')")
    raw_if=$(ask 'physical network interface' "$(ip route get "$peer" 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="dev"){print $(i+1);exit}}')")
    [[ -n "$peer" && -n "$raw_local" && -n "$raw_if" ]] || { err "peer IP, local IP and physical interface are required"; pause; return; }
    command -v ip >/dev/null 2>&1 && ip link show dev "$raw_if" >/dev/null 2>&1 || { err "physical interface '${raw_if}' was not found"; pause; return; }
    if [[ "$side" == "1" ]]; then tun_local=$(ask 'local TUN IPv4 (Iran)' '10.77.77.1'); tun_peer=$(ask 'peer TUN IPv4 (Foreign)' '10.77.77.2')
    else tun_local=$(ask 'local TUN IPv4 (Foreign)' '10.77.77.2'); tun_peer=$(ask 'peer TUN IPv4 (Iran)' '10.77.77.1'); fi
    tun_name=$(ask 'TUN interface name' 'fsgame0')
    tun_mtu=$(ask 'TUN MTU (start with 1200)' '1200')
    [[ "$tun_mtu" =~ ^[0-9]+$ ]] && (( tun_mtu >= 576 && tun_mtu <= 9000 )) || { err "invalid TUN MTU"; pause; return; }
    port=$(ask 'raw carrier L4 port (same on both ends)' '38471')
    [[ "$port" =~ ^[0-9]+$ ]] && (( port >= 1 && port <= 65535 )) || { err "invalid raw carrier port"; pause; return; }
    game_mode=n
    ezt_speed_prompt
    ezt_fec_tuner_prompt
    echo "  ${D}Dedicated kernel port-forwarding (public port on this server → service on peer TUN IP).${N}"
    echo "  ${D}Examples: 2233=2233 8443=443. Each tunnel gets private NAT/FORWARD chains.${N}"
    fw=$(ask 'port forwards PUBLIC=TARGET (space separated; blank = none)' '')
    fw_proto="tcp"
    if [[ -n "$fw" ]]; then
      [[ "$(ask_yn 'Forward UDP as well as TCP?' 'n')" == y ]] && fw_proto="both"
    fi
    python3 - "$conf" "$key" "$role" "$peer" "$raw_local" "$raw_if" "$port" "$tun_name" "$tun_local" "$tun_peer" "$tun_mtu" "$fw" "$fw_proto" "$budget" "$tcp_cc" "$speed_mode" "$fec_tuner" "$ram_mb" <<'PYEOF'
import json,sys,ipaddress,re
conf,key,role,peer,local,iface,port,tname,tlocal,tpeer,mtu,fw,fw_proto,budget,tcp_cc,speed_mode,fec_tuner,ram_mb=sys.argv[1:]
for value in (peer,local,tlocal,tpeer): ipaddress.IPv4Address(value)
if not re.fullmatch(r"[A-Za-z0-9_-]{1,15}",tname): raise SystemExit("TUN name must be 1..15 letters, digits, _ or -")
if tlocal==tpeer: raise SystemExit("local and peer TUN addresses must differ")
mappings=[]
for item in fw.split():
    if item.count('=') != 1: raise SystemExit(f"invalid mapping {item}; use PUBLIC=TARGET")
    a,b=map(int,item.split('='))
    if not (1 <= a <= 65535 and 1 <= b <= 65535): raise SystemExit(f"port out of range: {item}")
    if any(x['public']==a for x in mappings): raise SystemExit(f"duplicate public port: {a}")
    mappings.append({"public":a,"target":b})
if fw_proto not in ('tcp','both'): raise SystemExit('invalid forwarding protocol')
base={"mode":"server" if role=="server" else "client","tunnel_key":key,
      "tcp_congestion":tcp_cc,"heartbeat_sec":10,"dead_timeout_sec":40,
      "max_streams":2048,"stream_window":128,"worker_threads":1,"memory_budget_mb":int(budget),
      "max_connections":1,"max_streams_per_ip":1024,"stats_interval_sec":60,
      "tun":{"name":tname,"address":tlocal,"peer_address":tpeer,"mtu":int(mtu)}}
raw={"profile":"tcp","peer_ip":peer,"l4_port":int(port),"interface":iface,"local_ip":local}
fec={"mtu":1400,"profile":"gaming","knock":False,
     "sndwnd":1024,"rcvwnd":1024,"socket_buf_bytes":4194304,
     "partial_flush_ms":5}
speed={"default":{},"normal":{"nodelay":False,"interval_ms":40,"resend":2,"congestion_control":False,"write_delay":True,"ack_no_delay":False},
       "fast":{"nodelay":False,"interval_ms":30,"resend":2,"congestion_control":False,"write_delay":True,"ack_no_delay":False},
       "fast2":{"nodelay":True,"interval_ms":20,"resend":2,"congestion_control":False,"write_delay":False,"ack_no_delay":True},
       "fast3":{"nodelay":True,"interval_ms":10,"resend":2,"congestion_control":False,"write_delay":False,"ack_no_delay":True}}
fec.update(speed[speed_mode])
fec["tuner"]={"mode":fec_tuner,"min_buffer_bytes":524288,"max_buffer_bytes":16777216,
               "min_window_bytes":524288,"max_window_bytes":16777216,"memory_budget_mb":int(budget)}
entry={"addr":f"{local}:{port}" if role=="server" else f"{peer}:{port}",
       "transport":"fec-raw-gaming","connection_pool":1,"raw":raw,"fec":fec}
base["listeners" if role=="server" else "paths"]=[entry]
with open(conf,"w") as f: json.dump(base,f,indent=2)
with open(conf+".pf.json","w") as f: json.dump({"mappings":mappings,"protocols":["tcp","udp"] if fw_proto=='both' else ["tcp"]},f,indent=2)
PYEOF
    [[ -s "$conf" && -s "${conf}.pf.json" ]] || { err "invalid FEC-RAW-GAMING port-forward configuration"; rm -f "$conf" "${conf}.pf.json"; pause; return; }
  else
    if [[ "$role" == "server" ]]; then
      port=$(ask 'tunnel port (the other server connects to this)' '38471')
      [[ "$port" =~ ^[0-9]+$ ]] && (( port >= 1 && port <= 65535 )) || { err "invalid tunnel port"; pause; return; }
      if [[ "$transport" == "parallax" && "$parallax_mode" == "packet" || "$transport" == "fec-udp" ]]; then
        if [[ "$(ask_yn 'Enable optional UDP Game mode?' 'n')" == "y" ]]; then
          game_mode=y; local game_default=$(( port < 65535 ? port + 1 : port - 1 ))
          game_port=$(ask 'GAME control/UDP port (open TCP+UDP on Iran, UDP on foreign)' "$game_default")
          [[ "$game_port" =~ ^[0-9]+$ ]] && (( game_port >= 1 && game_port <= 65535 && game_port != port )) || { err "invalid GAME port"; pause; return; }
          if [[ "$transport" == "fec-udp" ]]; then local kp; (( port <= 55535 )) && kp=$((port+10000)) || kp=$((port-1000)); (( game_port != kp )) || { err "GAME port conflicts with FEC-UDP knock port ${kp}"; pause; return; }; fi
          ezt_game_port_free "$game_port" "$role" || { err "GAME port ${game_port} is already in use on this server"; pause; return; }
          game_copies=$(ask 'GAME packet copies (1-4; more copies use more bandwidth)' '3')
          [[ "$game_copies" =~ ^[1-4]$ ]] || { err "GAME copies must be 1..4"; pause; return; }
        fi
      fi
      if [[ "$transport" == "fec-udp" || ( "$transport" == "parallax" && "$parallax_mode" == "packet" ) ]]; then ezt_speed_prompt; ezt_fec_tuner_prompt; fi
      local ss_proto="-ltn" ports_to_check="$port" check_port knock_port
      if [[ "$transport" == "fec-udp" ]]; then
        ss_proto="-lun"; if (( port <= 55535 )); then knock_port=$((port + 10000)); else knock_port=$((port - 1000)); fi; ports_to_check+=" $knock_port"
      fi
      if command -v ss >/dev/null 2>&1; then
        for check_port in $ports_to_check; do
          if ss -H "$ss_proto" 2>/dev/null | awk -v p=":${check_port}" '$4 ~ p"$" {found=1} END{exit !found}'; then
            err "${transport} port ${check_port} is already in use on this server; choose a free tunnel port"; pause; return
          fi
        done
      fi
      echo "  ${D}TCP and UDP forwards are configured independently; use LPORT=RPORT pairs.${N}"
      map_bind="$bind_host"; target_host="127.0.0.1"
      if [[ "$ip_family" == "6" ]]; then map_bind="[$bind_host]"; target_host="[::1]"; fi
      fw=$(ask 'forwards' '')
      if [[ -n "$fw" ]]; then
        maps="["; local spec lp rp first=1
        for spec in $fw; do lp="${spec%%=*}"; rp="${spec#*=}"; [[ "$lp" =~ ^[0-9]+$ && "$rp" =~ ^[0-9]+$ ]] && (( lp>=1 && lp<=65535 && rp>=1 && rp<=65535 )) || { warn "skipping '${spec}': expected valid LPORT=RPORT"; continue; }; [[ "$first" == 1 ]] || maps+=","; maps+="{\"type\":\"tcp\",\"bind\":\"${map_bind}:${lp}\",\"target\":\"${target_host}:${rp}\"}"; first=0; done; maps+="]"
      fi
      udp_fw=$(ask 'UDP forwards LPORT=RPORT (optional; space separated)' '')
      if [[ "$game_mode" == "y" && -z "$udp_fw" ]]; then err "GAME mode needs at least one UDP port forward"; pause; return; fi
      if [[ -n "$udp_fw" ]]; then
        local uspec ulp urp udp_seen=" "
        for uspec in $udp_fw; do
          ulp="${uspec%%=*}"; urp="${uspec#*=}"
          [[ "$uspec" == *=* && "$ulp" =~ ^[0-9]+$ && "$urp" =~ ^[0-9]+$ ]] && (( ulp>=1 && ulp<=65535 && urp>=1 && urp<=65535 )) || { err "invalid UDP mapping '${uspec}'; use LPORT=RPORT"; pause; return; }
          [[ "$udp_seen" != *" ${ulp} "* ]] || { err "duplicate UDP public port ${ulp}"; pause; return; }
          udp_seen+="${ulp} "
          (( ulp != port )) || { err "UDP forward port ${ulp} conflicts with the tunnel carrier port"; pause; return; }
          if [[ "$game_mode" == "y" ]]; then (( ulp != game_port )) || { err "UDP forward port ${ulp} conflicts with GAME port"; pause; return; }; fi
          if [[ "$transport" == "fec-udp" ]]; then local udp_knock; (( port <= 55535 )) && udp_knock=$((port+10000)) || udp_knock=$((port-1000)); (( ulp != udp_knock )) || { err "UDP forward port ${ulp} conflicts with FEC-UDP knock port ${udp_knock}"; pause; return; }; fi
          if [[ "$maps" == "[]" ]]; then maps="["; else maps="${maps%]},"; fi
          maps+="{\"type\":\"udp\",\"bind\":\"${map_bind}:${ulp}\",\"target\":\"${target_host}:${urp}\"}]"
        done
      fi
      python3 - "$conf" "$key" "$transport" "$port" "$maps" "$budget" "$parallax_mode" "$bind_host" "$game_mode" "$game_port" "$game_copies" "$ip_family" "$tcp_cc" "$speed_mode" "$fec_tuner" "$ram_mb" <<'PYEOF'
import json,sys,ipaddress,os
conf,key,transport,port,maps,budget,parallax_mode,bind_host,game_mode,game_port,game_copies,ip_family,tcp_cc,speed_mode,fec_tuner,ram_mb=sys.argv[1:]
parsed_maps=json.loads(maps); seen=set()
for m in parsed_maps:
    typ=str(m.get('type','tcp')).lower(); bind=str(m.get('bind','')); target=str(m.get('target',''))
    if typ not in ('tcp','udp') or not bind or not target: raise SystemExit('invalid port-forward map')
    key=(typ,bind)
    if key in seen: raise SystemExit(f'duplicate {typ.upper()} bind: {bind}')
    seen.add(key)
ram_mb=int(ram_mb)
if ram_mb < 2048: max_conn,max_streams,max_ip,max_pending=16,1024,256,64
elif ram_mb < 4096: max_conn,max_streams,max_ip,max_pending=32,2048,512,128
elif ram_mb < 8192: max_conn,max_streams,max_ip,max_pending=64,4096,1024,256
else: max_conn,max_streams,max_ip,max_pending=128,8192,2048,512
peer_cap=max(4,min(max_conn,int(budget)//8))
session_cap=max(16,min(max_conn*2,int(budget)//4))
flow_cap=max(64,min(1024,int(budget)*8))
parallax={"mode":parallax_mode,"handshake_timeout_sec":10,"max_pending":max_pending,"max_pending_per_ip":min(16,max_pending),"max_sessions":session_cap}
if parallax_mode=="packet":
    parallax.update({"lanes":3,"warmup_min":32768,"warmup_max":65536})
else:
    parallax["buffer_bytes"]=1048576
fec={"mtu":1350,"profile":"default","knock":True,"socket_buf_bytes":4194304,
     "sndwnd":1024,"rcvwnd":1024,"partial_flush_ms":10,
     "max_peers":peer_cap,"max_peers_per_ip":min(16,peer_cap),
     "tuner":{"mode":fec_tuner,"min_buffer_bytes":524288,"max_buffer_bytes":16777216,
               "min_window_bytes":524288,"max_window_bytes":16777216,"memory_budget_mb":int(budget)}}
speed={"default":{},"normal":{"nodelay":False,"interval_ms":40,"resend":2,"congestion_control":False,"write_delay":True,"ack_no_delay":False},
       "fast":{"nodelay":False,"interval_ms":30,"resend":2,"congestion_control":False,"write_delay":True,"ack_no_delay":False},
       "fast2":{"nodelay":True,"interval_ms":20,"resend":2,"congestion_control":False,"write_delay":False,"ack_no_delay":True},
       "fast3":{"nodelay":True,"interval_ms":10,"resend":2,"congestion_control":False,"write_delay":False,"ack_no_delay":True}}
fec.update(speed["fast3" if game_mode=="y" else speed_mode])
listener={"addr":f"{bind_host}:{port}" if ip_family=="4" else f"[::]:{port}","transport":transport,"connection_pool":1,"tcp_congestion":tcp_cc,"maps":parsed_maps}
if transport=="fec-udp": listener["fec"]=fec
else:
    listener["parallax"]=parallax
    if parallax_mode=="packet":
        packet_fec=dict(fec); packet_fec["knock"]=False
        listener["fec"]=packet_fec
server_addr=f"{bind_host}:{game_port}" if ip_family=="4" else f"[::]:{game_port}"
data={"mode":"server","tunnel_key":key,"tcp_congestion":tcp_cc,"heartbeat_sec":10,"dead_timeout_sec":40,
      "stream_window":128,"worker_threads":1,"memory_budget_mb":int(budget),"max_connections":max_conn,"max_streams":max_streams,
      "max_pending_handshakes":max_pending,"max_pending_per_ip":min(16,max_pending),
      "max_streams_per_ip":max_ip,"stats_interval_sec":60,"listeners":[listener]}
if game_mode=="y":
    if not (1<=int(game_port)<=65535 and int(game_port)!=int(port) and 1<=int(game_copies)<=4): raise SystemExit("invalid GAME mode")
    data["gaming"]={"control_address":server_addr,"udp_bind":server_addr,"copies":int(game_copies),"max_flows":flow_cap}
with open(conf,"w") as f: json.dump(data,f,indent=2)
PYEOF
    else
      peer=$(ask "the other server's IP (the one that listens)" '')
      port=$(ask 'its tunnel port' '38471')
      [[ "$port" =~ ^[0-9]+$ ]] && (( port >= 1 && port <= 65535 )) || { err "invalid tunnel port"; pause; return; }
      if [[ "$transport" == "parallax" && "$parallax_mode" == "packet" || "$transport" == "fec-udp" ]]; then
        if [[ "$(ask_yn 'Enable optional UDP Game mode? (must match the listening server)' 'n')" == "y" ]]; then
          game_mode=y; local game_default=$(( port < 65535 ? port + 1 : port - 1 ))
          game_port=$(ask 'GAME control/UDP port' "$game_default")
          [[ "$game_port" =~ ^[0-9]+$ ]] && (( game_port >= 1 && game_port <= 65535 && game_port != port )) || { err "invalid GAME port"; pause; return; }
          if [[ "$transport" == "fec-udp" ]]; then local kp; (( port <= 55535 )) && kp=$((port+10000)) || kp=$((port-1000)); (( game_port != kp )) || { err "GAME port conflicts with FEC-UDP knock port ${kp}"; pause; return; }; fi
          ezt_game_port_free "$game_port" "$role" || { err "GAME UDP port ${game_port} is already in use on this server"; pause; return; }
          game_copies=$(ask 'GAME packet copies (1-4; must match the server)' '3')
          [[ "$game_copies" =~ ^[1-4]$ ]] || { err "GAME copies must be 1..4"; pause; return; }
        fi
      fi
      if [[ "$transport" == "fec-udp" || ( "$transport" == "parallax" && "$parallax_mode" == "packet" ) ]]; then ezt_speed_prompt; ezt_fec_tuner_prompt; fi
      echo "  ${D}Targets this server may reach: enter every mapped RPORT as host:port; bare ports mean 127.0.0.1:PORT.${N}"
      local tg; tg=$(ask 'allowed targets' '127.0.0.1:443')
      python3 - "$conf" "$key" "$transport" "$peer" "$port" "$tg" "$budget" "$parallax_mode" "$bind_host" "$game_mode" "$game_port" "$game_copies" "$ip_family" "$tcp_cc" "$speed_mode" "$fec_tuner" "$ram_mb" <<'PYEOF'
import json,sys,ipaddress,re
conf,key,transport,peer,port,tg,budget,parallax_mode,bind_host,game_mode,game_port,game_copies,ip_family,tcp_cc,speed_mode,fec_tuner,ram_mb=sys.argv[1:]
# Accept whitespace/comma separated host:port entries and bare ports (loopback shorthand).
targets=[]
for item in re.split(r'[\s,;]+', tg.strip()):
    if not item: continue
    if item.isdigit(): item='127.0.0.1:'+item
    host,sep,pnum=item.rpartition(':')
    if not sep or not host or not pnum.isdigit() or not (1<=int(pnum)<=65535): raise SystemExit(f'invalid allowed target: {item}; use host:port or a bare port')
    if host.startswith('[') and host.endswith(']'): host=host[1:-1]
    if not re.fullmatch(r'[A-Za-z0-9_.:-]+',host): raise SystemExit(f'invalid target host: {host}')
    normalized=(f'[{host}]' if ':' in host and not host.startswith('[') else host)+':'+pnum
    if normalized not in targets: targets.append(normalized)
if not targets: targets=['127.0.0.1:443']
addr_ip=ipaddress.ip_address(peer)
if addr_ip.version != int(ip_family): raise SystemExit("peer IP family does not match the selected address family")
peer_addr=f"[{peer}]:{port}" if addr_ip.version==6 else f"{peer}:{port}"
ram_mb=int(ram_mb)
if ram_mb < 2048: max_conn,max_streams,max_ip,max_pending=16,1024,256,64
elif ram_mb < 4096: max_conn,max_streams,max_ip,max_pending=32,2048,512,128
elif ram_mb < 8192: max_conn,max_streams,max_ip,max_pending=64,4096,1024,256
else: max_conn,max_streams,max_ip,max_pending=128,8192,2048,512
peer_cap=max(4,min(max_conn,int(budget)//8))
session_cap=max(16,min(max_conn*2,int(budget)//4))
flow_cap=max(64,min(1024,int(budget)*8))
parallax={"mode":parallax_mode,"handshake_timeout_sec":10,"max_pending":max_pending,"max_pending_per_ip":min(16,max_pending),"max_sessions":session_cap}
if parallax_mode=="packet": parallax.update({"lanes":3,"warmup_min":32768,"warmup_max":65536})
else: parallax["buffer_bytes"]=1048576
fec={"mtu":1350,"profile":"default","knock":True,"socket_buf_bytes":4194304,
     "sndwnd":1024,"rcvwnd":1024,"partial_flush_ms":10,
     "max_peers":peer_cap,"max_peers_per_ip":min(16,peer_cap),
     "tuner":{"mode":fec_tuner,"min_buffer_bytes":524288,"max_buffer_bytes":16777216,
               "min_window_bytes":524288,"max_window_bytes":16777216,"memory_budget_mb":int(budget)}}
speed={"default":{},"normal":{"nodelay":False,"interval_ms":40,"resend":2,"congestion_control":False,"write_delay":True,"ack_no_delay":False},
       "fast":{"nodelay":False,"interval_ms":30,"resend":2,"congestion_control":False,"write_delay":True,"ack_no_delay":False},
       "fast2":{"nodelay":True,"interval_ms":20,"resend":2,"congestion_control":False,"write_delay":False,"ack_no_delay":True},
       "fast3":{"nodelay":True,"interval_ms":10,"resend":2,"congestion_control":False,"write_delay":False,"ack_no_delay":True}}
fec.update(speed["fast3" if game_mode=="y" else speed_mode])
path={"addr":peer_addr,"transport":transport,"connection_pool":1 if parallax_mode=="packet" else 2,"tcp_congestion":tcp_cc}
if transport=="fec-udp": path["fec"]=fec
else:
    path["parallax"]=parallax
    if parallax_mode=="packet":
        packet_fec=dict(fec); packet_fec["knock"]=False
        path["fec"]=packet_fec
local_game=f"{bind_host}:{game_port}" if ip_family=="4" else f"[::]:{game_port}"
data={"mode":"client","tunnel_key":key,"tcp_congestion":tcp_cc,"heartbeat_sec":10,"dead_timeout_sec":40,
      "stream_window":128,"worker_threads":1,"memory_budget_mb":int(budget),"max_connections":max_conn,"max_streams":max_streams,
      "max_streams_per_ip":max_ip,"stats_interval_sec":60,"allowed_targets":targets,"paths":[path]}
if game_mode=="y":
    if not (1<=int(game_port)<=65535 and int(game_port)!=int(port) and 1<=int(game_copies)<=4): raise SystemExit("invalid GAME mode")
    data["gaming"]={"control_address":peer_addr.rsplit(':',1)[0]+f":{game_port}","udp_bind":local_game,"copies":int(game_copies),"max_flows":flow_cap}
with open(conf,"w") as f: json.dump(data,f,indent=2)
PYEOF
    fi
  fi
  chmod 600 "$conf"
  if ! "$EZT_BIN" preset "$conf" "$resource_preset" --write; then
    err "Could not apply the selected ${resource_preset} preset; the original generated config was retained."
    pause; return
  fi
  chmod 600 "$conf"
  "$EZT_BIN" --config "$conf" --check || { err "config failed validation after preset application — nothing started"; pause; return; }
  if [[ "$transport" == "fec-raw-gaming" ]]; then
    command -v iptables >/dev/null 2>&1 || { err "FEC-RAW-GAMING requires iptables for per-tunnel kernel firewall/port forwarding; install iptables first"; pause; return; }
    local raw_source_port; raw_source_port=$(( port == 65535 ? 65534 : port + 1 ))
    local fw_script="${EZT_DIR}/firewall/${id}.sh"
    fw_unit="eztunnel-${id}.firewall.service"
    mkdir -p "${EZT_DIR}/firewall"
    python3 - "$fw_script" "$fw_unit" "$id" "$peer" "$port" "$raw_source_port" "$raw_if" "$tun_name" "$tun_local" "$tun_peer" "${conf}.pf.json" <<'PYEOF'
import ipaddress,sys,json,hashlib
from pathlib import Path
script,unit,name,peer,port,source,physical,tun_if,tun_local,tun_peer,pf_file=sys.argv[1:]
ipaddress.IPv4Address(peer); ipaddress.IPv4Address(tun_local); ipaddress.IPv4Address(tun_peer)
if not name or any(c not in 'abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-' for c in name): raise SystemExit('invalid tunnel name')
ports=[int(port),int(source)]
if any(not 1 <= p <= 65535 for p in ports): raise SystemExit('invalid raw firewall port')
with open(pf_file) as f: pf=json.load(f)
maps=pf.get('mappings',[]); protocols=pf.get('protocols',['tcp'])
if protocols not in (['tcp'],['tcp','udp']): raise SystemExit('invalid port-forward protocols')
for m in maps:
    if not (1 <= int(m['public']) <= 65535 and 1 <= int(m['target']) <= 65535): raise SystemExit('invalid port-forward mapping')
    if int(m['public']) in ports: raise SystemExit('forward port conflicts with raw carrier port')
# Hash gives short, deterministic, collision-resistant chain names; all rules remain tunnel-owned.
h=hashlib.sha256(name.encode()).hexdigest()[:10].upper()
nat_pre='FSP'+h; nat_post='FSO'+h; filt='FSF'+h; mangle='FSM'+h
owner='fst-pf:'+name
q=lambda x: "'"+str(x).replace("'","'\''")+"'"
lines=[
'#!/usr/bin/env bash','set -euo pipefail',
 f'PEER={q(peer)}',f'OWNER={q(owner)}',f'PHYS={q(physical)}',f'TUN={q(tun_if)}',f'LOCAL_TUN={q(tun_local)}',f'PEER_TUN={q(tun_peer)}',
 f'RAW_PORTS=({" ".join(map(str,ports))})',f'NAT_PRE={q(nat_pre)}',f'NAT_POST={q(nat_post)}',f'FILTER={q(filt)}',f'MANGLE={q(mangle)}',
 'ensure_chain(){ local table=$1 chain=$2; iptables -w -t "$table" -N "$chain" 2>/dev/null || true; }',
 'ensure_jump(){ local table=$1 parent=$2 chain=$3; shift 3; iptables -w -t "$table" -C "$parent" "$@" -j "$chain" 2>/dev/null || iptables -w -t "$table" -I "$parent" 1 "$@" -j "$chain"; }',
 'del_jump(){ local table=$1 parent=$2 chain=$3; shift 3; while iptables -w -t "$table" -C "$parent" "$@" -j "$chain" 2>/dev/null; do iptables -w -t "$table" -D "$parent" "$@" -j "$chain"; done; }',
 'del_chain(){ local table=$1 chain=$2; iptables -w -t "$table" -F "$chain" 2>/dev/null || true; iptables -w -t "$table" -X "$chain" 2>/dev/null || true; }',
 'case ${1:-start} in','start)',
 '  ensure_chain nat "$NAT_PRE"; ensure_chain nat "$NAT_POST"; ensure_chain filter "$FILTER"; ensure_chain mangle "$MANGLE"',
 '  iptables -w -t nat -F "$NAT_PRE"; iptables -w -t nat -F "$NAT_POST"; iptables -w -t filter -F "$FILTER"; iptables -w -t mangle -F "$MANGLE"',
 '  ensure_jump nat PREROUTING "$NAT_PRE" -i "$PHYS" -m comment --comment "$OWNER"',
 '  ensure_jump nat POSTROUTING "$NAT_POST" -o "$TUN" -m comment --comment "$OWNER"',
 '  ensure_jump filter FORWARD "$FILTER" -m comment --comment "$OWNER"',
 '  ensure_jump mangle FORWARD "$MANGLE" -m comment --comment "$OWNER"',
]
for proto in protocols:
    for m in maps:
        pub=int(m['public']); target=int(m['target'])
        lines += [
          f'  iptables -w -t nat -A "$NAT_PRE" -p {proto} --dport {pub} -j DNAT --to-destination "$PEER_TUN:{target}"',
          f'  iptables -w -t nat -A "$NAT_POST" -p {proto} -d "$PEER_TUN" --dport {target} -j SNAT --to-source "$LOCAL_TUN"',
          f'  iptables -w -t filter -A "$FILTER" -i "$PHYS" -o "$TUN" -p {proto} -d "$PEER_TUN" --dport {target} -m conntrack --ctstate NEW,ESTABLISHED,RELATED -j ACCEPT',
          f'  iptables -w -t filter -A "$FILTER" -i "$TUN" -o "$PHYS" -p {proto} -s "$PEER_TUN" -m conntrack --ctstate ESTABLISHED,RELATED -j ACCEPT',
        ]
        if proto == 'tcp':
            lines.append('  iptables -w -t mangle -A "$MANGLE" -o "$TUN" -p tcp --tcp-flags SYN,RST SYN -j TCPMSS --clamp-mss-to-pmtu')
        lines += [
        ]
lines += [
 '  for port in "${RAW_PORTS[@]}"; do',
 '    iptables -w -t raw -C PREROUTING -p tcp -s "$PEER" -m comment --comment "$OWNER" --dport "$port" -j CT --notrack 2>/dev/null || iptables -w -t raw -I PREROUTING -p tcp -s "$PEER" -m comment --comment "$OWNER" --dport "$port" -j CT --notrack',
 '    iptables -w -t mangle -C OUTPUT -p tcp -d "$PEER" -m comment --comment "$OWNER" --sport "$port" --tcp-flags RST RST -j DROP 2>/dev/null || iptables -w -t mangle -I OUTPUT -p tcp -d "$PEER" -m comment --comment "$OWNER" --sport "$port" --tcp-flags RST RST -j DROP',
 '  done ;;','stop)',
 '  del_jump nat PREROUTING "$NAT_PRE" -i "$PHYS" -m comment --comment "$OWNER"',
 '  del_jump nat POSTROUTING "$NAT_POST" -o "$TUN" -m comment --comment "$OWNER"',
 '  del_jump filter FORWARD "$FILTER" -m comment --comment "$OWNER"',
 '  del_jump mangle FORWARD "$MANGLE" -m comment --comment "$OWNER"',
 '  del_chain nat "$NAT_PRE"; del_chain nat "$NAT_POST"; del_chain filter "$FILTER"; del_chain mangle "$MANGLE"',
 '  for port in "${RAW_PORTS[@]}"; do',
 '    while iptables -w -t mangle -C OUTPUT -p tcp -d "$PEER" -m comment --comment "$OWNER" --sport "$port" --tcp-flags RST RST -j DROP 2>/dev/null; do iptables -w -t mangle -D OUTPUT -p tcp -d "$PEER" -m comment --comment "$OWNER" --sport "$port" --tcp-flags RST RST -j DROP; done',
 '    while iptables -w -t raw -C PREROUTING -p tcp -s "$PEER" -m comment --comment "$OWNER" --dport "$port" -j CT --notrack 2>/dev/null; do iptables -w -t raw -D PREROUTING -p tcp -s "$PEER" -m comment --comment "$OWNER" --dport "$port" -j CT --notrack; done',
 '  done ;;','*) echo "usage: firewall.sh start|stop" >&2; exit 2 ;;','esac','']
Path(script).write_text('\n'.join(lines)); Path(script).chmod(0o700)
unit_lines=["[Unit]",f"Description=FsTunnel isolated raw TCP and port-forward rules for {name}",f"Before=eztunnel-{name}.service",f"PartOf=eztunnel-{name}.service","After=network-pre.target","Wants=network-pre.target","","[Service]","Type=oneshot","RemainAfterExit=yes",f"ExecStart=/bin/bash {script} start",f"ExecStop=/bin/bash {script} stop","","[Install]",f"WantedBy=eztunnel-{name}.service",""]
Path('/etc/systemd/system/'+unit).write_text('\n'.join(unit_lines))
PYEOF
    fw_dep="Requires=${fw_unit}"$'\n'"After=${fw_unit}"
  fi
  ok "saved ${conf}"
  if [[ "$transport" == "parallax" && "$parallax_mode" == "packet" ]]; then echo "  ${D}Parallax V2 packet mode: 3 TCP lanes, KCP/FEC, independent lane recovery; per-process RAM budget ${budget} MiB.${N}"
  elif [[ "$transport" == "parallax" ]]; then echo "  ${D}Parallax Stream mode preserved; resource-scaled limits and ${budget} MiB RAM budget.${N}"
  elif [[ "$transport" == "fec-raw-gaming" ]]; then
    echo "  ${D}FEC gaming profile enabled; raw TCP-shaped IPv4 carrier + isolated TUN interface.${N}"
    echo "  ${D}Only the peer route is installed; add explicit routes for game-server IPs/subnets via this TUN.${N}"
  else echo "  ${D}FEC-UDP adaptive buffers; per-process RAM budget ${budget} MiB.${N}"; fi
  echo "  ${D}Selected preset: ${resource_preset} (select the same preset on the peer).${N}"
  echo "  ${D}TCP congestion: ${tcp_cc}.${N}"
  [[ "$transport" != "parallax" || "$parallax_mode" == "packet" ]] && echo "  ${D}KCP/FEC speed mode: ${speed_mode}; adaptive tuner: ${fec_tuner}.${N}"
  [[ "$game_mode" == "y" ]] && echo "  ${D}GAME mode: UDP port ${game_port}, ${game_copies} copies; allow TCP+UDP on Iran and UDP on foreign.${N}"
  [[ "$transport" != "fec-raw-gaming" && "$ip_family" == "6" ]] && echo "  ${D}IPv6 selected: confirm the IPv6 listener/peer firewall permits port ${port}.${N}"

  cat > "${SERVICE_DIR}/$(svc_of_ezt "$id").service" <<EOF
[Unit]
Description=FsTunnel extended transport ${id} (${transport}, ${role})
After=network-online.target
Wants=network-online.target
${fw_dep}
StartLimitIntervalSec=0
[Service]
Type=simple
ExecStartPre=-/bin/sh -c 'truncate -s 0 $(log_of_ezt "$id")'
ExecStart=${EZT_BIN} --config ${conf}
Restart=always
RestartSec=3
LimitNOFILE=1048576
StandardOutput=append:$(log_of_ezt "$id")
StandardError=append:$(log_of_ezt "$id")
[Install]
WantedBy=multi-user.target
EOF
  systemctl daemon-reload
  if [[ -n "$fw_unit" ]] && ! systemctl enable "$fw_unit" >/dev/null 2>&1; then
    err "could not enable isolated raw TCP firewall unit"; pause; return
  fi
  if ! systemctl enable --now "$(svc_of_ezt "$id")" >/dev/null 2>&1; then
    [[ -z "$fw_dep" ]] || systemctl stop "eztunnel-${id}.firewall.service" >/dev/null 2>&1 || true
    err "${id} did not start; inspect $(log_of_ezt "$id")"
    pause; return
  fi
  install_guard "$(svc_of_ezt "$id")" process "$conf"
  rebalance_eztunnel_budgets
  sleep 2
  ok "${id} (${role}/${transport}) — $(systemctl is-active "$(svc_of_ezt "$id")")"
  echo "  ${D}config: ${conf}   log: $(log_of_ezt "$id")${N}"
  pause
}

# configure_l4 wizard predicates; they read configure_l4's locals (bash dynamic scope).
# reach = how the side that dials reaches the other one in a tls/ws/wss tunnel: simple |
# cdn | spoof | cdnspoof. Direct (the Iran edge dials) offers all of them; reverse (the exit
# dials) only a CDN in front of the Iran server, from core v5.0.2 (any CDN; v5.0.1 knew only Cloudflare).
l4_has_reach(){
  [[ "$transport" != "tcpmux" && "$listens" != "1" && "$transport" != "tcpfwd" ]] || return 1
  [[ "$ldir" == "direct" ]] || [[ "$cdn_rev" == "1" && "$transport" != "tls" ]]
}
l4_cdn(){ l4_has_reach && [[ "$reach" == cdn || "$reach" == cdnspoof ]]; }
l4_spoof(){ l4_has_reach && [[ "$reach" == spoof || "$reach" == cdnspoof ]]; }
l4_tlsopt(){ [[ "$listens" != "1" && ( "$transport" == tls || "$transport" == wss || "$transport" == xhttps ) ]]; }
l4_http(){ [[ "$transport" == ws || "$transport" == wss || "$transport" == xhttp || "$transport" == xhttps ]]; }   # speaks HTTP: a CDN can proxy it
l4_xhttp(){ [[ "$transport" == xhttp || "$transport" == xhttps ]]; }
l4_is_ipv4(){
  [[ "$1" =~ ^([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})$ ]] || return 1
  local o; for o in "${BASH_REMATCH[@]:1}"; do (( 10#$o <= 255 )) || return 1; done
}
l4_is_domain(){ [[ "$1" =~ ^([A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?\.)+[A-Za-z][A-Za-z0-9-]*[A-Za-z0-9]$ ]]; }

configure_l4(){
  local side="$1" transport="${2:-tcpfwd}"   # the no-tun type: tcpfwd | tls | ws | wss
  local tls_sni="" tls_fp="chrome" _r_fp="" ws_path="" xh_path="" xh_cdn="" _r_kind="" reach="simple" cdn_domain="" cdn_rev=0
  local role; [[ "$side" == "1" ]] && role="server" || role="client"
  [[ -x "$BIN_PATH" ]] || { install_prereqs; install_core || { pause; return; }; }
  core_at_least v5.0.2 && cdn_rev=1   # reverse through any CDN: the exit asks the Iran server its IP (v5.0.2)
  echo "  ${D}(${W}b${N}${D} = back one step)${N}"
  local ldir listens=0 port peer pool algo health psk tune_profile workers swin l4hdr="" id sidename pp_gate fspecs="" lic_key lic_block="" fwd_block=""
  local _r_dir="" _r_hdr="" spoof_names="" spoof_ttl=0 spoof_strict="n" edge_ip=""
  case "$transport" in tls) _r_kind=2;; ws) _r_kind=3;; wss) _r_kind=4;; xhttp) _r_kind=5;; xhttps) _r_kind=6;; tcpmux) _r_kind=7;; *) _r_kind=1;; esac
  local step=kind
  while :; do
    case "$step" in
    kind)
      if [[ "$transport" == "tcpmux" ]]; then
        echo; echo "FsMux transport (must match on both servers)"
        echo "   ${W}1${N}) Native TCP Mux ${D}— multiplexed TCP streams (verified core transport)${N}"
        echo "  ${D}Other carriers (TLS / WS / WSS / HTTP) are not supported by this core's tcpmux mode.${N}"
        wask 'select' "${_r_kind:-1}"; (( WIZ_BACK )) && { warn "already at the first step"; continue; }
        [[ "$WIZ_VAL" == "1" ]] || { err "unsupported FsMux carrier; choose 1"; continue; }
        _r_kind=1
        transport=tcpmux
      else
        echo; echo "Carrier type (must match on both servers)"
        echo "   ${W}1${N}) tcpfwd ${D}— plain tcp carriers (optional custom header)${N}"
        echo "   ${W}2${N}) tls    ${D}— carriers inside a real TLS session${N}"
        echo "   ${W}3${N}) ws     ${D}— carriers as a WebSocket over plain HTTP${N}"
        echo "   ${W}4${N}) wss    ${D}— carriers as a WebSocket inside TLS (HTTPS, CDN-friendly)${N}"
        echo "   ${W}5${N}) xhttp  ${D}— carriers as one long HTTP POST over plain HTTP (no WebSocket)${N}"
        echo "   ${W}6${N}) xhttps ${D}— the same POST inside TLS (looks like a plain HTTPS upload, CDN-friendly)${N}"
        wask 'select' "${_r_kind:-1}"; (( WIZ_BACK )) && { warn "already at the first step"; continue; }; _r_kind="$WIZ_VAL"
        case "$_r_kind" in 2) transport=tls;; 3) transport=ws;; 4) transport=wss;; 5) transport=xhttp;; 6) transport=xhttps;; *) transport=tcpfwd;; esac
      fi
      if [[ "$transport" != "tcpfwd" ]] && ! core_at_least v4.2.3; then
        err "type ${transport} needs core v4.2.3 or newer (this server runs ${CORE_VER:-unknown}) - update the core first"
        continue
      fi
      if l4_xhttp && ! core_at_least v5.0.3; then
        err "type ${transport} needs core v5.0.3 or newer on BOTH servers (this server runs ${CORE_VER:-unknown}) - update the core first"
        continue
      fi
      hr; step=dir ;;
    dir)
      # Native tcpmux has verified direct-mode support only; force the same direction
      # on both peers rather than exposing an unverified reverse configuration.
      if [[ "$transport" == "tcpmux" ]]; then
        _r_dir=2; ldir=direct; listens=0
        if [[ "$role" == "client" ]]; then listens=1; fi
        hr; step=peerport; continue
      fi
      # tcpfwd: reverse is recommended; tls / ws / wss: direct (a CDN and sni_spoof live
      # there). The numbers stay the same either way, so both servers read alike.
      local _rec_r=" ${G}(recommended)${N}" _rec_d="              " _dir_def=1
      if [[ "$transport" != "tcpfwd" ]]; then _rec_r="              "; _rec_d=" ${G}(recommended)${N}"; _dir_def=2; fi
      echo; echo "Direction"
      echo "   ${W}1${N}) reverse${_rec_r} — Kharej dials Iran; Iran listens"
      echo "   ${W}2${N}) direct ${_rec_d} — Iran dials Kharej; Kharej listens"
      echo "  ${D}Use the same direction on both servers.${N}"
      if [[ "$transport" != "tcpfwd" && "$cdn_rev" == "1" ]]; then
        echo "  ${D}A CDN or sni_spoof is chosen on the side that dials: direct = the Iran server,${N}"
        echo "  ${D}reverse = the Kharej server (a CDN only; sni_spoof needs direct).${N}"
      elif [[ "$transport" != "tcpfwd" ]]; then
        echo "  ${D}A CDN or sni_spoof needs direct; both are chosen on the Iran server.${N}"
      fi
      wask 'select' "${_r_dir:-$_dir_def}"; (( WIZ_BACK )) && { step=kind; continue; }
      _r_dir="$WIZ_VAL"; [[ "$WIZ_VAL" == "2" ]] && ldir="direct" || ldir="reverse"
      listens=0
      if [[ "$role" == "server" && "$ldir" == "reverse" ]] || [[ "$role" == "client" && "$ldir" == "direct" ]]; then listens=1; fi
      hr
      if l4_has_reach; then step=reach; else reach=simple; step=peerport; fi ;;
    reach)
      # How the side that dials reaches the other one. A CDN proxies HTTP only (ws / wss, not
      # the raw tls type); only the Iran edge can inject, so sni_spoof is direct-only.
      local _opts=(simple) _o _i=0 _def=1 _other=Kharej
      [[ "$ldir" == "direct" ]] || _other=Iran
      [[ "$transport" != "tls" ]] && _opts+=(cdn)
      if [[ "$ldir" == "direct" ]]; then _opts+=(spoof); [[ "$transport" != "tls" ]] && _opts+=(cdnspoof); fi
      echo "How does this server reach the ${_other} server?"
      for _o in "${_opts[@]}"; do
        _i=$((_i+1)); [[ "$_o" == "$reach" ]] && _def=$_i
        case "$_o" in
          simple)   echo "   ${W}${_i}${N}) simple ${G}(recommended)${N} ${D}— straight to the ${_other} server's IP${N}";;
          cdn)      echo "   ${W}${_i}${N}) CDN                ${D}— the ${_other} server is behind a CDN (Cloudflare, ArvanCloud, ...), reached by its domain${N}";;
          spoof)    echo "   ${W}${_i}${N}) sni_spoof          ${D}— to the Kharej IP, plus a fake allowed site name to fool the filter${N}";;
          cdnspoof) echo "   ${W}${_i}${N}) CDN + sni_spoof    ${D}— through the CDN, plus a fake allowed site name to fool the filter${N}";;
        esac
      done
      [[ "$ldir" == "direct" ]] && echo "  ${D}sni_spoof is only for internet shutdowns (when just a few sites stay open). Normal tunnel: pick 1.${N}"
      wask 'select' "$_def"; (( WIZ_BACK )) && { step=dir; continue; }
      if [[ "$WIZ_VAL" =~ ^[0-9]+$ ]] && (( WIZ_VAL >= 1 && WIZ_VAL <= ${#_opts[@]} )); then reach="${_opts[WIZ_VAL-1]}"; else reach=simple; fi
      hr; step=peerport ;;
    peerport)
      if [[ "$listens" == "1" ]]; then
        l4_http && echo "  ${D}Behind a CDN use a port it proxies (Cloudflare HTTPS: 443 2053 2083 2087 2096 8443; plain HTTP: 80 8080 8880 2052 2082 2086 2095).${N}"
        if [[ "$role" == "server" ]]; then wask 'carrier listen port (Kharej dials this)' "${port:-443}"; else wask 'carrier listen port (the Iran edge dials this)' "${port:-443}"; fi
        (( WIZ_BACK )) && { step=dir; continue; }; port="$WIZ_VAL"
      elif l4_cdn; then
        local _other=Kharej _who='the Kharej exit'
        [[ "$ldir" == "direct" ]] || { _other=Iran; _who='the Iran edge'; }
        echo "  ${D}CDN: point a PROXIED (orange cloud) record of your domain at the ${_other} server's${N}"
        echo "  ${D}IP. The domain is sent as the SNI and the Host header.${N}"
        if [[ -n "$cdn_domain" ]]; then wask 'your domain on the CDN' "$cdn_domain"; else wask_req 'your domain on the CDN (e.g. tunnel.example.com)'; fi
        (( WIZ_BACK )) && { step=reach; continue; }
        l4_is_domain "$WIZ_VAL" || { err "'${WIZ_VAL}' is not a domain name - the CDN routes by your domain"; continue; }
        cdn_domain="$WIZ_VAL"
        echo "  ${D}Optional: a clean CDN edge IP to dial instead of resolving the domain on this server.${N}"
        while :; do
          wask 'CDN edge IP to dial (blank = resolve the domain)' ""
          (( WIZ_BACK )) || [[ -z "$WIZ_VAL" ]] || l4_is_ipv4 "$WIZ_VAL" && break
          err "'${WIZ_VAL}' is not an IPv4 address"
        done
        (( WIZ_BACK )) && continue; edge_ip="$WIZ_VAL"
        local _cdn_ports="443 2053 2083 2087 2096 8443" _cdn_def=443
        [[ "$transport" == "ws" || "$transport" == "xhttp" ]] && { _cdn_ports="80 8080 8880 2052 2082 2086 2095"; _cdn_def=80; }
        echo "  ${D}Use a port your CDN proxies (Cloudflare ${transport}: ${_cdn_ports}); the ${_other} server listens on the SAME port.${N}"
        wask "carrier port (${_who} listens on)" "${port:-$_cdn_def}"; (( WIZ_BACK )) && continue; port="$WIZ_VAL"
      else
        local _peer_q='peer public IP (the Iran edge)' _port_q='carrier port (the Iran edge listens on)'
        [[ "$role" == "server" ]] && { _peer_q='peer public IP (the Kharej exit)'; _port_q='carrier port (the Kharej exit listens on)'; }
        wask_req "$_peer_q"; (( WIZ_BACK )) && { l4_has_reach && step=reach || step=dir; continue; }
        l4_is_ipv4 "$WIZ_VAL" || l4_is_domain "$WIZ_VAL" || { err "'${WIZ_VAL}' is not an IP address"; continue; }
        peer="$WIZ_VAL"
        wask "$_port_q" "${port:-443}"; (( WIZ_BACK )) && { continue; }; port="$WIZ_VAL"
      fi
      step=profile ;;
    profile)
      wask 'tuning profile (fast | balance | resource | gaming)' "${tune_profile:-gaming}"; (( WIZ_BACK )) && { step=peerport; continue; }; tune_profile="$WIZ_VAL"
      step=workers ;;
    workers)
      wask 'workers (0 = auto)' "${workers:-0}"; (( WIZ_BACK )) && { step=profile; continue; }; workers="$WIZ_VAL"; [[ "$workers" =~ ^[0-9]+$ ]] || workers=0
      step=swin ;;
    swin)
      core_at_least v4.1.0 || { step=pool; continue; }   # older cores have no stream window
      local _cm _mem; _cm="$(detect_cpu_mem)"; _mem="${_cm#* }"
      echo "  ${D}stream window = how fast ONE user connection may go (MB): speed = window / ping.${N}"
      echo "  ${D}0 = auto from this box's RAM (${_mem}MB): 1GB=8, 2GB=16, 4GB=32, 8GB+=64.${N}"
      echo "  ${D}This server's value sets the speed TOWARD it (Iran = download, Kharej = upload).${N}"
      wask 'stream window MB (0 = auto)' "${swin:-0}"; (( WIZ_BACK )) && { step=workers; continue; }; swin="$WIZ_VAL"
      [[ "$swin" =~ ^[0-9]+$ && "$swin" -le 256 ]] || swin=0
      step=pool ;;
    pool)
      echo "  ${D}pool = the fixed number of carrier connections; every user is multiplexed${N}"
      echo "  ${D}over them. Set the SAME value on both servers.${N}"
      wask 'pool (carrier connections)' "${pool:-2}"; (( WIZ_BACK )) && { core_at_least v4.1.0 && step=swin || step=workers; continue; }; pool="$WIZ_VAL"; [[ "$pool" =~ ^[0-9]+$ && "$pool" -ge 1 ]] || pool=2
      step=header ;;
    header)
      if [[ "$transport" != "tcpfwd" ]]; then
        # tls / ws / wss / xhttp / xhttps open with their own handshake, never a custom header.
        l4hdr=""
        if [[ "$transport" == "tls" || "$transport" == "tcpmux" ]]; then step=tlsopt; else step=ws; fi
        continue
      fi
      echo "  ${D}header = how each carrier opens on the wire. Set the SAME on both servers.${N}"
      echo "   ${W}0${N}) none            ${D}— plain tcp${N}"
      echo "   ${W}1${N}) Header 1 ${D}— custom header${N}"
      echo "   ${W}2${N}) Header 2 ${D}— custom header 2${N}"
      echo "   ${W}3${N}) Header 3 ${D}— custom header 3${N}"
      wask 'header' "${_r_hdr:-3}"; (( WIZ_BACK )) && { step=pool; continue; }; _r_hdr="$WIZ_VAL"
      case "$_r_hdr" in 1) l4hdr="PGprotocol-NUM1";; 2) l4hdr="PGprotocol-NUM2";; 3) l4hdr="PGprotocol-NUM3";; *) l4hdr="";; esac
      step=algo ;;
    ws)
      # The HTTP wraps' request path (ws / wss: the upgrade, xhttp / xhttps: the POST).
      if l4_xhttp; then
        echo "  ${D}xhttp: each carrier is one long  POST <path>  whose body streams the data both ways.${N}"
        echo "  ${D}Set the SAME path on both servers. Anything else gets a plain 404.${N}"
        wask 'HTTP POST path' "${xh_path:-/xhttp}"; (( WIZ_BACK )) && { step=pool; continue; }; xh_path="$WIZ_VAL"
        [[ "$xh_path" == /* ]] || xh_path="/${xh_path}"
        # CDN-compatible (xhttp_cdn): a CDN buffers one endless chunked POST, so through a CDN
        # each carrier must instead be a long GET download + short bounded POST uploads. BOTH
        # servers must agree. Needs core v5.0.3+ (xhttp itself is already gated there).
        if l4_cdn; then
          xh_cdn=y
          echo "  ${D}Through a CDN, xhttp uses the two-connection CDN-compatible mode automatically (xhttp_cdn).${N}"
        elif [[ "$listens" == "1" ]]; then
          echo "  ${D}CDN-compatible mode — turn ON if the OTHER server reaches this one through a CDN${N}"
          echo "  ${D}(Cloudflare, ArvanCloud…). It MUST match the other server's choice.${N}"
          wyn 'xhttp CDN-compatible mode (the other side is behind a CDN)? (y/N)' "${xh_cdn:-n}"; (( WIZ_BACK )) && continue; xh_cdn="$WIZ_VAL"
        else
          echo "  ${D}CDN-compatible mode — a long GET download + short POST uploads instead of one endless${N}"
          echo "  ${D}POST. Only needed through a CDN; leave off for a direct xhttp tunnel. Match both servers.${N}"
          wyn 'xhttp CDN-compatible mode? (y/N)' "${xh_cdn:-n}"; (( WIZ_BACK )) && continue; xh_cdn="$WIZ_VAL"
        fi
      else
        echo "  ${D}WebSocket: each carrier opens with  GET <path>  + Upgrade: websocket.${N}"
        echo "  ${D}Set the SAME path on both servers. Anything else gets a plain 404.${N}"
        wask 'WebSocket path' "${ws_path:-/ws}"; (( WIZ_BACK )) && { step=pool; continue; }; ws_path="$WIZ_VAL"
        [[ "$ws_path" == /* ]] || ws_path="/${ws_path}"
      fi
      step=tlsopt ;;
    tlsopt)
      # The SNI and the fingerprint are read only by the side that dials: the listening side
      # answers with its own certificate. Through a CDN the SNI is the domain, so only the
      # fingerprint is left to ask.
      if ! l4_tlsopt; then
        [[ "$listens" == "1" ]] && echo "  ${D}The SNI, the Host, a CDN and sni_spoof are set on the other server (the side that dials).${N}"
        step=spoofopt; continue
      fi
      if ! l4_cdn; then
        echo "  ${D}SNI = the site name inside the REAL connection. The other server ignores it, so any${N}"
        echo "  ${D}name works - just press Enter.$(l4_spoof && echo " (The fake name for sni_spoof is asked next.)")${N}"
        wask 'SNI of the real connection' "${tls_sni:-www.cloudflare.com}"; (( WIZ_BACK )) && { l4_http && step=ws || step=pool; continue; }; tls_sni="$WIZ_VAL"
      fi
      echo "  uTLS fingerprint (the browser this server's TLS hello copies):"
      echo "   ${W}1${N}) chrome ${G}(recommended)${N}   ${W}2${N}) firefox   ${W}3${N}) safari   ${W}4${N}) edge   ${W}5${N}) ios"
      wask 'select' "${_r_fp:-1}"; (( WIZ_BACK )) && { l4_cdn && step=ws; continue; }; _r_fp="$WIZ_VAL"
      case "$_r_fp" in 2) tls_fp=firefox;; 3) tls_fp=safari;; 4) tls_fp=edge;; 5) tls_fp=ios;; *) tls_fp=chrome;; esac
      step=spoofopt ;;
    spoofopt)
      # sni_spoof: the Iran edge (the dialing side of a direct tunnel) sends one forged opening
      # carrying an ALLOWED domain before each carrier's real handshake.
      l4_spoof || { step=algo; continue; }
      echo "  ${B}sni_spoof - the FAKE name${N}"
      echo "  ${D}Before each connection this server first sends a fake packet with an ALLOWED site name.${N}"
      echo "  ${D}The filter reads that name and lets the connection through; your server throws the${N}"
      echo "  ${D}fake packet away, and the real connection then follows as usual.${N}"
      echo "  ${D}Give sites that stay OPEN during a shutdown$(l4_cdn && echo " and are on the SAME CDN as your domain").${N}"
      echo "  ${D}Several: comma separated - each connection takes the next one.${N}"
      wask 'fake allowed site name(s)' "${spoof_names:-www.speedtest.net}"
      (( WIZ_BACK )) && { l4_tlsopt && step=tlsopt || step=ws; continue; }; spoof_names="$WIZ_VAL"
      echo "  ${D}TTL of the fake packet. 0 = normal (recommended). 6-12 = it dies on the way, before${N}"
      echo "  ${D}reaching your server (only if the filter sits close to this server).${N}"
      wask 'fake packet TTL' "${spoof_ttl:-0}"; (( WIZ_BACK )) && { continue; }; spoof_ttl="$WIZ_VAL"; [[ "$spoof_ttl" =~ ^[0-9]+$ && "$spoof_ttl" -ge 0 && "$spoof_ttl" -le 255 ]] || spoof_ttl=0
      echo "  ${D}If sending the fake packet fails: n = connect without it (recommended), y = drop that connection.${N}"
      wyn 'strict: drop a connection whose fake packet failed? (y/N)' "${spoof_strict:-n}"; (( WIZ_BACK )) && { continue; }; spoof_strict="$WIZ_VAL"
      step=algo ;;
    algo)
      # tls / wss / xhttps: the TLS already protects the wire, so the default is none (the PSK
      # still authenticates the carriers and the license). tcpfwd / ws / xhttp: aes-256-gcm.
      local algo_def="aes-256-gcm"
      if [[ "$transport" == "tls" || "$transport" == "wss" || "$transport" == "xhttps" ]]; then
        algo_def="none"
        echo "  ${D}none = no second encryption on the data (the TLS already covers it). The PSK${N}"
        echo "  ${D}still authenticates the carriers and the license. Set the SAME on both servers.${N}"
      else
        echo "  ${D}none = the user data crosses the wire unencrypted (the PSK still authenticates${N}"
        echo "  ${D}the carriers and the license). Set the SAME on both servers.${N}"
      fi
      wask 'encryption (aes-256-gcm | chacha20-poly1305 | none)' "${algo:-$algo_def}"
      if (( WIZ_BACK )); then
        if l4_spoof; then step=spoofopt
        elif l4_tlsopt; then step=tlsopt
        elif l4_http; then step=ws
        elif [[ "$transport" == "tcpfwd" ]]; then step=header
        else step=pool; fi
        continue
      fi
      algo="$WIZ_VAL"
      case "$algo" in aes-256-gcm|chacha20-poly1305|none) ;; *) algo="$algo_def";; esac
      if [[ "$algo" == "none" ]] && ! core_at_least v4.2.3; then
        err "encryption none needs core v4.2.3 or newer - update the core first"; algo=""; continue
      fi
      step=health ;;
    health)
      [[ "$side" == "1" ]] && sidename="iran" || sidename="kharej"
      wask 'health port (also names the service)' "${health:-1234}"; (( WIZ_BACK )) && { step=algo; continue; }; health="$WIZ_VAL"; [[ -n "$health" ]] || health=1234
      id="${sidename}${health}"
      step=psk ;;
    psk)
      wask 'shared key (blank = generate)' ""; (( WIZ_BACK )) && { step=health; continue; }; psk="$WIZ_VAL"
      [[ -n "$psk" ]] || { psk="$(gen_psk)"; warn "generated key — copy it to the other server:"; echo "   ${W}${psk}${N}"; }
      step=fwdlic ;;
    fwdlic)
      if [[ "$role" == "server" ]]; then
        echo "  ${D}Ports users hit on THIS server. Each is forwarded to the SAME port on${N}"
        echo "  ${D}127.0.0.1 on Kharej (the exit). Comma-separated ok — a port, a range, or${N}"
        echo "  ${D}PORT=FARPORT (e.g.  2096,2097  or  200-300  or  8000=9000).${N}"
        fspecs=""
        wyn '  proxy_protocol — send real client IP? (y/n)' 'n'; (( WIZ_BACK )) && { step=psk; continue; }; pp_gate="$WIZ_VAL"
        [[ "$pp_gate" == "y" ]] && echo "  ${D}proxy_protocol is asked for EACH entry (default no); it is set per-port, not globally.${N}"
        while true; do
          local line; line="$(ask '  ports e.g. 2096,2097 or 200-300 (blank = done)' '')"
          [[ -z "$line" ]] && break
          local lpp="false"
          [[ "$pp_gate" == "y" && "$(ask_yn '    proxy_protocol for these? (y/n)' 'n')" == "y" ]] && lpp="true"
          local parts; IFS=',' read -ra parts <<< "$line"
          local s
          for s in "${parts[@]}"; do
            s="$(printf '%s' "$s" | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//')"
            [[ -z "$s" ]] && continue
            if [[ "$lpp" == "true" && "$s" != *proxy_protocol=* && "$s" != *pp=* ]]; then s="$s proxy_protocol=true"; fi
            fspecs="${fspecs}  \"${s}\",
"
            ok "  + ${s}"
          done
        done
        [[ -n "$fspecs" ]] || { err "an edge needs at least one forward port"; continue; }
        fwd_block="[forward]
proxy_protocol = false
ports = [
${fspecs}]
"
      else
        lic_block=""
      fi
      break ;;
    esac
  done

  mkdir -p "$(tunnel_dir "$id")" "$(dirname "$(tunnel_log "$id")")"
  local conf="$(tunnel_dir "$id")/config.toml"; touch "$(tunnel_log "$id")"; chmod 600 "$(tunnel_log "$id")"
  {
    echo "[transport]"
    echo "type = \"${transport}\""
    echo "mode = \"${role}\""
    # Through a CDN the edge dials the clean edge IP (or the domain, resolved here) and sends
    # the domain as the SNI and the Host; otherwise the Host is left to the core (= the SNI).
    if [[ "$listens" == "1" ]]; then echo "listen = \"0.0.0.0:${port}\""
    elif l4_cdn; then echo "remote = \"${edge_ip:-$cdn_domain}:${port}\""
    else echo "remote = \"${peer}:${port}\""; fi
    echo "pool_connection = ${pool}"
    [[ -n "$l4hdr" ]] && echo "l4_header = \"${l4hdr}\""
    if l4_tlsopt; then
      if l4_cdn; then echo "sni = \"${cdn_domain}\""; else echo "sni = \"${tls_sni:-www.cloudflare.com}\""; fi
      echo "tls_fingerprint = \"${tls_fp:-chrome}\""
    fi
    if [[ "$transport" == "ws" || "$transport" == "wss" ]]; then
      echo "ws_path = \"${ws_path:-/ws}\""
      l4_cdn && echo "ws_host = \"${cdn_domain}\""
    fi
    if l4_xhttp; then
      echo "xhttp_path = \"${xh_path:-/xhttp}\""
      l4_cdn && echo "xhttp_host = \"${cdn_domain}\""
      [[ "$xh_cdn" == "y" ]] && echo "xhttp_cdn = true"
    fi
    [[ "$ldir" == "direct" ]] && echo "l4_direction = \"direct\""
    if l4_spoof; then
      echo "sni_spoof = true"
      echo "sni_spoof_names = \"${spoof_names}\""
      [[ "${spoof_ttl:-0}" != "0" ]] && echo "sni_spoof_ttl = ${spoof_ttl}"
      [[ "$spoof_strict" == "y" ]] && echo "sni_spoof_strict = true"
    fi
    echo ""
    echo "[tun]"
    echo "health_port = ${health}"
    echo ""
    echo "[security]"
    if [[ "$algo" == "none" ]]; then
      echo "# encryption none: the user data is not sealed again; the PSK below still"
      echo "# authenticates the carriers and the license."
      echo "enable_encryption = false"
    else
      echo "enable_encryption = true"
      echo "algorithm = \"${algo}\""
    fi
    echo "psk = \"${psk}\""
    echo ""
    if [[ -n "$lic_block" ]]; then printf '%s\n' "$lic_block"; fi
    echo "[health]"
    echo "heartbeat_interval = 10"
    echo "heartbeat_timeout = 25"
    echo ""
    echo "[tuning]"
    echo "auto_tuning = true"
    echo "profile = \"${tune_profile}\""
    echo "workers = ${workers}"
    echo "stream_window = ${swin:-0}"
    echo ""
    echo "[logging]"
    echo "level = \"info\""
    if [[ -n "$fwd_block" ]]; then echo ""; printf '%s\n' "$fwd_block"; fi
  } > "$conf"
  ok "saved ${conf}"

  cat > "${SERVICE_DIR}/$(svc_of "$id").service" <<EOF
[Unit]
Description=fstunnel ${id} (${transport}/${role})
After=network-online.target
Wants=network-online.target
StartLimitIntervalSec=0
[Service]
Type=simple
ExecStartPre=-/bin/sh -c 'truncate -s 0 $(log_of "$id")'
ExecStart=${BIN_PATH} -config ${conf}
Restart=always
RestartSec=1
RestartPreventExitStatus=78
TimeoutStopSec=10
LimitNOFILE=1048576
StandardOutput=append:$(log_of "$id")
StandardError=append:$(log_of "$id")
[Install]
WantedBy=multi-user.target
EOF
  systemctl daemon-reload
  systemctl enable --now "$(svc_of "$id")" >/dev/null 2>&1
  install_guard "$(svc_of "$id")" native "$conf"
  sleep 2
  ok "tunnel ${W}${id}${N} (${role}/${transport}, ${ldir}) — $(systemctl is-active "$(svc_of "$id")")"
  echo "  ${D}config: ${conf}   log: $(log_of "$id")${N}"
  if [[ "$ldir" == "direct" ]]; then
    echo "  ${D}direct needs core 3.21.0 or newer on BOTH servers; open port ${port} on the Kharej firewall.${N}"
  fi
  pause
}

manage_menu(){
  banner
  local core_ids=() ext_ids=() gost_ids=() pengu_ids=() dagger_ids=() ipspoof_ids=() entries=() id i=1 ch kind svc label
  mapfile -t core_ids < <(list_ids)
  mapfile -t ext_ids < <(list_ezt_ids)
  mapfile -t gost_ids < <(list_gost_ids)
  mapfile -t pengu_ids < <(list_pengu_ids)
  mapfile -t dagger_ids < <(list_dagger_ids)
  mapfile -t ipspoof_ids < <(ipspoof_list_ids)
  for id in "${core_ids[@]}"; do entries+=("core:$id"); done
  for id in "${ext_ids[@]}"; do entries+=("ext:$id"); done
  for id in "${gost_ids[@]}"; do entries+=("gost:$id"); done
  for id in "${pengu_ids[@]}"; do entries+=("pengu:$id"); done
  for id in "${dagger_ids[@]}"; do entries+=("dagger:$id"); done
  for id in "${ipspoof_ids[@]}"; do entries+=("ipspoof:$id"); done
  if [[ ${#entries[@]} -eq 0 ]]; then warn "no tunnels installed"; pause; return 1; fi
  echo "Installed tunnels:"; hr
  for id in "${entries[@]}"; do
    kind="${id%%:*}"; id="${id#*:}"
    case "$kind" in core) svc="$(svc_of "$id")";; ext) svc="$(svc_of_ezt "$id")";; gost) svc="$(svc_of_gost "$id")";; pengu) svc="$(svc_of_pengu "$id")";; dagger) svc="$(svc_of_dagger "$id")";; ipspoof) svc="$(ipspoof_svc_of "$id")";; esac
    printf '  %s) %s  (%s)  %s\n' "$i" "$id" "$([[ "$kind" == core ]] && echo native || echo extended)" "$(systemctl is-active "$svc" 2>/dev/null || echo unknown)"
    ((i++))
  done
  ch="$(ask 'select (0 to return)' '0')"
  [[ "$ch" =~ ^[0-9]+$ && "$ch" -ge 1 && "$ch" -le ${#entries[@]} ]] || return 1
  kind="${entries[$((ch-1))]%%:*}"
  id="${entries[$((ch-1))]#*:}"
  if [[ "$kind" == "core" ]]; then
    svc="$(svc_of "$id")"
    while true; do
      banner
      echo "Manage tunnel ${W}${id}${N}  (${G}$(systemctl is-active "$svc" 2>/dev/null)${N})"; hr
      echo "  ${W}1${N}) Remove this tunnel"
      echo "  ${W}2${N}) Restart this tunnel"
      echo "  ${W}3${N}) View service logs"
      echo "  ${W}4${N}) View service status"
      echo "  ${W}0${N}) Back"
      hr
      case "$(ask 'choose' '')" in
        1) systemctl disable --now "$svc" 2>/dev/null; remove_guard "$svc"; rm_icmp_rule "$id"; find "${SERVICE_DIR}" -maxdepth 1 -name "${svc}.service" -delete; rm -rf -- "${SERVICE_DIR}/${svc}.service.d" "$(tunnel_dir "$id")" "${TUNNEL_LOG_DIR}/native/${id}"; find "$INSTALL_DIR" -maxdepth 1 \( -name "${id}.toml" -o -name "${id}.yaml" -o -name "${id}.log" \) -delete; systemctl daemon-reload; ok "removed ${id}"; pause; return ;;
        2) systemctl restart "$svc"; ok "restarted"; pause ;;
        3) view_logs "$id" "$svc" ;;
        4) systemctl status "$svc" --no-pager -l 2>&1 | head -20; pause ;;
        0) return ;;
      esac
    done
  elif [[ "$kind" == "dagger" ]]; then
    svc="$(svc_of_dagger "$id")"
    while true; do
      banner
      echo "Manage transport ${W}${id}${N}  (${G}$(systemctl is-active "$svc" 2>/dev/null)${N})"; hr
      echo "  ${W}1${N}) Remove this tunnel"
      echo "  ${W}2${N}) Restart this tunnel"
      echo "  ${W}3${N}) View service logs"
      echo "  ${W}4${N}) View service status"
      echo "  ${W}5${N}) Edit tunnel config"
      echo "  ${W}0${N}) Back"
      case "$(ask 'choose' '')" in
        1) systemctl disable --now "$svc" 2>/dev/null || true; rm -f "${SERVICE_DIR}/${svc}.service" "/etc/fstunnel/daggerconnect/fstunnel-dc-${id}.json" "/etc/fstunnel/daggerconnect/fstunnel-dc-${id}.yaml" "/etc/fstunnel/daggerconnect/tls/fstunnel-dc-${id}.crt" "/etc/fstunnel/daggerconnect/tls/fstunnel-dc-${id}.key" "/etc/letsencrypt/renewal-hooks/deploy/fstunnel-daggerconnect-fstunnel-dc-${id}.sh"; systemctl daemon-reload; ok "removed ${id}"; pause; return ;;
        2) systemctl restart "$svc" && ok "restart requested" || err "restart failed"; pause ;;
        3) journalctl -u "$svc" -n 120 --no-pager; pause ;;
        4) systemctl status "$svc" --no-pager -l | head -30; pause ;;
        5) local _cfg="/etc/fstunnel/daggerconnect/fstunnel-dc-${id}.json"; [[ -f "$_cfg" ]] || _cfg="/etc/fstunnel/daggerconnect/fstunnel-dc-${id}.yaml"; [[ -f "$_cfg" ]] && ${EDITOR:-nano} "$_cfg" || warn "Config not found"; pause ;;
        0) return ;;
      esac
    done
  elif [[ "$kind" == "ext" ]]; then
    svc="$(svc_of_ezt "$id")"
    while true; do
      banner
      echo "Manage tunnel ${W}${id}${N}  (${G}$(systemctl is-active "$svc" 2>/dev/null)${N})"; hr
      echo "  ${W}1${N}) Remove this tunnel"
      echo "  ${W}2${N}) Restart this tunnel"
      echo "  ${W}3${N}) View service logs"
      echo "  ${W}4${N}) View service status"
      echo "  ${W}0${N}) Back"
      hr
      case "$(ask 'choose' '')" in
        1) systemctl disable --now "$svc" 2>/dev/null; remove_guard "$svc"; systemctl disable --now "eztunnel-${id}.firewall.service" 2>/dev/null || true; rm -f "${SERVICE_DIR}/${svc}.service" "${SERVICE_DIR}/eztunnel-${id}.firewall.service" "${EZT_CONF_DIR}/${id}.json" "${EZT_CONF_DIR}/${id}.json.pf.json" "$(log_of_ezt "$id")" "${EZT_DIR}/firewall/${id}.sh"; rm -rf "${SERVICE_DIR}/${svc}.service.d"; systemctl daemon-reload; ok "removed ${id} and its isolated monitor/firewall"; pause; return ;;
        2) systemctl restart "$svc"; ok "restarted"; pause ;;
        3) local lf; lf="$(log_of_ezt "$id")"; if [[ -f "$lf" ]]; then tail -n 100 -F "$lf"; else journalctl -u "$svc" -n 80 --no-pager; pause; fi ;;
        4) systemctl status "$svc" --no-pager -l 2>&1 | head -20; pause ;;
        0) return ;;
      esac
    done
  elif [[ "$kind" == "pengu" ]]; then
    svc="$(svc_of_pengu "$id")"
    local pcfg="/root/fstunnel/pengu/${id}.toml"
    while true; do
      banner
      echo "Manage tunnel ${W}${id}${N}  (${G}$(systemctl is-active "$svc" 2>/dev/null)${N})"; hr
      echo "  ${W}1${N}) Remove this tunnel only"
      echo "  ${W}2${N}) Restart this tunnel"
      echo "  ${W}3${N}) View service logs"
      echo "  ${W}4${N}) View service status"
      echo "  ${W}5${N}) Edit config"
      echo "  ${W}0${N}) Back"
      case "$(ask 'choose' '')" in
        1) systemctl disable --now "$svc" 2>/dev/null || true; rm -f "${SERVICE_DIR}/${svc}.service" "$pcfg" "/root/fstunnel/pengu/${id}.log"; systemctl daemon-reload; ok "removed extended tunnel ${id} only"; pause; return ;;
        2) systemctl restart "$svc"; ok "restart requested"; pause ;;
        3) journalctl -u "$svc" -n 100 --no-pager; pause ;;
        4) systemctl status "$svc" --no-pager -l | head -30; pause ;;
        5) [[ -f "$pcfg" ]] && ${EDITOR:-nano} "$pcfg" || warn "Config not found"; pause ;;
        0) return ;;
      esac
    done
  elif [[ "$kind" == "ipspoof" ]]; then
    ipspoof_manage_one "$id"
    return
  else
    svc="$(svc_of_gost "$id")"
    while true; do
      banner
      echo "Manage FsMux ${W}${id}${N}  (${G}$(systemctl is-active "$svc" 2>/dev/null)${N})"; hr
      echo "  ${W}1${N}) Remove this tunnel"
      echo "  ${W}2${N}) Restart this tunnel"
      echo "  ${W}3${N}) View service logs"
      echo "  ${W}4${N}) View service status"
      echo "  ${W}0${N}) Back"
      hr
      case "$(ask 'choose' '')" in
        1) systemctl disable --now "$svc" 2>/dev/null; remove_guard "$svc"; rm -f "${SERVICE_DIR}/${svc}.service" "${GOST_CONF_DIR}/${id}.json" "${GOST_CONF_DIR}/${id}-server.crt" "${GOST_CONF_DIR}/${id}-server.key" "${GOST_CONF_DIR}/${id}-peer-ca.crt" "$(log_of_gost "$id")"; rm -rf "${SERVICE_DIR}/${svc}.service.d"; systemctl daemon-reload; ok "removed ${id} and its isolated monitor"; pause; return ;;
        2) systemctl restart "$svc"; ok "restarted"; pause ;;
        3) local lf; lf="$(log_of_gost "$id")"; if [[ -f "$lf" ]]; then tail -n 100 -F "$lf"; else journalctl -u "$svc" -n 80 --no-pager; pause; fi ;;
        4) systemctl status "$svc" --no-pager -l 2>&1 | head -20; pause ;;
        0) return ;;
      esac
    done
  fi
}

fmt_dur(){
  local s=$1 d h m; d=$((s/86400)); h=$((s%86400/3600)); m=$((s%3600/60)); s=$((s%60))
  if ((d)); then echo "${d}d ${h}h"; elif ((h)); then echo "${h}h ${m}m"; elif ((m)); then echo "${m}m ${s}s"; else echo "${s}s"; fi
}
stop_reason(){
  local lf line
  lf="$(systemctl cat "$1" 2>/dev/null | sed -n 's/^StandardOutput=[a-z]*://p' | tail -1)"
  if [[ -f "$lf" ]]; then line="$(tail -n 500 "$lf" | awk '/──────/{s=""} /⛔/{s=$0} END{print s}')"
  else line="$(journalctl -u "$1" -n 500 --no-pager -o cat 2>/dev/null | awk '/──────/{s=""} /⛔/{s=$0} END{print s}')"; fi
  [[ -n "$line" ]] || return 0
  line="${line#*⛔}"; line="${line%% — *}"
  echo "${line# }"
}
status_all(){
  banner
  local ids=(); mapfile -t ids < <(list_ids)
  local ezids=(); mapfile -t ezids < <(list_ezt_ids)
  local gids=(); mapfile -t gids < <(list_gost_ids)
  local pengu_status_ids=(); mapfile -t pengu_status_ids < <(list_pengu_ids)
  local dagger_status_ids=(); mapfile -t dagger_status_ids < <(list_dagger_ids)
  local ipspoof_status_ids=(); mapfile -t ipspoof_status_ids < <(ipspoof_list_ids)
  [[ ${#ids[@]} -gt 0 || ${#ezids[@]} -gt 0 || ${#gids[@]} -gt 0 || ${#pengu_status_ids[@]} -gt 0 || ${#dagger_status_ids[@]} -gt 0 || ${#ipspoof_status_ids[@]} -gt 0 ]] || { warn "no tunnels"; pause; return; }
  if [[ ${#dagger_status_ids[@]} -gt 0 ]]; then
    echo "${W}Advanced transport status${N}"; hr
    local did dsvc dstate dtransport
    for did in "${dagger_status_ids[@]}"; do
      dsvc="$(svc_of_dagger "$did")"; dstate="$(systemctl is-active "$dsvc" 2>/dev/null || true)"
      dtransport="$(python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); print(d.get("transport", (d.get("paths") or d.get("listeners") or [{}])[0].get("transport","unknown")))' "/etc/fstunnel/daggerconnect/fstunnel-dc-${did}.json" 2>/dev/null || echo configured)"
      printf '  %-18s %-12s %s\n' "$did" "${dstate:-unknown}" "$dtransport"
    done
    echo
  fi
  if [[ ${#ids[@]} -gt 0 ]]; then
  echo "${W}Tunnel status${N}"; hr
  local id
  for id in "${ids[@]}"; do
    local svc cf tn tunip h js st alive peers transport up why iface peer lport
    svc="$(svc_of "$id")"; cf="$(conf_of "$id")"
    tn="$(sed -n -e 's/^ *name *= *"\([^"]*\)".*/\1/p' -e 's/.*name: *\([A-Za-z0-9_-]*\).*/\1/p' "$cf" 2>/dev/null | head -1)"
    tunip="$(ip -br addr show "${tn:-peng$id}" 2>/dev/null | awk '{print $3}')"
    h="$(sed -n -e 's/^health_port *= *\([0-9][0-9]*\).*/127.0.0.1:\1/p' -e 's/.*listen: *"\(127[^"]*\)".*/\1/p' "$cf" 2>/dev/null | head -1)"
    st="$(systemctl is-active "$svc" 2>/dev/null)"
    js=""; [[ "$st" == "active" && -n "$h" ]] && js="$(curl -s --max-time 2 "http://${h}/health" 2>/dev/null)"
    alive="$(sed -n 's/.*"alive":\([a-z]*\).*/\1/p' <<<"$js")"
    peers="$(sed -n 's/.*"peers":\([0-9]*\).*/\1/p' <<<"$js")"
    transport="$(sed -n 's/.*"transport":"\([^"]*\)".*/\1/p' <<<"$js")"
    up="$(sed -n 's/.*"uptime_s":\([0-9]*\).*/\1/p' <<<"$js")"
    case "$st" in
      active)
        printf '  %s%-14s%s %s● running%s   %s\n' "$W" "$id" "$N" "$G" "$N" "${D}${transport}${N}"
        if [[ -z "$js" ]]; then
          # Core v5.0.1+: a failed license / core check holds the next start (it never stops
          # for good); the reason is the last ⛔ line since the last full start.
          why="$(stop_reason "$svc")"
          if [[ -n "$why" ]]; then printf '      %-12s %s\n' "connection" "${Y}waiting to check again${N} — ${why}"
          else printf '      %-12s %s\n' "connection" "${Y}starting…${N}"; fi
        elif [[ "$alive" == "true" ]]; then
          printf '      %-12s %s\n' "connection" "${G}connected${N} · ${peers} carrier$([[ "$peers" == 1 ]] || echo s)"
        else
          printf '      %-12s %s\n' "connection" "${R}not connected${N} — waiting for the other server"
        fi
        [[ -n "$up" ]] && printf '      %-12s %s\n' "uptime" "$(fmt_dur "$up")"
        ;;
      activating)
        printf '  %s%-14s%s %s◌ starting%s\n' "$W" "$id" "$N" "$Y" "$N" ;;
      *)
        printf '  %s%-14s%s %s○ stopped%s\n' "$W" "$id" "$N" "$R" "$N"
        why="$(stop_reason "$svc")"
        [[ -n "$why" ]] && printf '      %-12s %s\n' "reason" "$why"
        case "$why" in
          *"times in a row"*|*"the proof is for"*)
            printf '      %-12s %s\n' "fix" "correct the license, then menu 2 → Restart this tunnel" ;;
          *)
            if au_enabled; then printf '      %-12s %s\n' "" "${D}auto core update is ON: it is started again within a minute${N}"
            elif [[ "$why" == *"older than the required minimum"* ]]; then printf '      %-12s %s\n' "fix" "update the core on the other server, then menu 2 → Restart this tunnel"
            else printf '      %-12s %s\n' "fix" "menu 2 → Restart this tunnel"; fi ;;
        esac
        ;;
    esac
    peer="$(_peer_ip "$cf")"
    if [[ -z "$peer" ]]; then
      # A listener with no configured remote: show whoever is actually connected to the
      # carrier listen port (an established TCP carrier: tcp tun / tcpfwd / tls / ws / wss /
      # xhttp). Raw icmp/ipip/gre carry dst_ip in the config, so they never reach here.
      lport="$(sed -n 's/^ *listen *= *"[^"]*:\([0-9][0-9]*\)".*/\1/p' "$cf" 2>/dev/null | head -1)"
      [[ -n "$lport" ]] && peer="$(ss -tnH "sport = :${lport}" 2>/dev/null | awk '$1=="ESTAB"{print $5}' | sed 's/:[0-9]*$//' | sort -u | paste -sd, -)"
    fi
    [[ -n "$peer" ]] && printf '      %-12s %s\n' "peer IP" "$peer"
    # The tun device name — only for an L3 (tun) tunnel, where the interface exists.
    iface="${tn:-peng$id}"
    ip link show "$iface" &>/dev/null && printf '      %-12s %s\n' "interface" "$iface"
    [[ -n "$tunip" ]] && printf '      %-12s %s\n' "tunnel IP" "$tunip"
    echo
  done
  fi
  if [[ ${#ezids[@]} -gt 0 ]]; then
    echo "${W}FsTunnel extended transports${N}"; hr
    local eid esvc ecf est etr
    for eid in "${ezids[@]}"; do
      esvc="$(svc_of_ezt "$eid")"; ecf="${EZT_CONF_DIR}/${eid}.json"
      est="$(systemctl is-active "$esvc" 2>/dev/null)"
      etr="$(python3 -c "import json,sys; d=json.load(open(sys.argv[1])); l=(d.get('listeners') or d.get('paths') or [{}])[0]; print(l.get('transport','tcp'))" "$ecf" 2>/dev/null)"
      etr="$(advanced_transport_label "$etr")"
      case "$est" in
        active)     printf '  %s%-14s%s %s● running%s   %s\n' "$W" "$eid" "$N" "$G" "$N" "${D}${etr}${N}" ;;
        activating) printf '  %s%-14s%s %s◌ starting%s\n' "$W" "$eid" "$N" "$Y" "$N" ;;
        *)          printf '  %s%-14s%s %s○ stopped%s\n' "$W" "$eid" "$N" "$R" "$N" ;;
      esac
    done
    echo
  fi
  if [[ ${#gids[@]} -gt 0 ]]; then
    echo "${W}FsTunnel multiplex transports${N}"; hr
    local gid gsvc gconf gtransport gst
    for gid in "${gids[@]}"; do
      gsvc="$(svc_of_gost "$gid")"; gconf="${GOST_CONF_DIR}/${gid}.json"; gst="$(systemctl is-active "$gsvc" 2>/dev/null)"
      gtransport="$(python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); s=(d.get("services") or [{}])[0]; n=(((d.get("chains") or [{}])[0].get("hops") or [{}])[0].get("nodes") or [{}])[0]; print((n.get("dialer") or {}).get("type") or (s.get("listener") or {}).get("type","unknown"))' "$gconf" 2>/dev/null)"
      case "$gst" in
        active) printf '  %s%-14s%s %s● running%s   %s\n' "$W" "$gid" "$N" "$G" "$N" "${D}${gtransport}${N}" ;;
        activating) printf '  %s%-14s%s %s◌ starting%s\n' "$W" "$gid" "$N" "$Y" "$N" ;;
        *) printf '  %s%-14s%s %s○ stopped%s\n' "$W" "$gid" "$N" "$R" "$N" ;;
      esac
    done
    echo
  fi
  if [[ ${#pengu_status_ids[@]} -gt 0 ]]; then
    echo "${W}Extended tunnels${N}"; hr
    local pid psvc pst ptr
    for pid in "${pengu_status_ids[@]}"; do
      psvc="$(svc_of_pengu "$pid")"; pst="$(systemctl is-active "$psvc" 2>/dev/null)"
      ptr="$(sed -n 's/^[[:space:]]*transport:[[:space:]]*\([A-Za-z0-9_-]*\).*/\1/p' "/root/fstunnel/pengu/${pid}.toml" 2>/dev/null | head -1)"
      printf '  %s%-14s%s %s   %s\n' "$W" "$pid" "$N" "$pst" "${ptr:-configured}"
    done
    echo
  fi
  if [[ ${#ipspoof_status_ids[@]} -gt 0 ]]; then
    echo "${W}IP Spoof tunnels${N}"; hr
    ipspoof_status
    echo
  fi
  pause
}

update_core(){ banner; warn "Pinned offline v5.4.1 core. Upgrade with a newly reviewed bundle on BOTH peers."; pause; }

update_script(){ banner; warn "Use install.sh from a newly reviewed offline bundle."; pause; }
AU_UNIT="fstunnel-core-autoupdate"
AU_SCRIPT="${INSTALL_DIR}/autoupdate.sh"
AU_LOG="${INSTALL_DIR}/autoupdate.log"
KP_UNIT="fstunnel-tunnel-keeper"
KP_SCRIPT="${INSTALL_DIR}/keeper.sh"
KP_LOG="${INSTALL_DIR}/keeper.log"
au_enabled(){ systemctl is-enabled "${AU_UNIT}.timer" >/dev/null 2>&1; }
au_write_script(){ return 1; }

kp_install(){
  mkdir -p "$INSTALL_DIR"
  cat > "$KP_SCRIPT" <<'KPS'
LOG=/root/fstunnel/keeper.log
log(){ echo "$(date '+%F %T') $*" >> "$LOG"; tail -n 200 "$LOG" > "$LOG.tmp" 2>/dev/null && mv -f "$LOG.tmp" "$LOG"; }
exec 9>/run/fstunnel-tunnel-keeper.lock; flock -n 9 || exit 0
flock -n /run/fstunnel-core-autoupdate.lock true 2>/dev/null || exit 0
license_stop(){
  local lf last
  lf="$(systemctl cat "$1" 2>/dev/null | sed -n 's/^StandardOutput=[a-z]*://p' | tail -1)"
  if [ -f "$lf" ]; then last="$(tail -n 500 "$lf" | awk '/──────/{s=""} /⛔/{s=$0} END{print s}')"
  else last="$(journalctl -u "$1" -n 500 --no-pager -o cat 2>/dev/null | awk '/──────/{s=""} /⛔/{s=$0} END{print s}')"; fi
  case "$last" in *"times in a row"*|*"the proof is for"*) return 0;; esac
  return 1
}
for u in $(systemctl list-unit-files --type=service --no-legend 'fstunnel-*.service' 2>/dev/null | awk '$2=="enabled"{print $1}'); do
  case "$(systemctl show -p ActiveState --value "$u" 2>/dev/null)" in active|activating|reloading|deactivating) continue;; esac
  license_stop "$u" && continue
  systemctl reset-failed "$u" 2>/dev/null
  n="${u%.service}"; n="${n#fstunnel-}"
  if systemctl start "$u" 2>/dev/null; then log "${n} was not running — started it again"
  else log "${n} is not running and could not be started"; fi
done
KPS
  chmod 755 "$KP_SCRIPT"
  if [[ ! -f "${SERVICE_DIR}/${KP_UNIT}.service" || ! -f "${SERVICE_DIR}/${KP_UNIT}.timer" ]]; then
    cat > "${SERVICE_DIR}/${KP_UNIT}.service" <<EOF
[Unit]
Description=fstunnel tunnel keeper (starts a stopped tunnel again)
[Service]
Type=oneshot
ExecStart=/bin/bash ${KP_SCRIPT}
EOF
    cat > "${SERVICE_DIR}/${KP_UNIT}.timer" <<EOF
[Unit]
Description=fstunnel tunnel keeper (every minute)
[Timer]
OnBootSec=2min
OnUnitActiveSec=1min
AccuracySec=5s
[Install]
WantedBy=timers.target
EOF
    systemctl daemon-reload
  fi
  systemctl is-enabled "${KP_UNIT}.timer" >/dev/null 2>&1 || systemctl enable --now "${KP_UNIT}.timer" >/dev/null 2>&1
}
au_enable(){ warn "Automatic vendor updates are disabled for this pinned offline bundle."; return 1; }

au_disable(){
  systemctl disable --now "${AU_UNIT}.timer" "${KP_UNIT}.timer" >/dev/null 2>&1
  rm -f "${SERVICE_DIR}/${AU_UNIT}.timer" "${SERVICE_DIR}/${AU_UNIT}.service" "$AU_SCRIPT" "${INSTALL_DIR}/autoupdate.failed" \
        "${SERVICE_DIR}/${KP_UNIT}.timer" "${SERVICE_DIR}/${KP_UNIT}.service" "$KP_SCRIPT"
  systemctl daemon-reload
}
auto_update_menu(){ banner; warn "Upgrade with a newly reviewed offline bundle on both peers."; pause; }

remove_core(){
  banner
  if [[ "$(ask_yn 'remove ALL tunnels + core? (y/n)' 'n')" == "y" ]]; then
    au_disable
    local id qcfg qid
    for id in $(list_ids); do
      systemctl disable --now "$(svc_of "$id")" 2>/dev/null
      remove_guard "$(svc_of "$id")"
      rm_icmp_rule "$id"
      rm -f "${SERVICE_DIR}/$(svc_of "$id").service"
      rm -rf "${SERVICE_DIR}/$(svc_of "$id").service.d"
    done
    for id in $(list_gost_ids); do
      systemctl disable --now "$(svc_of_gost "$id")" 2>/dev/null
      remove_guard "$(svc_of_gost "$id")"
      rm -f "${SERVICE_DIR}/$(svc_of_gost "$id").service"
      rm -rf "${SERVICE_DIR}/$(svc_of_gost "$id").service.d"
    done
    for id in $(list_ezt_ids); do
      systemctl disable --now "$(svc_of_ezt "$id")" 2>/dev/null
      remove_guard "$(svc_of_ezt "$id")"
      rm -f "${SERVICE_DIR}/$(svc_of_ezt "$id").service" "${EZT_CONF_DIR}/${id}.json" "${EZT_CONF_DIR}/${id}.json.pf.json" "${EZT_DIR}/firewall/${id}.sh"
      rm -rf "${SERVICE_DIR}/$(svc_of_ezt "$id").service.d"
    done
    for id in $(list_dagger_ids); do
      local dsvc; dsvc="$(svc_of_dagger "$id")"
      systemctl disable --now "$dsvc" 2>/dev/null || true
      rm -f "${SERVICE_DIR}/${dsvc}.service" "/etc/fstunnel/daggerconnect/${dsvc}.json" "/etc/fstunnel/daggerconnect/${dsvc}.yaml" "/etc/fstunnel/daggerconnect/tls/${dsvc}.crt" "/etc/fstunnel/daggerconnect/tls/${dsvc}.key" "/etc/letsencrypt/renewal-hooks/deploy/fstunnel-daggerconnect-${dsvc}.sh"
    done
    for id in $(ipspoof_list_ids); do
      local ipsvc; ipsvc="$(ipspoof_svc_of "$id")"
      systemctl disable --now "$ipsvc" 2>/dev/null || true
      ipspoof_rpf_release "$id"
      rm -f "${SERVICE_DIR}/${ipsvc}.service" "$(ipspoof_conf_of "$id")" "$(ipspoof_log_of "$id")" "$IPSOOF_CONF_DIR/${id}.rpfdev" "$IPSOOF_CONF_DIR/${id}.rpf-enabled"
    done
    [[ -f "$NETOPT_BACKUP" ]] && netopt_undo
    systemctl daemon-reload
    rm -rf -- "$INSTALL_DIR" "$TUNNEL_DATA_DIR" "$TUNNEL_LOG_DIR" "$IPSOOF_CONF_DIR" "$IPSOOF_LOG_DIR" "$IPSOOF_STATE_DIR" /var/lib/fstunnel/guard /etc/fstunnel/daggerconnect /var/lib/fstunnel/daggerconnect /usr/local/lib/fstunnel/daggerconnect
    rm -f /usr/local/lib/fstunnel/guard.py /usr/local/lib/fstunnel/guardctl.sh /usr/local/bin/fstunnel-advanced
    ok "removed FsTunnel core and all managed tunnel data"
  fi
  pause
}

_ipl_enable(){
  local id="$1" conf="$2" mode peerip port
  if systemctl is-active x-ui >/dev/null 2>&1; then mode="watcher"; ok "x-ui detected on THIS server → role WATCHER (reads fail2ban, pushes bans)";
  else mode="enforcer"; ok "no x-ui here → role ENFORCER (applies iptables bans at the ingress)"; fi
  if [[ "$(ask_yn "  use role '${mode}' for this server? (y/n)" 'y')" != "y" ]]; then
    [[ "$mode" == "watcher" ]] && mode="enforcer" || mode="watcher"
  fi
  peerip="$(sed -n -e 's/^ *dst_ip *= *"\([^"]*\)".*/\1/p' -e 's/^ *remote *= *"\([^":]*\).*/\1/p' "$conf" 2>/dev/null | head -1)"
  port="$(ask 'control port (tun tunnels use it inside the tunnel; tcpfwd opens it only to the other server)' '1055')"
  strip_block "$conf" "xui_iplimit"
  {
    echo ""
    echo "[xui_iplimit]"
    echo "enabled = true"
    echo "mode = \"${mode}\""
    echo "control_port = ${port}"
    if [[ "$mode" == "watcher" ]]; then
      local jail sa; jail="$(ask 'fail2ban jail to mirror' '3x-ipl')"
      sa="$peerip"; [[ -n "$sa" ]] || sa="$(ask_req 'ingress (Iran) public IP')"
      echo "jail = \"${jail}\""
      echo "poll_interval = 3"
      echo "server_addr = \"${sa}:${port}\""
      systemctl is-active fail2ban >/dev/null 2>&1 || warn "fail2ban is not active here — the watcher needs it (x-ui installs it)"
    else
      [[ -n "$peerip" ]] && echo "peer_ip = \"${peerip}\""
      echo "max_ban_minutes = 45"
      command -v iptables >/dev/null 2>&1 || warn "iptables not found — the enforcer needs it"
    fi
  } >> "$conf"
  systemctl restart "$(svc_of "$id")"
  ok "x-ui ip-limit ${W}${mode}${N} enabled on ${id} — $(systemctl is-active "$(svc_of "$id")")"
  echo "  ${D}Now enable the OTHER role on the other server (x-ui side = watcher, ingress = enforcer).${N}"
  pause
}
_ipl_disable(){
  local id="$1" conf="$2"
  _ipl_enabled "$conf" || { warn "already disabled for ${id}"; pause; return; }
  strip_block "$conf" "xui_iplimit"
  systemctl restart "$(svc_of "$id")"   # SIGTERM → the enforcer flushes its iptables chain on the way out
  ok "x-ui ip-limit disabled on ${id} — $(systemctl is-active "$(svc_of "$id")")"
  pause
}
_ipl_status(){
  local id="$1" conf="$2"
  banner
  echo "  ${B}x-ui IP-limit status — ${W}${id}${N}"; echo
  if ! _ipl_enabled "$conf"; then echo "  ${D}disabled for this tunnel${N}"; pause; return; fi
  local mode port; mode="$(_ipl_field "$conf" mode)"; port="$(_ipl_field "$conf" control_port)"
  echo "  mode         : ${W}${mode}${N}"
  echo "  control_port : ${port}"
  if [[ "$mode" == "watcher" ]]; then
    echo "  jail         : $(_ipl_field "$conf" jail)"
    echo "  server_addr  : $(_ipl_field "$conf" server_addr)"
    echo; echo "  ${B}fail2ban jail banned (source of truth):${N}"
    fail2ban-client status "$(_ipl_field "$conf" jail)" 2>/dev/null | sed -n 's/.*Banned IP list:[[:space:]]*/    /p'
  else
    echo "  peer_ip      : $(_ipl_field "$conf" peer_ip)"
    echo; echo "  ${B}currently blocked at ingress (iptables ${W}fstunnel-bansync${N}${B}):${N}"
    iptables -S PENGU-BANSYNC 2>/dev/null | sed -n 's/.*-s \([0-9.]*\).*-j DROP/    \1/p'
    echo "  ${D}total blocked: $(iptables -S PENGU-BANSYNC 2>/dev/null | grep -c -- '-s ')${N}"
    local _lsn; _lsn="$(ss -tlnH "sport = :${port}" 2>/dev/null | awk '{print $4}' | head -1)"
    echo -n "  ban delivery : "
    if _is_l4 "$conf"; then
      # L4 (3.21.0+): bans ride inside the carriers; the port opens only to talk to a peer
      # running a core older than 3.21.0. So "no port" is the normal, healthy state.
      if [[ -n "$_lsn" ]]; then
        echo "${Y}TCP control port ${port}${N} ${D}(the other server runs a core older than 3.21.0 — port open only to it)${N}"
      else
        echo "${G}in-band, inside the tunnel${N} ${D}(no public port — this is the normal state)${N}"
      fi
    else
      # tun tunnel: the control connection runs INSIDE the tunnel, bound to the tun IP.
      if [[ -n "$_lsn" ]]; then
        echo "${G}inside the tunnel${N} ${D}(control port ${port} on the tunnel IP ${_lsn%:*}, not public)${N}"
      else
        echo "${Y}waiting for the tunnel${N} ${D}(control port ${port} not up yet)${N}"
      fi
    fi
  fi
  echo; echo "  ${B}recent bansync log:${N}"
  grep -aE 'bansync|ip-limit|🛡|👁' "$(log_of "$id")" 2>/dev/null | tail -n 12 | sed 's/^/    /' || true
  pause
}
xui_iplimit_menu(){
  banner
  local ids=(); mapfile -t ids < <(list_ids)
  [[ ${#ids[@]} -gt 0 ]] || { warn "no tunnels — configure one first"; pause; return; }
  echo "  ${B}x-ui IP-limit ban sync${N}"
  echo "  ${D}Blocks a user on the INGRESS when x-ui's per-user IP limit bans them on the exit${N}"
  echo "  ${D}side — otherwise the ban is useless because traffic arrives via the tunnel.${N}"; echo
  local i=1 id
  for id in "${ids[@]}"; do
    local c st; c="$(conf_of "$id")"; st="${D}off${N}"; _ipl_enabled "$c" && st="${G}on ($(_ipl_field "$c" mode))${N}"
    echo "  ${W}${i}${N}) ${id}   [${st}]   $(systemctl is-active "$(svc_of "$id")" 2>/dev/null)"
    i=$((i+1))
  done
  local sel; sel="$(ask 'select tunnel #' '1')"; [[ "$sel" =~ ^[0-9]+$ ]] || return
  id="${ids[$((sel-1))]}"; [[ -n "$id" ]] || return
  local conf; conf="$(conf_of "$id")"; [[ -f "$conf" ]] || { err "config not found for ${id}"; pause; return; }
  while true; do
    banner
    local cur="${D}disabled${N}"; _ipl_enabled "$conf" && cur="${G}enabled (mode: $(_ipl_field "$conf" mode))${N}"
    echo "  ${B}x-ui IP-limit — tunnel ${W}${id}${N}   [${cur}]"; echo
    echo "  ${G}1) Enable / reconfigure${N}"
    echo "  ${R}2) Disable${N}"
    echo "  ${B}3) Status & log${N}"
    echo "  ${G}0) Back${N}"
    case "$(ask 'choose' '')" in
      1) _ipl_enable "$id" "$conf" ;;
      2) _ipl_disable "$id" "$conf" ;;
      3) _ipl_status "$id" "$conf" ;;
      0) return ;;
    esac
  done
}
FOREIGN_MIRRORS="http://archive.ubuntu.com/ubuntu http://de.archive.ubuntu.com/ubuntu http://nl.archive.ubuntu.com/ubuntu http://fr.archive.ubuntu.com/ubuntu http://mirror.hetzner.com/ubuntu/packages"
IRAN_MIRRORS="http://mirror.arvancloud.ir/ubuntu http://ir.archive.ubuntu.com/ubuntu http://mirror.aminidc.com/ubuntu http://repo.iut.ac.ir/ubuntu http://mirror.faraso.org/ubuntu http://mirror.iranserver.com/ubuntu http://ubuntu.hostiran.ir/ubuntu http://mirrors.pardisco.co/ubuntu"
MIRROR_GOOD=1.5
FOREIGN_DNS="1.1.1.1,1.0.0.1:cloudflare 8.8.8.8,8.8.4.4:google 9.9.9.9,149.112.112.112:quad9"
IRAN_DNS="178.22.122.100,185.51.200.2:shecan 10.202.10.10,10.202.10.11:radar 78.157.42.100,78.157.42.101:electro 185.55.226.26,185.55.225.25:begzar"
DNS_GOOD=150
APT_SRC="/etc/apt/sources.list.d/ubuntu.sources"
APT_BAK="/etc/apt/fstunnel-ubuntu-sources.bak"

_apt_code(){ . /etc/os-release 2>/dev/null; echo "${VERSION_CODENAME:-noble}"; }
_bench_mirrors(){ local m t; for m in $1; do t="$(curl -o /dev/null -s -w '%{time_total}' --max-time 5 "${m}/dists/${2}/Release" 2>/dev/null)"; [[ -n "$t" && "$t" != 0.000000 ]] && echo "$t $m"; done; }
_bench_dns(){ local e pair ip name t0 t1; for e in $1; do pair="${e%%:*}"; ip="${pair%%,*}"; name="${e##*:}"; t0=$(date +%s%3N); if timeout 2 bash -c "exec 3<>/dev/tcp/${ip}/53" 2>/dev/null; then t1=$(date +%s%3N); echo "$((t1-t0)) $pair $name"; fi; done; }

_set_mirror(){
  [[ -f "$APT_BAK" ]] || cp -a "$APT_SRC" "$APT_BAK" 2>/dev/null
  cat > "$APT_SRC" <<EOF
Types: deb
URIs: ${1}/
Suites: ${2} ${2}-updates ${2}-backports
Components: main restricted universe multiverse
Signed-By: /usr/share/keyrings/ubuntu-archive-keyring.gpg

Types: deb
URIs: ${1}/
Suites: ${2}-security
Components: main restricted universe multiverse
Signed-By: /usr/share/keyrings/ubuntu-archive-keyring.gpg
EOF
  ok "mirror set to ${1}  (run 'apt-get update' yourself when you want)"
}
_mirror_auto(){
  local code; code="$(_apt_code)"
  echo "testing famous foreign mirrors first (${code})..."
  local tmp; tmp="$(mktemp)"
  _bench_mirrors "$FOREIGN_MIRRORS" "$code" | sort -n > "$tmp"
  local bt=""; [[ -s "$tmp" ]] && bt="$(head -1 "$tmp" | awk '{print $1}')"
  if [[ -n "$bt" ]] && awk "BEGIN{exit !($bt <= $MIRROR_GOOD)}"; then
    :
  else
    echo "no fast-enough foreign mirror (best=${bt:-none}s) - testing Iranian mirrors..."
    _bench_mirrors "$IRAN_MIRRORS" "$code" >> "$tmp"; sort -n "$tmp" -o "$tmp"
  fi
  if [[ ! -s "$tmp" ]]; then err "no mirror reachable"; rm -f "$tmp"; return; fi
  head -6 "$tmp" | awk '{printf "   %8ss  %s\n",$1,$2}'
  local best; best="$(head -1 "$tmp" | awk '{print $2}')"; rm -f "$tmp"
  ok "fastest: $best"; _set_mirror "$best" "$code"
}
_mirror_manual(){
  local code; code="$(_apt_code)"
  local -a urls=(); local i=0 m
  for m in $FOREIGN_MIRRORS $IRAN_MIRRORS; do i=$((i+1)); urls[$i]="$m"; printf "  ${W}%2d${N}) %s\n" "$i" "$m"; done
  local n; n="$(ask 'pick mirror #' '1')"
  [[ "$n" =~ ^[0-9]+$ && -n "${urls[$n]}" ]] || { err "invalid choice"; return; }
  ok "selected: ${urls[$n]}"; _set_mirror "${urls[$n]}" "$code"
}
_mirror_restore(){ if [[ -f "$APT_BAK" ]]; then cp -a "$APT_BAK" "$APT_SRC"; ok "restored Ubuntu default sources"; else warn "no fstunnel backup found"; fi; }
best_mirror(){
  while true; do
    banner
    echo "  ${B}Best apt mirror (repos)${N}"; echo
    echo "  ${W}1) Auto (foreign first, then Iranian)${N}"
    echo "  ${W}2) Manual pick from list${N}"
    echo "  ${Y}3) Restore Ubuntu default${N}"
    echo "  ${G}0) Back${N}"
    case "$(ask 'choose' '')" in
      1) _mirror_auto; pause ;;
      2) _mirror_manual; pause ;;
      3) _mirror_restore; pause ;;
      0) return ;;
    esac
  done
}

_set_dns(){
  [[ -f /etc/resolv.conf.fstunnel-orig ]] || cp -aL /etc/resolv.conf /etc/resolv.conf.fstunnel-orig 2>/dev/null
  { echo "# set by fstunnel installer"; echo "nameserver $1"; [[ -n "$2" ]] && echo "nameserver $2"; } > "/tmp/rc.$$"
  rm -f /etc/resolv.conf; mv "/tmp/rc.$$" /etc/resolv.conf
  ok "DNS set: $1${2:+, $2}"
}
_dns_auto(){
  echo "testing famous foreign DNS first..."
  local tmp; tmp="$(mktemp)"
  _bench_dns "$FOREIGN_DNS" | sort -n > "$tmp"
  local bt=""; [[ -s "$tmp" ]] && bt="$(head -1 "$tmp" | awk '{print $1}')"
  if [[ -n "$bt" && "$bt" -le "$DNS_GOOD" ]]; then
    :
  else
    echo "no fast-enough foreign DNS (best=${bt:-none}ms) - testing Iranian DNS..."
    _bench_dns "$IRAN_DNS" >> "$tmp"; sort -n "$tmp" -o "$tmp"
  fi
  if [[ ! -s "$tmp" ]]; then err "no DNS reachable"; rm -f "$tmp"; return; fi
  head -6 "$tmp" | awk '{split($2,p,","); printf "   %5sms  %-11s %s + %s\n",$1,$3,p[1],p[2]}'
  local best nm; best="$(sed -n '1p' "$tmp" | awk '{print $2}')"; nm="$(sed -n '1p' "$tmp" | awk '{print $3}')"; rm -f "$tmp"
  ok "fastest: $nm"; _set_dns "${best%%,*}" "${best#*,}"
}
_dns_manual(){
  local -a pairs=() names=(); local i=0 e pair
  for e in $FOREIGN_DNS $IRAN_DNS; do pair="${e%%:*}"; i=$((i+1)); pairs[$i]="$pair"; names[$i]="${e##*:}"; printf "  ${W}%2d${N}) %-11s %s + %s\n" "$i" "${names[$i]}" "${pair%%,*}" "${pair#*,}"; done
  local n; n="$(ask 'pick DNS #' '1')"
  [[ "$n" =~ ^[0-9]+$ && -n "${pairs[$n]}" ]] || { err "invalid choice"; return; }
  ok "selected: ${names[$n]}"; _set_dns "${pairs[$n]%%,*}" "${pairs[$n]#*,}"
}
_dns_restore(){ if [[ -f /etc/resolv.conf.fstunnel-orig ]]; then rm -f /etc/resolv.conf; cp -a /etc/resolv.conf.fstunnel-orig /etc/resolv.conf; ok "resolv.conf restored"; else rm -f /etc/resolv.conf; ln -sf /run/systemd/resolve/stub-resolv.conf /etc/resolv.conf 2>/dev/null; systemctl restart systemd-resolved 2>/dev/null; ok "restored to systemd-resolved default"; fi; }
best_dns(){
  while true; do
    banner
    echo "  ${B}Best DNS${N}"; echo
    echo "  ${W}1) Auto (foreign first, then Iranian)${N}"
    echo "  ${W}2) Manual pick from list${N}"
    echo "  ${Y}3) Restore default${N}"
    echo "  ${G}0) Back${N}"
    case "$(ask 'choose' '')" in
      1) _dns_auto; pause ;;
      2) _dns_manual; pause ;;
      3) _dns_restore; pause ;;
      0) return ;;
    esac
  done
}

ip_probe_both(){
  banner
  echo "${W}IP probe${N}"
  echo
  local peer; peer="$(ask 'Peer IP (the other server)' '')"
  [[ -z "$peer" ]] && { err 'peer IP required'; pause; return; }
  echo
  echo "${D}Source IPs — any mix of single, CIDR (1.2.3.0/28), range (1.2.3.5-1.2.3.10):${N}"
  local ranges; ranges="$(ask 'My source IPs' '')"
  [[ -z "$ranges" ]] && { err 'source IPs required'; pause; return; }
  echo
  echo "  ${G}1${N}) icmp   ${G}2${N}) ipip   ${G}3${N}) gre   ${G}4${N}) ah   ${G}5${N}) esp   ${G}6${N}) all"
  local protos
  case "$(ask 'Protocol' '6')" in
    1) protos=icmp ;;
    2) protos=ipip ;;
    3) protos=gre ;;
    4) protos=ah ;;
    5) protos=esp ;;
    *) protos="icmp,ipip,gre,ah,esp" ;;
  esac
  local rounds; rounds="$(ask 'How many rounds (how many times each source IP is sent)' '5')"
  rounds="${rounds//[^0-9]/}"
  [[ -z "$rounds" || "$rounds" -lt 1 ]] && rounds=5
  echo
  echo "${D}running: ${BIN_PATH} probe both -peer ${peer} -ranges \"${ranges}\" -proto ${protos} -rounds ${rounds}${N}"
  echo "${W}Start the SAME thing on the other server now (menu 11); they sync on their own.${N}"
  echo
  "$BIN_PATH" probe both -peer "$peer" -ranges "$ranges" -proto "$protos" -rounds "$rounds"
  echo
  pause
}



NETOPT_STATE_DIR="/var/lib/fstunnel"
NETOPT_BACKUP="${NETOPT_STATE_DIR}/network-optimization.backup"
NETOPT_CONF="/etc/sysctl.d/zz-fstunnel-network-optimization.conf"
netopt_max(){
  local current="$1" target="$2"
  [[ "$current" =~ ^[0-9]+$ ]] || { printf '%s' "$target"; return; }
  (( current > target )) && printf '%s' "$current" || printf '%s' "$target"
}
netopt_apply(){
  local tmp ctmp key current desired first second third avail changed=0
  local -A wanted=()
  mkdir -p "$NETOPT_STATE_DIR" || return 1
  [[ ! -e "$NETOPT_BACKUP" ]] || { warn 'network optimization is already applied; undo it first to reapply'; return 1; }
  [[ ! -e "$NETOPT_CONF" ]] || { warn "${NETOPT_CONF} already exists; refusing to overwrite an existing sysctl file"; return 1; }
  wanted[net.core.rmem_max]=67108864
  wanted[net.core.wmem_max]=67108864
  wanted[net.core.rmem_default]=262144
  wanted[net.core.wmem_default]=262144
  wanted[net.core.netdev_max_backlog]=16384
  wanted[net.ipv4.tcp_max_syn_backlog]=8192
  wanted[net.ipv4.udp_rmem_min]=16384
  wanted[net.ipv4.udp_wmem_min]=16384
  wanted[net.ipv4.tcp_mtu_probing]=1
  wanted[net.ipv4.tcp_slow_start_after_idle]=0
  wanted[net.ipv4.tcp_fastopen]=3
  wanted[net.ipv4.tcp_rmem]='4096 87380 33554432'
  wanted[net.ipv4.tcp_wmem]='4096 65536 33554432'
  if modprobe sch_fq >/dev/null 2>&1 || grep -qw fq /proc/modules 2>/dev/null; then wanted[net.core.default_qdisc]=fq; fi
  modprobe tcp_bbr >/dev/null 2>&1 || true
  avail="$(sysctl -n net.ipv4.tcp_available_congestion_control 2>/dev/null || true)"
  [[ " $avail " == *" bbr "* ]] && wanted[net.ipv4.tcp_congestion_control]=bbr
  tmp="$(mktemp "${NETOPT_BACKUP}.XXXXXX")" || return 1
  ctmp="$(mktemp "${NETOPT_CONF}.XXXXXX")" || { rm -f "$tmp"; return 1; }
  printf '# FsTunnel reversible network optimization; remove via menu option 10.\n' > "$ctmp"
  printf '# Original runtime values are stored in %s.\n' "$NETOPT_BACKUP" > "$tmp"
  for key in "${!wanted[@]}"; do
    current="$(sysctl -n "$key" 2>/dev/null)" || continue
    desired="${wanted[$key]}"
    case "$key" in
      net.core.rmem_max|net.core.wmem_max|net.core.rmem_default|net.core.wmem_default|net.core.netdev_max_backlog|net.ipv4.tcp_max_syn_backlog|net.ipv4.udp_rmem_min|net.ipv4.udp_wmem_min|net.ipv4.tcp_mtu_probing|net.ipv4.tcp_fastopen)
        desired="$(netopt_max "$current" "$desired")" ;;
      net.ipv4.tcp_rmem|net.ipv4.tcp_wmem)
        read -r first second third <<< "$current"
        [[ "$first" =~ ^[0-9]+$ ]] || first=4096
        [[ "$second" =~ ^[0-9]+$ ]] || second=87380
        [[ "$third" =~ ^[0-9]+$ ]] || third=0
        third="$(netopt_max "$third" 33554432)"
        desired="$first $second $third" ;;
    esac
    [[ "$current" == "$desired" ]] && continue
    if sysctl -w "$key=$desired" >/dev/null 2>&1; then
      printf '%s\t%s\n' "$key" "$current" >> "$tmp"
      printf '%s = %s\n' "$key" "$desired" >> "$ctmp"
      changed=$((changed+1))
    else
      warn "could not apply ${key}; skipped"
    fi
  done
  if ! chmod 600 "$tmp" || ! mv -f "$tmp" "$NETOPT_BACKUP"; then
    while IFS=$'\t' read -r key current; do [[ -n "$key" && "$key" != \#* ]] && sysctl -w "$key=$current" >/dev/null 2>&1 || true; done < "$tmp"
    rm -f "$tmp" "$ctmp"; return 1
  fi
  if ! chmod 644 "$ctmp" || ! mv -f "$ctmp" "$NETOPT_CONF"; then
    netopt_undo
    rm -f "$ctmp"; return 1
  fi
  ok "applied ${changed} reversible kernel settings"
  (( changed > 0 )) || info 'the current kernel already has the requested values or does not expose these keys'
}
netopt_undo(){
  local key value restored=0
  [[ -f "$NETOPT_BACKUP" ]] || { warn 'no FsTunnel network-optimization backup exists'; return 1; }
  while IFS=$'\t' read -r key value; do
    [[ -n "$key" && "$key" != \#* ]] || continue
    if sysctl -w "$key=$value" >/dev/null 2>&1; then restored=$((restored+1)); else warn "could not restore ${key}"; fi
  done < "$NETOPT_BACKUP"
  rm -f "$NETOPT_BACKUP" "$NETOPT_CONF"
  ok "restored ${restored} original kernel values"
}
run_network_optimizer(){
  banner
  echo "  ${G}Network performance optimization${N}"
  echo "  ${D}Reversible runtime tuning: BBR when available, fq, TCP/UDP socket buffers,${N}"
  echo "  ${D}backlogs and long-distance TCP settings. This affects only this server.${N}"
  echo "  ${D}Higher existing buffer limits are preserved. Settings persist across reboot and can be undone here.${N}"
  echo
  if [[ -f "$NETOPT_BACKUP" ]]; then
    echo "  ${Y}Optimization is currently applied.${N}"
    case "$(ask '1=Undo and restore original values / 0=Back' '0')" in
      1) netopt_undo; pause;;
      0) return;;
    esac
  else
    echo "  This will change kernel settings only after confirmation."
    if [[ "$(ask_yn 'Apply the reversible network optimization now?' 'n')" == y ]]; then
      netopt_apply || err 'network optimization could not be applied'
    else
      info 'no system settings were changed'
    fi
    pause
  fi
}

menu(){
  while true; do
    banner
    echo "  ${G}[1]${N} Configure a new tunnel"
    echo "  ${B}[2]${N} Manage tunnels"
    echo "  ${B}[3]${N} Tunnel status"
    echo "  ${R}[4]${N} Remove core"
    echo "  ${B}[5]${N} Best apt mirror"
    echo "  ${B}[6]${N} Best DNS"
    echo "  ${B}[9]${N} IP Spoof — direct Layer-3 tunnel"
    echo "  ${B}[10]${N} Network optimization — reversible BBR / FQ / socket buffers"
    echo "  ${D}[0]${N} Exit"
    echo
    case "$(ask 'select' '')" in
      1) configure_new; apply_resource_tuning ;;
      2) manage_menu; apply_resource_tuning ;;
      3) status_all ;;
      4) remove_core ;;
      5) best_mirror ;;
      6) best_dns ;;
      9) ipspoof_menu ;;
      10) run_network_optimizer ;;
      0) exit 0 ;;
    esac
  done
}

if [[ "${1:-}" == --check ]]; then
  (( $# == 1 )) || { err "Usage: bash install.sh --check"; exit 2; }
  [[ -f "$BUNDLE_DIR/fstunnel" && "$(sha256sum "$BUNDLE_DIR/fstunnel" | awk '{print $1}')" == "$OFFLINE_SHA256" ]] || {
    err "Bundled binary checksum mismatch; nothing changed."; exit 1;
  }
  [[ -f "$BUNDLE_DIR/SHA256SUMS" ]] || { err "SHA256SUMS is missing"; exit 1; }
  (cd "$BUNDLE_DIR" && sha256sum -c SHA256SUMS >/dev/null) || { err "package file checksum mismatch"; exit 1; }
  bash -n "${BASH_SOURCE[0]}" || exit 1
  bash -n "$BUNDLE_DIR/gost_mux.sh" || exit 1
  bash -n "$BUNDLE_DIR/guardctl.sh" || exit 1
  bash -n "$BUNDLE_DIR/engines/daggerconnect/install.sh" || exit 1
  bash -n "$BUNDLE_DIR/engines/daggerconnect/fstunnel-entry.sh" || exit 1
  bash "$BUNDLE_DIR/engines/daggerconnect/fstunnel-entry.sh" --check || exit 1
  bash -n "$BUNDLE_DIR/engines/pengu/install.sh" || exit 1
  bash -n "$BUNDLE_DIR/engines/ipspoof/ipspoof.sh" || exit 1
  python3 - "$BUNDLE_DIR/engines/ipspoof/probe.py" "$BUNDLE_DIR/engines/ipspoof/sharelink.py" <<'PYIPPROBE'
import pathlib,sys
for path in sys.argv[1:]: compile(pathlib.Path(path).read_text(encoding="utf-8"), path, "exec")
PYIPPROBE
  bash "$BUNDLE_DIR/engines/pengu/install.sh" --check || exit 1
  python3 - "$BUNDLE_DIR/guard.py" <<'PYGUARD'
import pathlib,sys
compile(pathlib.Path(sys.argv[1]).read_text(encoding="utf-8"), sys.argv[1], "exec")
PYGUARD
  python3 - "$BUNDLE_DIR/gost_config.py" "$BUNDLE_DIR/eztunnel_budget.py" "$BUNDLE_DIR/resource_tuner.py" <<'PYEOF'
import pathlib,sys
for path in sys.argv[1:]: compile(pathlib.Path(path).read_text(encoding="utf-8"), path, "exec")
PYEOF
  [[ -f "$BUNDLE_DIR/tests/test_1_1_56.py" && -f "$BUNDLE_DIR/tests/test_1_1_43.py" && -f "$BUNDLE_DIR/tests/test_1_1_44.py" && -f "$BUNDLE_DIR/tests/test_1_1_45.py" && -f "$BUNDLE_DIR/tests/test_1_1_46.py" && -f "$BUNDLE_DIR/tests/test_1_1_48.py" && -f "$BUNDLE_DIR/tests/test_1_1_49.py" && -f "$BUNDLE_DIR/tests/test_1_1_50.py" && -f "$BUNDLE_DIR/tests/test_1_1_51.py" && -f "$BUNDLE_DIR/tests/test_1_1_52.py" && -f "$BUNDLE_DIR/tests/test_1_1_53.py" && -f "$BUNDLE_DIR/tests/test_1_1_54.py" && -f "$BUNDLE_DIR/tests/test_1_1_55.py" ]] || { err "local regression tests are missing"; exit 1; }
  python3 "$BUNDLE_DIR/tests/test_1_1_43.py" || { err "1.1.43 regression tests failed"; exit 1; }
  python3 "$BUNDLE_DIR/tests/test_1_1_44.py" || { err "1.1.44 regression tests failed"; exit 1; }
  python3 "$BUNDLE_DIR/tests/test_1_1_45.py" || { err "1.1.45 regression tests failed"; exit 1; }
  python3 "$BUNDLE_DIR/tests/test_1_1_46.py" || { err "1.1.46 regression tests failed"; exit 1; }
  python3 "$BUNDLE_DIR/tests/test_1_1_48.py" || { err "1.1.48 regression tests failed"; exit 1; }
  python3 "$BUNDLE_DIR/tests/test_1_1_49.py" || { err "1.1.49 regression tests failed"; exit 1; }
  python3 "$BUNDLE_DIR/tests/test_1_1_50.py" || { err "1.1.50 regression tests failed"; exit 1; }
  python3 "$BUNDLE_DIR/tests/test_1_1_51.py" || { err "1.1.51 regression tests failed"; exit 1; }
  python3 "$BUNDLE_DIR/tests/test_1_1_52.py" || { err "1.1.52 regression tests failed"; exit 1; }
  python3 "$BUNDLE_DIR/tests/test_1_1_53.py" || { err "1.1.53 regression tests failed"; exit 1; }
  python3 "$BUNDLE_DIR/tests/test_1_1_54.py" || { err "1.1.54 regression tests failed"; exit 1; }
  python3 "$BUNDLE_DIR/tests/test_1_1_55.py" || { err "1.1.55 regression tests failed"; exit 1; }
  python3 "$BUNDLE_DIR/tests/test_1_1_56.py" || { err "1.1.56 regression tests failed"; exit 1; }
  ok "Package verification passed: FsTunnel ${SCRIPT_VERSION} / DaggerConnect v5.0.0 transports + IP Spoof + native tuning"
  exit 0
fi

migrate_native_tunnel_data(){
  local id oldconf newconf oldlog newlog svc dropin
  mkdir -p "$TUNNEL_DATA_DIR" "$TUNNEL_LOG_DIR" /usr/local/lib/fstunnel /var/lib/fstunnel/guard || return 1
  if ! cmp -s "$BUNDLE_DIR/guardctl.sh" /usr/local/lib/fstunnel/guardctl.sh 2>/dev/null; then
    install -m 755 "$BUNDLE_DIR/guardctl.sh" /usr/local/lib/fstunnel/guardctl.sh.new || return 1
    mv -f /usr/local/lib/fstunnel/guardctl.sh.new /usr/local/lib/fstunnel/guardctl.sh || return 1
  fi
  if ! cmp -s "$BUNDLE_DIR/guard.py" /usr/local/lib/fstunnel/guard.py 2>/dev/null; then
    install -m 755 "$BUNDLE_DIR/guard.py" /usr/local/lib/fstunnel/guard.py.new || return 1
    mv -f /usr/local/lib/fstunnel/guard.py.new /usr/local/lib/fstunnel/guard.py || return 1
  fi
  while IFS= read -r id; do
    [[ "$id" =~ ^[A-Za-z0-9_-]+$ ]] || continue
    oldconf="${INSTALL_DIR}/${id}.toml"; [[ -f "$oldconf" ]] || oldconf="${INSTALL_DIR}/${id}.yaml"
    newconf="$(tunnel_dir "$id")/config.${oldconf##*.}"
    mkdir -p "$(dirname "$newconf")" "$(dirname "$(tunnel_log "$id")")"
    if [[ -f "$oldconf" && ! -f "$newconf" ]]; then install -m 600 "$oldconf" "$newconf" || return 1; fi
    oldlog="${INSTALL_DIR}/${id}.log"; newlog="$(tunnel_log "$id")"
    if [[ -f "$oldlog" && ! -e "$newlog" ]]; then mv "$oldlog" "$newlog" || return 1; fi
    [[ -e "$newlog" ]] || install -m 600 /dev/null "$newlog"
    svc="$(svc_of "$id")"; dropin="${SERVICE_DIR}/${svc}.service.d/30-fstunnel-paths.conf"
    if [[ -f "$newconf" && -f "${SERVICE_DIR}/${svc}.service" ]]; then
      mkdir -p "$(dirname "$dropin")"
      cat > "$dropin" <<UNIT
[Service]
ExecStartPre=
ExecStart=
ExecStart=${BIN_PATH} -config ${newconf}
StandardOutput=append:${newlog}
StandardError=append:${newlog}
Restart=always
RestartSec=1
RestartPreventExitStatus=78
UNIT
      install_guard "$svc" native "$newconf" || warn "Health monitor could not be enabled for $svc"
    fi
  done < <(list_ids)
  local eid esvc ecfg gid gsvc gcfg extdrop
  while IFS= read -r eid; do
    [[ -n "$eid" ]] || continue; esvc="$(svc_of_ezt "$eid")"; ecfg="${EZT_CONF_DIR}/${eid}.json"
    extdrop="${SERVICE_DIR}/${esvc}.service.d/30-fstunnel-supervision.conf"
    mkdir -p "$(dirname "$extdrop")"; printf '[Service]\nRestart=always\nRestartSec=1\n' > "$extdrop"
    [[ -f "$ecfg" ]] && install_guard "$esvc" process "$ecfg" || true
  done < <(list_ezt_ids)
  while IFS= read -r gid; do
    [[ -n "$gid" ]] || continue; gsvc="$(svc_of_gost "$gid")"; gcfg="${GOST_CONF_DIR}/${gid}.json"
    extdrop="${SERVICE_DIR}/${gsvc}.service.d/30-fstunnel-supervision.conf"
    mkdir -p "$(dirname "$extdrop")"; printf '[Service]\nRestart=always\nRestartSec=1\n' > "$extdrop"
    [[ -f "$gcfg" ]] && install_guard "$gsvc" process "$gcfg" || true
  done < <(list_gost_ids)
  systemctl daemon-reload >/dev/null 2>&1 || return 1
  ok "Tunnel data migrated; unrelated external services were left untouched."
}

install_ui_launcher(){
  local app_dir="${INSTALL_DIR}/app" launcher="/usr/local/bin/fstunnel"
  if [[ "$BUNDLE_DIR" != "$app_dir" ]]; then
    mkdir -p "$app_dir" || return 1
    cp -a "${BUNDLE_DIR}/." "$app_dir/" || return 1
  fi
  if [[ -e "$launcher" ]] && ! grep -q 'FSTUNNEL_APP_LAUNCHER_1.1.56' "$launcher" 2>/dev/null; then
    cp -a "$launcher" "${launcher}.backup-$(date -u +%Y%m%dT%H%M%SZ)" 2>/dev/null || return 1
  fi
  cat > "${launcher}.new" <<'WRAP'
#!/bin/sh
# FSTUNNEL_APP_LAUNCHER_1.1.56
exec /bin/bash /root/fstunnel/app/install.sh "$@"
WRAP
  chmod 755 "${launcher}.new" && mv -f "${launcher}.new" "$launcher" || return 1
}

need_root
if (( $# > 1 )) || { (( $# == 1 )) && [[ "$1" != --repair-existing ]]; }; then
  err "Usage: bash install.sh [--repair-existing]"; exit 2
fi
if [[ "${1:-}" == --repair-existing ]]; then
  [[ -f "$BUNDLE_DIR/fstunnel" && "$(sha256sum "$BUNDLE_DIR/fstunnel" | awk '{print $1}')" == "$OFFLINE_SHA256" ]] || {
    err "Bundled binary checksum mismatch; nothing changed."; exit 1;
  }
fi
printf "${D}loading…${N}\r"
load_sysinfo
if au_enabled || systemctl is-active --quiet "${AU_UNIT}.timer" || systemctl is-active --quiet "${AU_UNIT}.service"; then
  warn "Disabling the previous core updater to keep the reviewed offline binary installed."
  systemctl disable --now "${AU_UNIT}.timer" >/dev/null 2>&1 || exit 1
  systemctl stop "${AU_UNIT}.service" >/dev/null 2>&1 || exit 1
fi
if [[ "${1:-}" == --repair-existing ]]; then repair_existing; exit $?; fi
ensure_core || exit 1
install_ui_launcher || { err "Could not install the FsTunnel menu launcher."; exit 1; }

migrate_native_tunnel_data
apply_resource_tuning
upgrade_eztunnel_if_used

menu
