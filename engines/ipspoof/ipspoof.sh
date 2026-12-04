#!/usr/bin/env bash
# FsTunnel IP Spoof module. The packet engine is fetched from its upstream release
# on first use; this file owns the FsTunnel wizard, config, systemd and lifecycle.

IPSOOF_VERSION="v2.0.0"
IPSOOF_ARCHIVE_URL="https://github.com/AminMGMT/BackPack/releases/download/v2.0.0/backpack_linux_amd64.tar.gz"
IPSOOF_ARCHIVE_SHA256="6e38749a1d749cbf11eb293457ddc94142a96659350acf6047fc7ef44a6115d3"
IPSOOF_DIR="${INSTALL_DIR:-/root/fstunnel}/engines/ipspoof"
IPSOOF_BIN="${IPSOOF_DIR}/bin/fstunnel-ipspoof"
IPSOOF_CONF_DIR="/etc/fstunnel/ipspoof"
IPSOOF_LOG_DIR="/var/log/fstunnel/ipspoof"
IPSOOF_STATE_DIR="/var/lib/fstunnel/ipspoof"
IPSOOF_SCRIPT="${INSTALL_DIR:-/root/fstunnel}/app/engines/ipspoof/ipspoof.sh"
IPSOOF_PROBE="${INSTALL_DIR:-/root/fstunnel}/app/engines/ipspoof/probe.py"
IPSOOF_LINK="${INSTALL_DIR:-/root/fstunnel}/app/engines/ipspoof/sharelink.py"

ipspoof_svc_of(){ printf 'fstunnel-ipspoof-%s' "$1"; }
ipspoof_conf_of(){ printf '%s/%s.toml' "$IPSOOF_CONF_DIR" "$1"; }
ipspoof_log_of(){ printf '%s/%s.log' "$IPSOOF_LOG_DIR" "$1"; }
ipspoof_list_ids(){
  local f id
  for f in "$IPSOOF_CONF_DIR"/*.toml; do
    [[ -f "$f" ]] || continue
    id="$(basename "$f" .toml)"
    [[ "$id" =~ ^[A-Za-z0-9_-]{1,32}$ ]] && printf '%s\n' "$id"
  done | sort -u
}
ipspoof_count(){ ipspoof_list_ids | wc -l; }

ipspoof_valid_ipv4(){
  python3 - "$1" <<'PYIP'
import ipaddress,sys
try:
    ip=ipaddress.ip_address(sys.argv[1])
    raise SystemExit(0 if isinstance(ip,ipaddress.IPv4Address) else 1)
except ValueError:
    raise SystemExit(1)
PYIP
}
ipspoof_resolve_ipv4(){
  local host="$1" ip
  if ipspoof_valid_ipv4 "$host"; then printf '%s' "$host"; return 0; fi
  ip="$(getent ahostsv4 "$host" 2>/dev/null | awk 'NR==1{print $1}')"
  ipspoof_valid_ipv4 "$ip" || return 1
  printf '%s' "$ip"
}
ipspoof_rpf_strict(){
  local peer="$1" iface="${2:-}" dev all one effective
  dev="$iface"
  if [[ -z "$dev" ]]; then dev="$(ip route get "$peer" 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="dev"){print $(i+1);exit}}')"; fi
  [[ -n "$dev" ]] || return 1
  all="$(sysctl -n net.ipv4.conf.all.rp_filter 2>/dev/null)"
  one="$(sysctl -n "net.ipv4.conf.${dev}.rp_filter" 2>/dev/null)"
  [[ "$all" =~ ^[0-2]$ && "$one" =~ ^[0-2]$ ]] || return 1
  effective="$all"; (( one > effective )) && effective="$one"
  [[ "$effective" == 1 ]]
}
ipspoof_valid_name(){ [[ "$1" =~ ^[A-Za-z0-9_-]{1,32}$ ]]; }
ipspoof_valid_port(){ [[ "$1" =~ ^[0-9]{1,5}$ ]] && (( 10#$1 >= 1 && 10#$1 <= 65535 )); }
ipspoof_valid_tun_addr(){
  python3 - "$1" <<'PYIP'
import ipaddress,sys
try:
    value=ipaddress.ip_interface(sys.argv[1])
    raise SystemExit(0 if isinstance(value.ip, ipaddress.IPv4Address) else 1)
except ValueError:
    raise SystemExit(1)
PYIP
}
ipspoof_free_iface(){
  local i n
  for ((i=0;i<256;i++)); do
    n="fsip${i}"
    if ! ip link show "$n" >/dev/null 2>&1 && ! grep -Rqs "^iface = \"${n}\"$" "$IPSOOF_CONF_DIR" 2>/dev/null; then
      printf '%s' "$n"; return 0
    fi
  done
  printf 'fsip0'
}
ipspoof_free_subnet(){
  local i base
  for ((i=0;i<256;i++)); do
    base="10.253.${i}."
    if ! ip route show "${base}0/30" 2>/dev/null | grep -q . && ! grep -RqsF "$base" "$IPSOOF_CONF_DIR" 2>/dev/null; then
      printf '%s' "$i"; return 0
    fi
  done
  printf '0'
}
ipspoof_random_token(){
  if command -v openssl >/dev/null 2>&1; then openssl rand -hex 32
  else od -An -N32 -tx1 /dev/urandom | tr -d ' \n'; fi
}

ipspoof_ensure_engine(){
  local tmp archive got staged version
  if [[ -x "$IPSOOF_BIN" ]]; then
    version="$("$IPSOOF_BIN" -v 2>/dev/null | head -1)"
    [[ "$version" == "$IPSOOF_VERSION" ]] && return 0
    warn "updating the cached IP Spoof engine (${version:-unknown} → ${IPSOOF_VERSION})"
  fi
  command -v curl >/dev/null 2>&1 || { err 'curl is required to fetch the IP Spoof engine'; return 1; }
  command -v tar >/dev/null 2>&1 || { err 'tar is required to unpack the IP Spoof engine'; return 1; }
  mkdir -p "$(dirname "$IPSOOF_BIN")" || return 1
  tmp="$(mktemp -d)" || return 1
  archive="$tmp/engine.tar.gz"; staged="$tmp/fstunnel-ipspoof"
  echo "  ${D}Downloading IP Spoof engine ${IPSOOF_VERSION}…${N}"
  if ! curl -fL --retry 2 --connect-timeout 15 --max-time 180 "$IPSOOF_ARCHIVE_URL" -o "$archive"; then
    rm -rf "$tmp"; err 'IP Spoof engine download failed'; return 1
  fi
  got="$(sha256sum "$archive" | awk '{print $1}')"
  if [[ "$got" != "$IPSOOF_ARCHIVE_SHA256" ]]; then
    rm -rf "$tmp"; err 'IP Spoof engine checksum mismatch; file rejected'; return 1
  fi
  if ! tar -xOzf "$archive" backpack > "$staged" || [[ ! -s "$staged" ]]; then
    rm -rf "$tmp"; err 'IP Spoof engine archive is invalid'; return 1
  fi
  chmod 700 "$staged"
  version="$("$staged" -v 2>/dev/null | head -1)"
  if [[ "$version" != "$IPSOOF_VERSION" ]]; then
    rm -rf "$tmp"; err "unexpected IP Spoof engine version: ${version:-unknown}"; return 1
  fi
  install -m 0755 "$staged" "${IPSOOF_BIN}.new" || { rm -rf "$tmp"; return 1; }
  mv -f "${IPSOOF_BIN}.new" "$IPSOOF_BIN" || { rm -rf "$tmp"; return 1; }
  mkdir -p "$IPSOOF_DIR"
  cat > "$IPSOOF_DIR/UPSTREAM-NOTICE.txt" <<EOF
IP Spoof engine component
Version: ${IPSOOF_VERSION}
Source: https://github.com/AminMGMT/BackPack
License: GNU Affero General Public License v3.0 (AGPL-3.0)
Release asset: ${IPSOOF_ARCHIVE_URL}
SHA256: ${IPSOOF_ARCHIVE_SHA256}

The FsTunnel package does not include or modify the upstream binary. It downloads
this standalone engine from the upstream release at first use, verifies the
published SHA-256 digest, and invokes only its config-driven tunnel engine.
Upstream source and license are available at the source URL above.
EOF
  rm -rf "$tmp"
  ok "IP Spoof engine verified and ready"
}

ipspoof_pick_profile(){
  local prompt="$1" choice
  echo "  ${W}1${N}) UDP     ${D}ordinary UDP framing${N}" >&2
  echo "  ${W}2${N}) ICMP    ${D}echo-style framing${N}" >&2
  echo "  ${W}3${N}) TCP     ${D}TCP-shaped framing${N}" >&2
  echo "  ${W}4${N}) ICMPv6  ${D}IPv6 echo-style framing${N}" >&2
  echo "  ${W}5${N}) Proto58 ${D}ICMPv6 protocol framing${N}" >&2
  echo "  ${W}6${N}) IPIP    ${D}IP-in-IP framing${N}" >&2
  echo "  ${W}7${N}) GRE     ${D}GRE framing${N}" >&2
  choice="$(ask "$prompt" '1')"
  case "$choice" in
    1) printf udp;; 2) printf icmp;; 3) printf tcp;; 4) printf icmpv6;; 5) printf proto58;; 6) printf ipip;; 7) printf gre;; *) return 1;;
  esac
}

ipspoof_validate_source_list(){
  python3 - "$1" <<'PYIP'
import ipaddress,sys
s=sys.argv[1].strip()
if not s: raise SystemExit(0)
for part in s.split(','):
    ip=ipaddress.ip_address(part.strip())
    if not isinstance(ip,ipaddress.IPv4Address): raise SystemExit(1)
PYIP
}
ipspoof_validate_ports(){
  python3 - "$1" <<'PYIP'
import ipaddress,re,sys
raw=sys.argv[1].strip()
if not raw: raise SystemExit(0)
def port(value):
    return value.isdigit() and 1 <= int(value) <= 65535
for item in raw.split(','):
    item=item.strip()
    left,sep,right=item.partition('=')
    if not re.fullmatch(r'[0-9]{1,5}(?:-[0-9]{1,5})?',left): raise SystemExit(1)
    bounds=left.split('-')
    if not all(port(x) for x in bounds): raise SystemExit(1)
    if len(bounds)==2 and int(bounds[1]) < int(bounds[0]): raise SystemExit(1)
    if sep:
        targets=right.split('|')
        if not right or any(not x for x in targets): raise SystemExit(1)
        for target in targets:
            if ':' in target:
                host,p=target.rsplit(':',1)
                try: ipaddress.IPv4Address(host)
                except ValueError: raise SystemExit(1)
            else:
                p=target
            if not port(p): raise SystemExit(1)
PYIP
}
ipspoof_toml_array(){
  python3 - "$@" <<'PYIP'
import json,sys
print(json.dumps(sys.argv[1:]))
PYIP
}
ipspoof_link_get(){
  python3 - "$1" "$2" <<'PYIP'
import json,sys
obj=json.loads(sys.argv[1])
value=obj.get(sys.argv[2], "")
if isinstance(value, bool):
    print("y" if value else "n")
elif value is None:
    print("")
else:
    print(value)
PYIP
}

ipspoof_rpf_apply(){
  local id="$1" conf dev peer iface cur backup devfile
  conf="$(ipspoof_conf_of "$id")"
  [[ -f "$conf" && -f "$IPSOOF_CONF_DIR/${id}.rpf-enabled" ]] || return 0
  mkdir -p "$IPSOOF_STATE_DIR" "$IPSOOF_CONF_DIR"
  devfile="$IPSOOF_CONF_DIR/${id}.rpfdev"
  dev="$(cat "$devfile" 2>/dev/null)"
  if [[ -z "$dev" ]]; then
    iface="$(sed -n 's/^spoof_interface *= *"\([^"]*\)".*/\1/p' "$conf" | head -1)"
    peer="$(sed -n 's/^spoof_peer_ip *= *"\([^"]*\)".*/\1/p' "$conf" | head -1)"
    dev="$iface"
    if [[ -z "$dev" && -n "$peer" ]]; then dev="$(ip route get "$peer" 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="dev"){print $(i+1);exit}}')"; fi
    [[ -n "$dev" ]] || return 0
    printf '%s\n' "$dev" > "$devfile"
  fi
  cur="$(sysctl -n "net.ipv4.conf.${dev}.rp_filter" 2>/dev/null)"
  [[ "$cur" =~ ^[0-2]$ ]] || return 0
  backup="$IPSOOF_STATE_DIR/rpf-${dev}.orig"
  if [[ ! -f "$backup" ]]; then printf '%s\n' "$cur" > "$backup"; fi
  if ! sysctl -w "net.ipv4.conf.${dev}.rp_filter=2" >/dev/null 2>&1; then
    echo "FsTunnel IP Spoof: could not set rp_filter=2 on ${dev}; check sysctl permissions." >&2
  fi
}

ipspoof_rpf_release(){
  local id="$1" dev other backup
  dev="$(cat "$IPSOOF_CONF_DIR/${id}.rpfdev" 2>/dev/null)"
  [[ -n "$dev" ]] || return 0
  rm -f "$IPSOOF_CONF_DIR/${id}.rpfdev"
  for other in "$IPSOOF_CONF_DIR"/*.rpfdev; do
    [[ -f "$other" ]] || continue
    [[ "$(cat "$other" 2>/dev/null)" == "$dev" ]] && return 0
  done
  backup="$IPSOOF_STATE_DIR/rpf-${dev}.orig"
  if [[ -f "$backup" ]]; then
    if ! sysctl -w "net.ipv4.conf.${dev}.rp_filter=$(cat "$backup")" >/dev/null 2>&1; then
      echo "FsTunnel IP Spoof: could not restore rp_filter on ${dev}." >&2
    fi
    rm -f "$backup"
  fi
}

ipspoof_write_service(){
  local id="$1" conf svc log
  conf="$(ipspoof_conf_of "$id")"; svc="$(ipspoof_svc_of "$id")"; log="$(ipspoof_log_of "$id")"
  mkdir -p "$IPSOOF_LOG_DIR" "$SERVICE_DIR"
  touch "$log"; chmod 600 "$log"
  cat > "$SERVICE_DIR/${svc}.service" <<EOF
[Unit]
Description=FsTunnel IP Spoof tunnel ${id}
After=network-online.target
Wants=network-online.target
StartLimitIntervalSec=0

[Service]
Type=simple
ExecStartPre=/bin/bash ${IPSOOF_SCRIPT} --rpf-apply ${id}
ExecStart=${IPSOOF_BIN} -c ${conf}
ExecStopPost=/bin/bash ${IPSOOF_SCRIPT} --rpf-release ${id}
Restart=always
RestartSec=2
TimeoutStopSec=10
LimitNOFILE=1048576
StandardOutput=append:${log}
StandardError=append:${log}

[Install]
WantedBy=multi-user.target
EOF
  systemctl daemon-reload || return 1
  if ! systemctl enable --now "${svc}.service" >/dev/null 2>&1; then
    journalctl -u "${svc}.service" -n 50 --no-pager >&2
    return 1
  fi
}

ipspoof_create(){
  local role setup_mode link_mode link link_json setup_link
  local peer_host peer_real local_public port ports name token profile split uplink downlink stealth
  local src_raw iface xdp_iface spoof_sockbuf spoof_mtu mtu fec_data fec_parity auto_mtu rpfilter
  local local_ip peer_ip subnet iface_name mode addr accept_udp icmp_reply peer_src
  local preset_choice preset txqueue_len sockbuf advanced mss_clamp max_connections bandwidth_mbps
  local src_link li_link pi_link prefix src_list src_first ports_link fake_tls
  local -a srcs=() port_items=() route_ifaces=()
  need_root
  [[ "$(uname -s)" == Linux && "$(uname -m)" == x86_64 ]] || { err 'IP Spoof currently requires Linux x86_64'; pause; return 1; }
  banner
  echo "  ${G}IP Spoof — direct Layer-3 tunnel${N}"
  echo "  ${D}Iran creates a setup link; Kharej can import it or use manual setup.${N}"
  echo
  role="$(ask 'This server role: 1=Iran (dial) / 2=Kharej (listen)' '1')"
  link_mode=n; setup_link=""; ports=""; accept_udp=false
  max_connections=0; bandwidth_mbps=0; peer_src=""; xdp_iface=""
  spoof_sockbuf=4194304; spoof_mtu=1500; mtu=1400; auto_mtu=y; mss_clamp=0
  icmp_reply=n; fec_data=0; fec_parity=0

  case "$role" in
    1)
      role=iran; mode=dial
      peer_host="$(ask_req 'Kharej IP or domain')"
      peer_real="$(ipspoof_resolve_ipv4 "$peer_host")" || { err "cannot resolve a real IPv4 for ${peer_host}"; pause; return 1; }
      local_public="$(ip -4 route get "$peer_real" 2>/dev/null | awk '{for(i=1;i<=NF;i++)if($i=="src"){print $(i+1);exit}}')"
      local_public="$(ask 'This server public IPv4 (shared with Kharej)' "$local_public")"
      ipspoof_valid_ipv4 "$local_public" || { err 'enter this server real public IPv4'; pause; return 1; }
      port="$(ask 'Tunnel port' '9000')"
      ipspoof_valid_port "$port" || { err 'invalid tunnel port'; pause; return 1; }
      addr="${peer_real}:${port}"
      ports="$(ask 'Forwarded ports (blank = full TUN; examples: 443,2053=8443,10000-10009)' '')"
      ipspoof_validate_ports "$ports" || { err 'invalid forwarded port mapping'; pause; return 1; }
      subnet="$(ipspoof_free_subnet)"
      local_ip="10.253.${subnet}.1/30"; peer_ip="10.253.${subnet}.2"
      name="$(ask 'Tunnel name' 'ipspoof-iran')"
      token="$(ask 'Shared security token (Enter generates one)' "$(ipspoof_random_token)")"
      profile="$(ipspoof_pick_profile 'Packet profile')" || { err 'invalid packet profile'; pause; return 1; }
      split="$(ask_yn 'Use different profiles in each direction?' 'n')"
      uplink=""; downlink=""
      if [[ "$split" == y ]]; then
        uplink="$(ipspoof_pick_profile 'Uplink profile (Kharej → Iran)')" || { err 'invalid uplink profile'; pause; return 1; }
        downlink="$(ipspoof_pick_profile 'Downlink profile (Iran → Kharej)')" || { err 'invalid downlink profile'; pause; return 1; }
      fi
      stealth="$(ask_yn 'Enable Stealth (wire padding and packet-header cosmetics)?' 'n')"
      src_raw="$(ask 'Forged source IPv4 list (comma separated; blank = real source)' '')"
      ipspoof_validate_source_list "$src_raw" || { err 'forged sources must be valid IPv4 addresses'; pause; return 1; }
      fec_data="$(ask 'FEC data packets (0 = off)' '0')"
      [[ "$fec_data" =~ ^[0-9]+$ && "$fec_data" -le 255 ]] || { err 'invalid FEC data count'; pause; return 1; }
      if (( fec_data > 0 )); then
        fec_parity="$(ask 'FEC parity packets' '1')"
        [[ "$fec_parity" =~ ^[0-9]+$ && "$fec_parity" -ge 1 && "$fec_parity" -lt "$fec_data" ]] || { err 'FEC parity must be >=1 and less than FEC data'; pause; return 1; }
      fi
      echo
      echo "  ${W}Tunnel tuning preset${N}"
      echo "  1) Turbo — 8 MiB socket buffer, recommended"
      echo "  2) Balance — 4 MiB socket buffer, lower RAM"
      echo "  3) Aggressive — 32 MiB socket buffer, higher RAM"
      preset_choice="$(ask 'How should the tunnel be tuned?' '1')"
      case "$preset_choice" in
        1) preset=turbo; txqueue_len=4096; sockbuf=8388608;;
        2) preset=balance; txqueue_len=1024; sockbuf=4194304;;
        3) preset=aggressive; txqueue_len=16384; sockbuf=33554432;;
        *) err 'invalid tuning preset'; pause; return 1;;
      esac
      advanced="$(ask_yn 'Fine-tune advanced settings?' 'n')"
      iface_name="$(ipspoof_free_iface)"
      if [[ "$advanced" == y ]]; then
        iface_name="$(ask 'TUN interface name' "$iface_name")"
        mtu="$(ask 'TUN MTU (auto-probed after start)' "$mtu")"
        auto_mtu="$(ask_yn 'Auto MTU detection?' 'y')"
        spoof_sockbuf="$(ask 'Spoof socket buffer (bytes)' "$spoof_sockbuf")"
        spoof_mtu="$(ask 'Spoof carrier MTU' "$spoof_mtu")"
        xdp_iface="$(ask 'XDP receive interface (blank = disabled)' '')"
        if [[ -n "$xdp_iface" ]] && ! ip link show "$xdp_iface" >/dev/null 2>&1; then err "interface ${xdp_iface} does not exist"; pause; return 1; fi
        peer_src="$(ask 'Expected Kharej forged source IPv4 (optional)' '')"
        if [[ -n "$peer_src" ]] && ! ipspoof_valid_ipv4 "$peer_src"; then err 'invalid expected peer source IPv4'; pause; return 1; fi
        if [[ "$profile" == icmp || "$profile" == icmpv6 || "$uplink" == icmp || "$uplink" == icmpv6 || "$downlink" == icmp || "$downlink" == icmpv6 ]]; then
          icmp_reply="$(ask_yn 'Use request/reply ICMP pattern?' 'n')"
        fi
        mss_clamp="$(ask 'TCP MSS clamp (0 = automatic, -1 = off)' '0')"
        [[ "$mss_clamp" =~ ^-?[0-9]+$ && "$mss_clamp" -ge -1 && "$mss_clamp" -le 9000 ]] || { err 'invalid MSS clamp'; pause; return 1; }
        if [[ -n "$ports" ]]; then
          max_connections="$(ask 'Maximum concurrent forwarded connections (0 = unlimited)' '0')"
          bandwidth_mbps="$(ask 'Bandwidth limit in Mbps (0 = unlimited)' '0')"
          [[ "$max_connections" =~ ^[0-9]+$ && "$bandwidth_mbps" =~ ^[0-9]+$ ]] || { err 'connection and bandwidth limits must be numeric'; pause; return 1; }
        fi
      fi
      if [[ -n "$ports" ]]; then
        [[ "$(ask_yn 'Carry UDP as well as TCP on those ports?' 'n')" == y ]] && accept_udp=true || accept_udp=false
      fi
      mode=dial
      ;;
    2)
      role=kharej; mode=listen
      setup_mode="$(ask 'How do you want to set up this side? 1=Setup Link / 2=Manual' '1')"
      if [[ "$setup_mode" == 1 ]]; then
        link="$(ask_req 'Paste the Iran server setup link')"
        link_json="$(python3 "$IPSOOF_LINK" decode "$link")" || { err 'setup link is invalid or incomplete'; pause; return 1; }
        link_mode=y
        peer_real="$(ipspoof_link_get "$link_json" h)"
        port="$(ipspoof_link_get "$link_json" p)"
        token="$(ipspoof_link_get "$link_json" t)"
        name="$(ipspoof_link_get "$link_json" n)"
        name="$(ask 'Tunnel name' "${name:-ipspoof-kharej}")"
        profile="$(ipspoof_link_get "$link_json" sp)"
        uplink="$(ipspoof_link_get "$link_json" su)"
        downlink="$(ipspoof_link_get "$link_json" sd)"
        [[ -n "$uplink$downlink" ]] && split=y || split=n
        stealth="$(ipspoof_link_get "$link_json" sl)"
        fec_data="$(ipspoof_link_get "$link_json" fd)"; fec_data="${fec_data:-0}"
        fec_parity="$(ipspoof_link_get "$link_json" fp)"; fec_parity="${fec_parity:-0}"
        preset="$(ipspoof_link_get "$link_json" pr)"; preset="${preset:-turbo}"
        mtu="$(ipspoof_link_get "$link_json" mt)"; mtu="${mtu:-1400}"
        auto_mtu="$(ipspoof_link_get "$link_json" am)"; auto_mtu="${auto_mtu:-y}"
        mss_clamp="$(ipspoof_link_get "$link_json" lm)"; mss_clamp="${mss_clamp:-0}"
        icmp_reply="$(ipspoof_link_get "$link_json" si)"; icmp_reply="${icmp_reply:-n}"
        li_link="$(ipspoof_link_get "$link_json" li)"
        pi_link="$(ipspoof_link_get "$link_json" pi)"
        prefix="${li_link##*/}"; [[ "$prefix" =~ ^[0-9]+$ ]] || prefix=30
        local_ip="${pi_link}/${prefix}"; peer_ip="${li_link%%/*}"
        src_link="$(ipspoof_link_get "$link_json" ss)"
        if [[ -n "$src_link" && "$src_link" != *,* ]]; then peer_src="$src_link"; fi
        addr="0.0.0.0:${port}"
        ports=""; accept_udp=false
        preset_choice=1; txqueue_len=4096; sockbuf=8388608
        case "$preset" in
          turbo) txqueue_len=4096; sockbuf=8388608;;
          balance) txqueue_len=1024; sockbuf=4194304;;
          aggressive) txqueue_len=16384; sockbuf=33554432;;
          *) preset=turbo; txqueue_len=4096; sockbuf=8388608;;
        esac
        src_raw="$(ask 'Forged source IPv4 list for this Kharej server (comma separated; blank = real source)' '')"
        ipspoof_validate_source_list "$src_raw" || { err 'forged sources must be valid IPv4 addresses'; pause; return 1; }
        advanced="$(ask_yn 'Fine-tune local Kharej settings?' 'n')"
        iface_name="$(ipspoof_free_iface)"
        if [[ "$advanced" == y ]]; then
          iface_name="$(ask 'TUN interface name' "$iface_name")"
          spoof_sockbuf="$(ask 'Local spoof socket buffer (bytes)' "$spoof_sockbuf")"
          spoof_mtu="$(ask 'Local spoof carrier MTU' "$spoof_mtu")"
          xdp_iface="$(ask 'Local XDP receive interface (blank = disabled)' '')"
          if [[ -n "$xdp_iface" ]] && ! ip link show "$xdp_iface" >/dev/null 2>&1; then err "interface ${xdp_iface} does not exist"; pause; return 1; fi
          peer_src="$(ask 'Expected Iran forged source IPv4 (from link; blank = accept any)' "$peer_src")"
          if [[ -n "$peer_src" ]] && ! ipspoof_valid_ipv4 "$peer_src"; then err 'invalid expected peer source IPv4'; pause; return 1; fi
        fi
      elif [[ "$setup_mode" == 2 ]]; then
        peer_host="$(ask_req 'Iran real public IPv4')"
        peer_real="$(ipspoof_resolve_ipv4 "$peer_host")" || { err "cannot resolve a real IPv4 for ${peer_host}"; pause; return 1; }
        port="$(ask 'Tunnel port' '9000')"
        addr="0.0.0.0:${port}"
        local_ip="$(ask 'This server tunnel IPv4/prefix' '10.253.0.2/30')"
        peer_ip="$(ask 'Iran tunnel IPv4' '10.253.0.1')"
        name="$(ask 'Tunnel name' 'ipspoof-kharej')"
        token="$(ask_req 'Shared security token from the Iran server')"
        profile="$(ipspoof_pick_profile 'Packet profile')" || { err 'invalid packet profile'; pause; return 1; }
        split="$(ask_yn 'Use different profiles in each direction?' 'n')"
        uplink=""; downlink=""
        if [[ "$split" == y ]]; then
          uplink="$(ipspoof_pick_profile 'Uplink profile (Kharej → Iran)')" || { err 'invalid uplink profile'; pause; return 1; }
          downlink="$(ipspoof_pick_profile 'Downlink profile (Iran → Kharej)')" || { err 'invalid downlink profile'; pause; return 1; }
        fi
        stealth="$(ask_yn 'Enable Stealth (wire padding and packet-header cosmetics)?' 'n')"
        src_raw="$(ask 'Forged source IPv4 list (comma separated; blank = real source)' '')"
        ipspoof_validate_source_list "$src_raw" || { err 'forged sources must be valid IPv4 addresses'; pause; return 1; }
        fec_data="$(ask 'FEC data packets (0 = off)' '0')"
        [[ "$fec_data" =~ ^[0-9]+$ && "$fec_data" -le 255 ]] || { err 'invalid FEC data count'; pause; return 1; }
        if (( fec_data > 0 )); then
          fec_parity="$(ask 'FEC parity packets' '1')"
          [[ "$fec_parity" =~ ^[0-9]+$ && "$fec_parity" -ge 1 && "$fec_parity" -lt "$fec_data" ]] || { err 'FEC parity must be >=1 and less than FEC data'; pause; return 1; }
        fi
        echo "  1) Turbo   2) Balance   3) Aggressive"
        preset_choice="$(ask 'How should the tunnel be tuned?' '1')"
        case "$preset_choice" in
          1) preset=turbo; txqueue_len=4096; sockbuf=8388608;;
          2) preset=balance; txqueue_len=1024; sockbuf=4194304;;
          3) preset=aggressive; txqueue_len=16384; sockbuf=33554432;;
          *) err 'invalid tuning preset'; pause; return 1;;
        esac
        advanced="$(ask_yn 'Fine-tune advanced settings?' 'n')"
        iface_name="$(ipspoof_free_iface)"
        if [[ "$advanced" == y ]]; then
          iface_name="$(ask 'TUN interface name' "$iface_name")"
          mtu="$(ask 'TUN MTU (auto-probed after start)' "$mtu")"
          auto_mtu="$(ask_yn 'Auto MTU detection?' 'y')"
          spoof_sockbuf="$(ask 'Spoof socket buffer (bytes)' "$spoof_sockbuf")"
          spoof_mtu="$(ask 'Spoof carrier MTU' "$spoof_mtu")"
          xdp_iface="$(ask 'XDP receive interface (blank = disabled)' '')"
          if [[ -n "$xdp_iface" ]] && ! ip link show "$xdp_iface" >/dev/null 2>&1; then err "interface ${xdp_iface} does not exist"; pause; return 1; fi
          peer_src="$(ask 'Expected Iran forged source IPv4 (optional)' '')"
          if [[ -n "$peer_src" ]] && ! ipspoof_valid_ipv4 "$peer_src"; then err 'invalid expected peer source IPv4'; pause; return 1; fi
          if [[ "$profile" == icmp || "$profile" == icmpv6 || "$uplink" == icmp || "$uplink" == icmpv6 || "$downlink" == icmp || "$downlink" == icmpv6 ]]; then
            icmp_reply="$(ask_yn 'Use request/reply ICMP pattern?' 'n')"
          fi
          mss_clamp="$(ask 'TCP MSS clamp (0 = automatic, -1 = off)' '0')"
          [[ "$mss_clamp" =~ ^-?[0-9]+$ && "$mss_clamp" -ge -1 && "$mss_clamp" -le 9000 ]] || { err 'invalid MSS clamp'; pause; return 1; }
        fi
      else
        err 'invalid setup method'; pause; return 1
      fi
      ;;
    *) err 'invalid role'; pause; return 1;;
  esac

  # Validate the shared and local answers before touching the host.
  ipspoof_valid_port "$port" || { err 'invalid tunnel port'; pause; return 1; }
  ipspoof_valid_ipv4 "$peer_real" || { err 'peer real address must be IPv4'; pause; return 1; }
  ipspoof_valid_tun_addr "$local_ip" || { err 'invalid local tunnel address'; pause; return 1; }
  ipspoof_valid_ipv4 "$peer_ip" || { err 'invalid peer tunnel address'; pause; return 1; }
  [[ "${local_ip%%/*}" != "$peer_ip" ]] || { err 'local and peer tunnel addresses must be different'; pause; return 1; }
  ipspoof_valid_name "$name" || { err 'name may contain only letters, digits, underscore and dash (max 32)'; pause; return 1; }
  [[ ! -e "$(ipspoof_conf_of "$name")" ]] || { err 'a tunnel with this name already exists'; pause; return 1; }
  [[ ! -e "$SERVICE_DIR/$(ipspoof_svc_of "$name").service" ]] || { err 'a systemd service with this name already exists'; pause; return 1; }
  [[ "$token" =~ ^[A-Za-z0-9._:+/=-]{16,256}$ ]] || { err 'token must be 16..256 safe characters'; pause; return 1; }
  ipspoof_validate_source_list "$src_raw" || { err 'forged sources must be valid IPv4 addresses'; pause; return 1; }
  if [[ -n "$peer_src" ]] && ! ipspoof_valid_ipv4 "$peer_src"; then err 'invalid expected peer source IPv4'; pause; return 1; fi
  [[ "$fec_data" =~ ^[0-9]+$ && "$fec_data" -le 255 && "$fec_parity" =~ ^[0-9]+$ && "$fec_parity" -le 255 ]] || { err 'invalid FEC values'; pause; return 1; }
  if (( fec_data == 0 && fec_parity != 0 )); then err 'FEC parity requires FEC data'; pause; return 1; fi
  case "$preset" in
    turbo) txqueue_len=4096; sockbuf=8388608;;
    balance) txqueue_len=1024; sockbuf=4194304;;
    aggressive) txqueue_len=16384; sockbuf=33554432;;
    *) err 'invalid tuning preset'; pause; return 1;;
  esac
  [[ "$spoof_sockbuf" =~ ^[0-9]+$ && "$spoof_sockbuf" -ge 262144 && "$spoof_sockbuf" -le 268435456 ]] || { err 'socket buffer must be 262144..268435456'; pause; return 1; }
  [[ "$spoof_mtu" =~ ^[0-9]+$ && "$spoof_mtu" -ge 576 && "$spoof_mtu" -le 9000 ]] || { err 'spoof MTU must be 576..9000'; pause; return 1; }
  [[ "$mtu" =~ ^[0-9]+$ && "$mtu" -ge 576 && "$mtu" -le 9000 ]] || { err 'TUN MTU must be 576..9000'; pause; return 1; }
  [[ "$mss_clamp" =~ ^-?[0-9]+$ && "$mss_clamp" -ge -1 && "$mss_clamp" -le 9000 ]] || { err 'invalid MSS clamp'; pause; return 1; }

  iface=""
  mapfile -t route_ifaces < <(ip -o -4 route show default 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="dev") print $(i+1)}' | sort -u)
  if (( ${#route_ifaces[@]} > 1 )); then
    echo "  Available uplinks: ${route_ifaces[*]}"
    iface="$(ask 'Egress interface (blank = automatic)' '')"
    if [[ -n "$iface" ]] && ! ip link show "$iface" >/dev/null 2>&1; then err "interface ${iface} does not exist"; pause; return 1; fi
  fi
  rpfilter=n
  if ipspoof_rpf_strict "$peer_real" "$iface"; then
    warn 'Strict reverse-path filtering may drop forged-source packets.'
    rpfilter="$(ask_yn 'Set the receiving interface rp_filter to loose mode (2)?' 'y')"
  fi
  iface_name="${iface_name:-$(ipspoof_free_iface)}"
  [[ "$iface_name" =~ ^[A-Za-z0-9_.-]{1,15}$ ]] || { err 'invalid TUN interface name (max 15 characters)'; pause; return 1; }
  if ip link show "$iface_name" >/dev/null 2>&1 || grep -Rqs "^iface = \"${iface_name}\"$" "$IPSOOF_CONF_DIR" 2>/dev/null; then err 'TUN interface name is already in use'; pause; return 1; fi

  if [[ "$role" == iran && -n "$ports" ]]; then
    [[ "$accept_udp" == true || "$accept_udp" == false ]] || accept_udp=false
    if [[ "$advanced" == y ]]; then
      [[ "$max_connections" =~ ^[0-9]+$ && "$bandwidth_mbps" =~ ^[0-9]+$ ]] || { err 'connection and bandwidth limits must be numeric'; pause; return 1; }
    fi
  fi

  srcs=()
  if [[ -n "$src_raw" ]]; then
    IFS=',' read -ra srcs <<< "$src_raw"
    local _si
    for _si in "${!srcs[@]}"; do srcs[$_si]="${srcs[$_si]//[[:space:]]/}"; done
  fi
  src_first="${srcs[0]:-}"
  src_list="$(IFS=,; echo "${srcs[*]}")"
  port_items=()
  if [[ -n "$ports" ]]; then
    IFS=',' read -ra port_items <<< "$ports"
    local _pi
    for _pi in "${!port_items[@]}"; do port_items[$_pi]="${port_items[$_pi]//[[:space:]]/}"; done
  fi
  ports_json="$(ipspoof_toml_array "${port_items[@]}")"
  src_json="$(ipspoof_toml_array "${srcs[@]}")"
  fake_tls=false
  if [[ "$stealth" == y && ( "$profile" == tcp || "$uplink" == tcp || "$downlink" == tcp ) ]]; then fake_tls=true; fi

  ipspoof_ensure_engine || { pause; return 1; }
  mkdir -p "$IPSOOF_CONF_DIR" "$IPSOOF_LOG_DIR" "$IPSOOF_STATE_DIR" || return 1
  local conf svc state
  conf="$(ipspoof_conf_of "$name")"
  {
    echo '# FsTunnel IP Spoof direct Layer-3 tunnel'
    echo '[l3]'
    printf 'mode = "%s"\n' "$mode"
    printf 'addr = "%s"\n' "$addr"
    printf 'token = "%s"\n' "$token"
    printf 'carrier = "spoof"\n'
    printf 'encap = "gre"\n'
    printf 'iface = "%s"\n' "$iface_name"
    printf 'local_ip = "%s"\n' "$local_ip"
    printf 'peer_ip = "%s"\n' "$peer_ip"
    printf 'mtu = %s\nauto_mtu = %s\n' "$mtu" "$([[ "$auto_mtu" == y ]] && echo true || echo false)"
    printf 'preset = "%s"\n' "$preset"
    printf 'txqueuelen = %s\nqdisc = "fq_codel"\n' "$txqueue_len"
    printf 'sockbuf = %s\n' "$sockbuf"
    (( fec_data > 0 )) && printf 'fec_data = %s\nfec_parity = %s\n' "$fec_data" "$fec_parity"
    (( mss_clamp != 0 )) && printf 'mss_clamp = %s\n' "$mss_clamp"
    printf 'spoof_profile = "%s"\n' "$profile"
    [[ -n "$uplink" ]] && printf 'spoof_uplink = "%s"\n' "$uplink"
    [[ -n "$downlink" ]] && printf 'spoof_downlink = "%s"\n' "$downlink"
    printf 'spoof_peer_ip = "%s"\n' "$peer_real"
    [[ -n "$src_first" ]] && printf 'spoof_src_ip = "%s"\n' "$src_first"
    (( ${#srcs[@]} > 1 )) && printf 'spoof_src_pool = %s\n' "$src_json"
    [[ -n "$iface" ]] && printf 'spoof_interface = "%s"\n' "$iface"
    [[ -n "$xdp_iface" ]] && printf 'spoof_xdp_interface = "%s"\n' "$xdp_iface"
    printf 'spoof_sockbuf = %s\nspoof_mtu = %s\n' "$spoof_sockbuf" "$spoof_mtu"
    [[ -n "$peer_src" ]] && printf 'spoof_peer_src_ip = "%s"\n' "$peer_src"
    printf 'spoof_icmp_reply = %s\n' "$([[ "$icmp_reply" == y ]] && echo true || echo false)"
    if [[ "$stealth" == y ]]; then
      printf 'spoof_ttl_jitter = true\nspoof_random_dscp = true\nspoof_shuffle_port = true\n'
      printf 'spoof_port_min = 49152\nspoof_port_max = 65535\nspoof_padding = true\nspoof_padding_max = 64\n'
      printf 'spoof_fake_tls = %s\n' "$fake_tls"
    fi
    if [[ "$role" == iran && -n "$ports" ]]; then
      printf 'ports = %s\naccept_udp = %s\n' "$ports_json" "$accept_udp"
      (( max_connections > 0 )) && printf 'max_connections = %s\n' "$max_connections"
      (( bandwidth_mbps > 0 )) && printf 'bandwidth_mbps = %s\n' "$bandwidth_mbps"
    fi
  } > "$conf" || return 1
  chmod 600 "$conf"

  if [[ "$role" == iran ]]; then
    ports_link="$(IFS=,; echo "${port_items[*]}")"
    setup_link="$(python3 "$IPSOOF_LINK" encode \
      "n=$name" "t=$token" "p=$port" "h=$local_public" "pr=$preset" "po=$ports_link" \
      "u=$accept_udp" "mt=$mtu" "li=$local_ip" "pi=$peer_ip" "fd=$fec_data" "fp=$fec_parity" \
      "lm=$mss_clamp" "am=$auto_mtu" "sp=$profile" "su=$uplink" "sd=$downlink" \
      "ss=$src_list" "sl=$stealth" "si=$icmp_reply")" || { err 'could not create Kharej setup link'; rm -f "$conf"; pause; return 1; }
  fi
  if [[ "$rpfilter" == y ]]; then touch "$IPSOOF_CONF_DIR/${name}.rpf-enabled"; chmod 600 "$IPSOOF_CONF_DIR/${name}.rpf-enabled"; fi
  ipspoof_write_service "$name" || { err 'could not create/start the systemd service'; pause; return 1; }
  sleep 2
  svc="$(ipspoof_svc_of "$name")"; state="$(systemctl is-active "$svc" 2>/dev/null)"
  banner
  echo "  ${G}IP Spoof tunnel created${N}"
  echo "  Name: ${name}"
  echo "  Service: ${svc} (${state})"
  echo "  Interface: ${iface_name} — ${local_ip} ↔ ${peer_ip}"
  echo "  Profile: ${profile}${uplink:+ / uplink ${uplink} / downlink ${downlink}}"
  echo "  Preset: ${preset} · MTU: ${mtu} · FEC: ${fec_data}/${fec_parity}"
  echo "  Peer real IPv4: ${peer_real}"
  echo "  Config: ${conf}"
  echo "  Log: $(ipspoof_log_of "$name")"
  if [[ "$role" == iran ]]; then
    echo
    echo "  ${W}Kharej setup link — it contains the shared token; send it privately only:${N}"
    echo "  ${C}${setup_link}${N}"
    echo "  Kharej: menu 9 → IP Spoof → Create → Kharej → Setup Link → paste this line."
  elif [[ "$link_mode" == y ]]; then
    echo
    echo "  ${D}Settings imported from the Iran setup link. This listener waits for the Iran server to dial in.${N}"
  else
    echo
    echo "  ${D}The Iran side must now be configured to dial this Kharej listener.${N}"
  fi
  if [[ "$state" == active ]]; then ok 'systemd enabled; automatic restart is active'; else warn "service state: ${state}; inspect the service log"; journalctl -u "$svc" -n 30 --no-pager; fi
  pause
}

ipspoof_test_menu(){
  local role token peer port attempts window maxloss sources output iface
  [[ -f "$IPSOOF_PROBE" ]] || { err 'IP Spoof tester file is missing'; pause; return; }
  banner
  echo "  ${G}UDP source reachability test${N}"
  echo "  ${D}Use only between servers you own or administer. Receiver first, then Sender.${N}"
  echo
  role="$(ask 'Role: 1=Receiver / 2=Sender' '1')"
  if [[ "$role" == 2 ]] && [[ "$(ask_yn 'Confirm that you control the receiver server?' 'n')" != y ]]; then return; fi
  token="$(ask_req 'Shared test token (same on both servers)')"
  [[ "$token" =~ ^[A-Za-z0-9._:+/=-]{16,256}$ ]] || { err 'test token must be 16..256 safe characters'; pause; return; }
  port="$(ask 'UDP test port' '45000')"; ipspoof_valid_port "$port" || { err 'invalid port'; pause; return; }
  attempts="$(ask 'Probes per source IP' '5')"; [[ "$attempts" =~ ^[0-9]+$ && "$attempts" -ge 1 && "$attempts" -le 20 ]] || { err 'attempts must be 1..20'; pause; return; }
  if [[ "$role" == 1 ]]; then
    window="$(ask 'Listen window in seconds' '60')"; [[ "$window" =~ ^[0-9]+$ && "$window" -ge 5 && "$window" -le 600 ]] || { err 'window must be 5..600 seconds'; pause; return; }
    maxloss="$(ask 'Pass threshold: maximum loss percent' '20')"
    [[ "$maxloss" =~ ^[0-9]+([.][0-9]+)?$ ]] && awk -v n="$maxloss" 'BEGIN{exit !(n>=0 && n<=100)}' || { err 'loss threshold must be 0..100'; pause; return; }
    output="$(ask 'Save passing IPs to file (optional)' '')"
    if [[ -n "$output" ]]; then
      python3 "$IPSOOF_PROBE" receiver --token "$token" --port "$port" --attempts "$attempts" --window "$window" --max-loss "$maxloss" --output "$output"
    else
      python3 "$IPSOOF_PROBE" receiver --token "$token" --port "$port" --attempts "$attempts" --window "$window" --max-loss "$maxloss"
    fi
  elif [[ "$role" == 2 ]]; then
    peer="$(ask_req 'Receiver real IPv4')"; ipspoof_valid_ipv4 "$peer" || { err 'receiver must be IPv4'; pause; return; }
    sources="$(ask_req 'Forged source IPs / CIDR / range / comma list / @file')"
    iface="$(ask 'Egress interface (blank = automatic)' '')"
    if [[ -n "$iface" ]] && ! ip link show "$iface" >/dev/null 2>&1; then err "interface ${iface} does not exist"; pause; return; fi
    python3 "$IPSOOF_PROBE" sender --token "$token" --peer "$peer" --port "$port" --attempts "$attempts" --sources "$sources" --iface "$iface"
  else
    err 'invalid role'
  fi
  pause
}

ipspoof_manage_one(){
  local id="$1" svc conf choice
  svc="$(ipspoof_svc_of "$id")"; conf="$(ipspoof_conf_of "$id")"
  while true; do
    banner
    echo "  ${W}Manage IP Spoof tunnel ${id}${N} — $(systemctl is-active "$svc" 2>/dev/null || echo unknown)"; hr
    echo "  1) Remove tunnel"
    echo "  2) Restart tunnel"
    echo "  3) View logs"
    echo "  4) Service status"
    echo "  5) Edit config"
    echo "  6) Stop and disable auto-start"
    echo "  7) Enable and start"
    echo "  0) Back"
    choice="$(ask 'choose' '')"
    case "$choice" in
      1)
        systemctl disable --now "$svc" >/dev/null 2>&1 || true
        ipspoof_rpf_release "$id"
        rm -f "$SERVICE_DIR/${svc}.service" "$conf" "$(ipspoof_log_of "$id")" "$IPSOOF_CONF_DIR/${id}.rpfdev" "$IPSOOF_CONF_DIR/${id}.rpf-enabled"
        systemctl daemon-reload
        ok "removed IP Spoof tunnel ${id}"
        pause; return;;
      2) systemctl restart "$svc" && ok 'restart requested' || err 'restart failed'; pause;;
      3) if [[ -f "$(ipspoof_log_of "$id")" ]]; then tail -n 100 -F "$(ipspoof_log_of "$id")"; else journalctl -u "$svc" -n 100 --no-pager; pause; fi;;
      4) systemctl status "$svc" --no-pager -l | head -30; pause;;
      5) ${EDITOR:-nano} "$conf"; systemctl restart "$svc"; pause;;
      6) systemctl disable --now "$svc" >/dev/null 2>&1 && ok 'stopped; automatic start disabled' || warn 'could not stop service'; pause;;
      7) systemctl enable --now "$svc" >/dev/null 2>&1 && ok 'enabled and started' || warn 'could not start service'; pause;;
      0) return;;
    esac
  done
}

ipspoof_manage(){
  local -a ids=(); local i id choice
  mapfile -t ids < <(ipspoof_list_ids)
  if (( ${#ids[@]} == 0 )); then warn 'no IP Spoof tunnels installed'; pause; return; fi
  banner
  echo "  ${W}IP Spoof tunnels${N}"; hr
  for i in "${!ids[@]}"; do id="${ids[$i]}"; printf '  %2d) %-22s %s\n' "$((i+1))" "$id" "$(systemctl is-active "$(ipspoof_svc_of "$id")" 2>/dev/null || echo unknown)"; done
  choice="$(ask 'select (0 to return)' '0')"
  [[ "$choice" =~ ^[0-9]+$ && "$choice" -ge 1 && "$choice" -le ${#ids[@]} ]] || return
  ipspoof_manage_one "${ids[$((choice-1))]}"
}

ipspoof_menu(){
  while true; do
    banner
    echo "  ${G}IP Spoof${N} — direct Layer-3 carrier"; hr
    echo "  1) Create IP Spoof tunnel"
    echo "  2) Manage IP Spoof tunnels"
    echo "  3) UDP source reachability tester"
    echo "  0) Back"
    case "$(ask 'select' '')" in
      1) ipspoof_create;;
      2) ipspoof_manage;;
      3) ipspoof_test_menu;;
      0) return;;
    esac
  done
}

ipspoof_status(){
  local id svc state iface profile
  while IFS= read -r id; do
    [[ -n "$id" ]] || continue
    svc="$(ipspoof_svc_of "$id")"; state="$(systemctl is-active "$svc" 2>/dev/null || echo unknown)"
    iface="$(sed -n 's/^iface *= *"\([^"]*\)".*/\1/p' "$(ipspoof_conf_of "$id")" | head -1)"
    profile="$(sed -n 's/^spoof_profile *= *"\([^"]*\)".*/\1/p' "$(ipspoof_conf_of "$id")" | head -1)"
    printf '  %-20s %-12s %s %s\n' "$id" "$state" "${profile:-spoof}" "${iface:+(${iface})}"
  done < <(ipspoof_list_ids)
}

# These two actions are called by the per-tunnel systemd unit.
if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  case "${1:-}" in
    --rpf-apply) ipspoof_rpf_apply "${2:-}";;
    --rpf-release) ipspoof_rpf_release "${2:-}";;
    *) echo 'This is an FsTunnel module; launch it from the FsTunnel menu.' >&2; exit 2;;
  esac
fi
