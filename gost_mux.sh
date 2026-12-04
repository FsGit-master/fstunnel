# FsTunnel GOST-backed multiplexed transport component.
# Upstream engine: github.com/go-gost/gost (MIT); installed separately with upstream checksum verification.

GOST_VERSION="v3.3.3"
GOST_ASSET="gost_3.3.3_linux_amd64.tar.gz"
GOST_SHA256="f4c1255dc892a7014c0ad6e5f1c3573108f7bea4403f04f21873406ab58aa666"
GOST_DIR="/root/fstunnel/engines/gost"
GOST_BIN="${GOST_DIR}/bin/gost"
GOST_CONF_DIR="${GOST_DIR}/configs"
GOST_LOG_DIR="${GOST_DIR}/logs"

list_gost_ids(){
  local f
  for f in "${SERVICE_DIR}"/fstunnel-fsmux-*.service; do
    [[ -e "$f" ]] || continue
    grep -Fq "ExecStart=${GOST_BIN} -C ${GOST_CONF_DIR}/" "$f" 2>/dev/null || continue
    basename "$f" | sed 's/^fstunnel-fsmux-//;s/\.service$//'
  done
}
count_gost(){ list_gost_ids | wc -l; }
svc_of_gost(){ printf 'fstunnel-fsmux-%s' "$1"; }
log_of_gost(){ printf '%s/%s.log' "$GOST_LOG_DIR" "$1"; }


ensure_gost_prereqs(){
  local miss=() core_needed=0
  command -v curl >/dev/null 2>&1 || miss+=(curl)
  command -v tar >/dev/null 2>&1 || miss+=(tar)
  command -v openssl >/dev/null 2>&1 || miss+=(openssl)
  command -v python3 >/dev/null 2>&1 || miss+=(python3)
  command -v sha256sum >/dev/null 2>&1 || core_needed=1
  command -v base64 >/dev/null 2>&1 || core_needed=1
  command -v install >/dev/null 2>&1 || core_needed=1
  (( core_needed == 1 )) && miss+=(coreutils)
  command -v awk >/dev/null 2>&1 || miss+=(gawk)
  [[ -f /etc/ssl/certs/ca-certificates.crt || -f /etc/pki/tls/certs/ca-bundle.crt ]] || miss+=(ca-certificates)
  [[ ${#miss[@]} -eq 0 ]] && return 0
  if command -v apt-get >/dev/null 2>&1; then
    DEBIAN_FRONTEND=noninteractive apt-get update -qq || { err "apt update failed while installing FsMux prerequisites"; return 1; }
    DEBIAN_FRONTEND=noninteractive apt-get install -y -qq "${miss[@]}" >/dev/null || { err "could not install FsMux prerequisites: ${miss[*]}"; return 1; }
  elif command -v yum >/dev/null 2>&1; then
    yum install -y -q "${miss[@]}" >/dev/null || { err "could not install FsMux prerequisites: ${miss[*]}"; return 1; }
  else
    err "missing FsMux prerequisites: ${miss[*]}"; return 1
  fi
}

ensure_gost(){
  ensure_gost_prereqs || return 1
  if [[ -x "$GOST_BIN" ]] && "$GOST_BIN" -V 2>&1 | grep -Fq "gost ${GOST_VERSION#v} "; then
    [[ -f "${GOST_DIR}/LICENSE" ]] || install -m 0644 "${BUNDLE_DIR}/LICENSE-GOST.txt" "${GOST_DIR}/LICENSE"
    return 0
  fi
  echo "  ${D}Installing FsMux runtime ${GOST_VERSION} (official SHA-256 pinned).${N}"
  command -v curl >/dev/null 2>&1 || { err "curl is required to download the GOST engine"; return 1; }
  command -v tar >/dev/null 2>&1 || { err "tar is required to unpack the GOST engine"; return 1; }
  mkdir -p "${GOST_DIR}/bin" "${GOST_CONF_DIR}" "${GOST_LOG_DIR}" || { err "cannot create ${GOST_DIR}"; return 1; }
  local tmpdir archive actual
  tmpdir="$(mktemp -d)" || return 1
  archive="${tmpdir}/${GOST_ASSET}"
  if ! curl -fsSL --retry 3 "https://github.com/go-gost/gost/releases/download/${GOST_VERSION}/${GOST_ASSET}" -o "$archive"; then
    rm -rf "$tmpdir"; err "could not download the pinned GOST release"; return 1
  fi
  actual="$(sha256sum "$archive" | awk '{print $1}')"
  if [[ "$actual" != "$GOST_SHA256" ]]; then
    rm -rf "$tmpdir"; err "GOST release checksum mismatch; nothing installed"; return 1
  fi
  if ! tar -xzf "$archive" -C "$tmpdir" gost || [[ ! -f "${tmpdir}/gost" ]]; then
    rm -rf "$tmpdir"; err "could not extract the GOST executable"; return 1
  fi
  install -m 0755 "${tmpdir}/gost" "${GOST_BIN}.tmp.$$" || { rm -rf "$tmpdir"; err "could not install GOST"; return 1; }
  mv -f "${GOST_BIN}.tmp.$$" "$GOST_BIN" || { rm -f "${GOST_BIN}.tmp.$$"; rm -rf "$tmpdir"; err "could not activate GOST"; return 1; }
  rm -rf "$tmpdir"
  "$GOST_BIN" -V 2>&1 | grep -Fq "gost ${GOST_VERSION#v} " || { err "installed GOST version mismatch"; return 1; }
  install -m 0644 "${BUNDLE_DIR}/LICENSE-GOST.txt" "${GOST_DIR}/LICENSE" || { err "could not retain the GOST MIT license"; return 1; }
  cat > "${GOST_DIR}/UPSTREAM.txt" <<EOF2
FsTunnel uses the GOST transport engine as a separately installed component.
Upstream: https://github.com/go-gost/gost
Version: ${GOST_VERSION}
Release asset: ${GOST_ASSET}
SHA-256: ${GOST_SHA256}
License: MIT (see LICENSE)
The GOST executable is downloaded at install time and is not bundled in FsTunnel archives.
EOF2
  ok "FsTunnel Mux engine installed and SHA-256 verified"
}

_gost_tls_transport(){
  case "$1" in mtls|mwss|grpc|h2|quic) return 0;; *) return 1;; esac
}
_gost_mux_transport(){
  case "$1" in mtcp|mtls|mws|mwss) return 0;; *) return 1;; esac
}

gost_default_pool(){
  local cores active value
  cores="$(nproc 2>/dev/null || getconf _NPROCESSORS_ONLN 2>/dev/null || echo 1)"; [[ "$cores" =~ ^[0-9]+$ && "$cores" -ge 1 ]] || cores=1
  active="$(systemctl list-units --type=service --state=running --no-legend 'fstunnel-*.service' 'eztunnel-*.service' 'gost-*.service' 2>/dev/null | awk '$1 !~ /^fstunnel-guard-/ && $1 !~ /\.firewall\.service$/ {n++} END{print n+0}')"
  [[ "$active" =~ ^[0-9]+$ ]] || active=0
  active=$((active + $(list_quantum_ids | while IFS= read -r qid; do systemctl is-active --quiet "$qid.service" && echo 1; done | wc -l)))
  value=$(( cores / (active + 1) ))
  (( value < 1 )) && value=1
  (( value > 4 )) && value=4
  printf '%s\n' "$value"
}

configure_gost_mux(){
  local side="$1" transport choice direction role mux_type="smux" carrier_proto="TCP"
  local id port peer username password server_name cert_file key_file ca_file cert_b64
  local forwards="" udp_forward="n" pool="2" conf svc log_file forward_profile=""

  echo; echo "  ${W}FsTunnel multiplex transports${N}"
  echo "   ${W}1${N}) TCP Mux       ${D}— MTCP + SMUX/Yamux${N}"
  echo "   ${W}2${N}) WS Mux        ${D}— MWS / HTTP Upgrade + SMUX/Yamux (plain WS)${N}"
  echo "   ${W}3${N}) WSS Mux       ${D}— MWSS / HTTP Upgrade + TLS + SMUX/Yamux${N}"
  echo "   ${W}4${N}) TLS Mux       ${D}— MTLS + SMUX/Yamux${N}"
  echo "   ${W}5${N}) HTTP/2 Mux    ${D}— H2 native multiplexing over TLS${N}"
  echo "   ${W}6${N}) gRPC Mux      ${D}— HTTP/2 bidirectional streams (upstream Alpha)${N}"
  echo "   ${W}7${N}) QUIC Mux      ${D}— native QUIC streams over UDP/TLS 1.3${N}"
  echo "   ${W}8${N}) KCP Mux       ${D}— KCP + AES + built-in SMUX${N}"
  choice="$(ask 'select transport' '3')"
  case "$choice" in
    1) transport=mtcp;; 2) transport=mws;; 3) transport=mwss;; 4) transport=mtls;;
    5) transport=h2;; 6) transport=grpc;; 7) transport=quic;; 8) transport=kcp;;
    *) err "invalid transport"; pause; return;;
  esac
  [[ "$transport" == "kcp" || "$transport" == "quic" ]] && carrier_proto="UDP"

  if _gost_mux_transport "$transport"; then
    echo; echo "  ${D}Multiplexer backend (must match on both servers):${N}"
    echo "   ${W}1${N}) SMUX ${D}(recommended default)${N}"
    echo "   ${W}2${N}) Yamux"
    [[ "$(ask 'select backend' '1')" == "2" ]] && mux_type=yamux
  fi
  if [[ "$transport" == "mtcp" || "$transport" == "mws" ]]; then
    warn "${transport} carries data and relay credentials without transport encryption."
    [[ "$(ask_yn 'continue with this unencrypted carrier?' 'n')" == "y" ]] || { pause; return; }
  fi
  ensure_gost || { pause; return; }

  echo; echo "  ${W}Direction${N}"
  echo "   ${W}1${N}) reverse ${G}(recommended)${N} — Kharej dials Iran"
  echo "   ${W}2${N}) direct            — Iran dials Kharej"
  direction="$(ask 'select' '1')"
  [[ "$direction" == "2" ]] && direction=direct || direction=reverse
  if { [[ "$side" == "1" && "$direction" == reverse ]] || [[ "$side" == "2" && "$direction" == direct ]]; }; then
    role=server
  else
    role=client
  fi

  id="$(ask 'tunnel name (letters/digits/-, used in file + service names)' "mux$(( RANDOM % 900 + 100 ))")"
  id="$(printf '%s' "$id" | tr -cd 'A-Za-z0-9_-')"
  id="${id,,}"
  [[ -n "$id" ]] || { err "invalid tunnel name"; pause; return; }
  svc="$(svc_of_gost "$id")"
  pool="$(gost_default_pool)"
  [[ -e "${SERVICE_DIR}/${svc}.service" ]] && { err "a GOST tunnel named '${id}' already exists"; pause; return; }
  [[ -e "${SERVICE_DIR}/fstunnel-${id}.service" || -e "${SERVICE_DIR}/eztunnel-${id}.service" ]] && { err "this tunnel name is already used"; pause; return; }

  if [[ "$role" == server ]]; then
    port="$(ask "carrier listen port (${carrier_proto})" '443')"
    [[ "$port" =~ ^[0-9]+$ ]] && (( port >= 1 && port <= 65535 )) || { err "invalid port"; pause; return; }
    local ss_proto="-ltn"
    [[ "$carrier_proto" == "UDP" ]] && ss_proto="-lun"
    if command -v ss >/dev/null 2>&1 && ss -H "$ss_proto" 2>/dev/null | awk -v p=":${port}" '$4 ~ p"$" {found=1} END{exit !found}'; then
      err "carrier port ${port}/${carrier_proto} is already in use on this server; choose a free port"
      pause; return
    fi
    username="fs$(openssl rand -hex 6 2>/dev/null)"
    password="$(openssl rand -hex 32 2>/dev/null)"
    [[ -n "$username" && -n "$password" ]] || { err "openssl is required to generate strong credentials"; pause; return; }
    echo; echo "  ${W}Copy these credentials to the dialing server:${N}"
    echo "  username: ${W}${username}${N}"
    echo "  password: ${W}${password}${N}"
  else
    peer="$(ask_req 'peer public IP / hostname (the server side)')"
    port="$(ask "peer carrier port (${carrier_proto})" '443')"
    [[ "$port" =~ ^[0-9]+$ ]] && (( port >= 1 && port <= 65535 )) || { err "invalid peer port"; pause; return; }
    username="$(ask_req 'shared username from the server side')"
    password="$(ask_req 'shared password from the server side')"
    [[ "$username" =~ ^[A-Za-z0-9_-]{8,64}$ && "$password" =~ ^[a-fA-F0-9]{64}$ ]] || { err "shared credentials are incomplete or malformed; copy them exactly from the server side"; pause; return; }
  fi

  server_name="fs-${id//_/-}.internal"
  cert_file="${GOST_CONF_DIR}/${id}-server.crt"
  key_file="${GOST_CONF_DIR}/${id}-server.key"
  ca_file="${GOST_CONF_DIR}/${id}-peer-ca.crt"
  if _gost_tls_transport "$transport"; then
    if [[ "$role" == server ]]; then
      command -v openssl >/dev/null 2>&1 || { err "openssl is required for certificate generation"; pause; return; }
      mkdir -p "$GOST_CONF_DIR" || return
      if ! openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -sha256 -nodes -days 3650 \
        -keyout "$key_file" -out "$cert_file" -subj "/CN=${server_name}" \
        -addext "basicConstraints=critical,CA:TRUE" \
        -addext "keyUsage=critical,digitalSignature,keyCertSign" \
        -addext "extendedKeyUsage=serverAuth" \
        -addext "subjectAltName=DNS:${server_name}" >/dev/null 2>&1; then
        err "could not generate the pinned TLS certificate"; pause; return
      fi
      chmod 600 "$key_file"; chmod 644 "$cert_file"
      cert_b64="$(base64 "$cert_file" | tr -d '\n')"
      echo; echo "  ${W}Copy this certificate (one line) to the dialing server:${N}"
      echo "$cert_b64"
      echo "  ${D}TLS server name: ${server_name}${N}"
    else
      cert_b64="$(ask_req 'paste the server certificate base64 line')"
      mkdir -p "$GOST_CONF_DIR" || return
      if ! printf '%s' "$cert_b64" | base64 -d > "$ca_file" 2>/dev/null || ! openssl x509 -in "$ca_file" -noout >/dev/null 2>&1; then
        rm -f "$ca_file"; err "invalid server certificate"; pause; return
      fi
      # Derive the verification name from the pinned certificate itself. This removes
      # manual SNI typing and prevents a typo from weakening certificate-name validation.
      server_name="$(openssl x509 -in "$ca_file" -noout -ext subjectAltName 2>/dev/null | sed -n 's/.*DNS:\([^, ]*\).*/\1/p' | head -n 1)"
      if [[ -z "$server_name" ]]; then
        server_name="$(openssl x509 -in "$ca_file" -noout -subject -nameopt RFC2253 2>/dev/null | sed -n 's/.*CN=\([^,]*\).*/\1/p' | head -n 1)"
      fi
      [[ "$server_name" =~ ^[A-Za-z0-9.-]{1,253}$ ]] || { rm -f "$ca_file"; err "certificate has no usable DNS SAN/CN; cannot auto-detect TLS server name"; pause; return; }
      chmod 600 "$ca_file"
      echo "  ${G}TLS server name auto-detected from certificate: ${server_name}${N}"
    fi
  fi

  if [[ "$role" == server ]]; then
    echo; echo "  ${D}Define the port-forward profile once; the matching peer will consume it.${N}"
    echo "  ${D}Format: PUBLIC=PEER_TARGET (e.g. 2233=2233,8443=443); ranges: 20000-20010${N}"
    forwards="$(ask 'TCP port mappings (blank = no forwarding)' '')"
    if [[ -n "$forwards" ]]; then
      if ! python3 - "$BUNDLE_DIR/gost_config.py" "$forwards" <<'PYMAP' >/dev/null 2>&1
import importlib.util,sys
spec=importlib.util.spec_from_file_location('gost_config',sys.argv[1]); m=importlib.util.module_from_spec(spec); spec.loader.exec_module(m); m.parse_mappings(sys.argv[2])
PYMAP
      then err "invalid port mapping; use PUBLIC=TARGET pairs or same-port ranges"; pause; return; fi
      udp_forward="$(ask_yn 'Forward UDP traffic too?' 'n')"
    fi
    forward_profile="$(python3 -c 'import base64,json,sys; print(base64.b64encode(json.dumps({"v":1,"forwards":sys.argv[1],"udp":sys.argv[2]},separators=(",",":")).encode()).decode())' "$forwards" "$udp_forward")"
    echo; echo "  ${W}Forward profile — copy this to the dialing endpoint:${N}"
    echo "  ${G}${forward_profile}${N}"
  else
    echo; echo "  ${D}Paste the forwarding profile printed by the public/listening endpoint.${N}"
    forward_profile="$(ask 'forward profile (blank = enter mappings manually)' '')"
    if [[ -n "$forward_profile" ]]; then
      local _decoded
      _decoded="$(python3 - "$BUNDLE_DIR/gost_config.py" "$forward_profile" <<'PYDEC' 2>/dev/null
import base64,importlib.util,json,sys
spec=importlib.util.spec_from_file_location('gost_config',sys.argv[1]); m=importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
d=json.loads(base64.b64decode(sys.argv[2],validate=True)); assert d.get('v')==1
f=d.get('forwards',''); u=d.get('udp','n');
if f: m.parse_mappings(f)
assert u in ('y','n')
print(f); print(u)
PYDEC
      )" || { err "invalid forwarding profile; paste the exact line from the server"; pause; return; }
      forwards="$(printf '%s\n' "$_decoded" | sed -n '1p')"
      udp_forward="$(printf '%s\n' "$_decoded" | sed -n '2p')"
    else
      echo "  ${D}Format: PUBLIC=PEER_TARGET; example 2233=2233,8443=443${N}"
      forwards="$(ask 'TCP port mappings (blank = none)' '')"
      [[ -n "$forwards" ]] && udp_forward="$(ask_yn 'Forward UDP traffic too?' 'n')"
    fi
    local pool_default; pool_default="$(gost_default_pool)"
    pool="$(ask 'parallel carrier connections (1-16; balances new connections, not one single transfer)' "$pool_default")"
    [[ "$pool" =~ ^[0-9]+$ && "$pool" -ge 1 && "$pool" -le 16 ]] || pool="$pool_default"
  fi

  mkdir -p "$GOST_CONF_DIR" "$GOST_LOG_DIR" || { err "cannot create GOST directories"; pause; return; }
  conf="${GOST_CONF_DIR}/${id}.json"
  python3 "${BUNDLE_DIR}/gost_config.py" \
    --output "$conf" --role "$role" --direction "$direction" --transport "$transport" \
    --port "$port" --peer "$peer" --username "$username" --password "$password" \
    --mux-type "$mux_type" --pool "$pool" --cert-file "$cert_file" --key-file "$key_file" \
    --ca-file "$ca_file" --server-name "$server_name" --forwards "$forwards" --udp-forward "$udp_forward"
  local py_rc=$?
  if [[ "$py_rc" != 0 ]]; then err "invalid port mapping or GOST configuration"; rm -f "$conf"; pause; return; fi
  chmod 600 "$conf"
  if ! "$GOST_BIN" -C "$conf" -O json >/dev/null 2>"${GOST_LOG_DIR}/${id}.validate.log"; then
    err "GOST rejected the generated configuration; nothing was started"
    tail -n 20 "${GOST_LOG_DIR}/${id}.validate.log" 2>/dev/null
    rm -f "$conf"; pause; return
  fi

  cat > "${SERVICE_DIR}/${svc}.service" <<EOF2
[Unit]
Description=FsTunnel multiplex transport ${id} (${transport}, ${role})
After=network-online.target
Wants=network-online.target
StartLimitIntervalSec=0
[Service]
Type=simple
Environment=GOST_LOGGER_LEVEL=info
Environment=GOMAXPROCS=${pool}
ExecStartPre=-/bin/sh -c 'truncate -s 0 $(log_of_gost "$id")'
ExecStart=${GOST_BIN} -C ${conf}
Restart=always
RestartSec=1
LimitNOFILE=1048576
StandardOutput=append:$(log_of_gost "$id")
StandardError=append:$(log_of_gost "$id")
[Install]
WantedBy=multi-user.target
EOF2
  systemctl daemon-reload
  systemctl enable --now "$svc" >/dev/null 2>&1
  install_guard "$svc" process "$conf"
  sleep 2
  if [[ "$(systemctl is-active "$svc" 2>/dev/null)" != active ]]; then
    err "FsTunnel ${id} did not start; latest log:"
    tail -n 35 "$(log_of_gost "$id")" 2>/dev/null
    pause; return
  fi
  ok "FsTunnel ${W}${id}${N} (${transport}/${role}) — active"
  echo "  ${D}config: ${conf}   log: $(log_of_gost "$id")${N}"
  echo "  ${D}manage: systemctl {status|restart|stop} ${svc}${N}"
  if [[ "$role" == client ]]; then
    echo "  ${D}The carrier server must be running with matching transport, port and credentials. Pool nodes balance separate connections; they do not combine one transfer into multiple lanes.${N}"
    echo "  ${D}Port forwards: ${forwards:-none}; UDP: ${udp_forward}; carrier nodes: ${pool}${N}"
  else
    echo "  ${D}Open carrier port ${port}/${carrier_proto} and configure the dialing peer with matching settings.${N}"
  fi
  pause
}
