#!/usr/bin/env bash
# Per-tunnel health guard installer. Each tunnel gets its own service and timer.
FST_GUARD_LIB="/usr/local/lib/fstunnel"
FST_GUARD_STATE="/var/lib/fstunnel/guard"
install_guard(){
  local unit="$1" kind="$2" config="$3" safe
  [[ "$unit" =~ ^[A-Za-z0-9_.@-]+$ ]] || { printf "FsTunnel guard: invalid unit name: %s\n" "$unit" >&2; return 1; }
  [[ "$kind" == native || "$kind" == quantum || "$kind" == process ]] || return 1
  install -d -m 755 "$FST_GUARD_LIB" "$SERVICE_DIR" || return 1
  install -d -m 700 "$FST_GUARD_STATE" || return 1
  if [[ -f "${BUNDLE_DIR}/guard.py" ]] && ! cmp -s "${BUNDLE_DIR}/guard.py" "${FST_GUARD_LIB}/guard.py" 2>/dev/null; then
    install -m 755 "${BUNDLE_DIR}/guard.py" "${FST_GUARD_LIB}/guard.py.new" || return 1
    mv -f "${FST_GUARD_LIB}/guard.py.new" "${FST_GUARD_LIB}/guard.py" || return 1
  fi
  [[ -x "${FST_GUARD_LIB}/guard.py" ]] || { printf "FsTunnel guard: runtime is missing.\n" >&2; return 1; }
  safe="fstunnel-guard-${unit}"
  cat > "${SERVICE_DIR}/${safe}.service" <<UNIT
[Unit]
Description=FsTunnel health guard for ${unit}
After=network-online.target
[Service]
Type=oneshot
ExecStart=/usr/bin/python3 ${FST_GUARD_LIB}/guard.py ${kind} ${unit} ${config}
Nice=10
CPUWeight=10
MemoryHigh=64M
MemoryMax=128M
TimeoutStartSec=20s
UNIT
  cat > "${SERVICE_DIR}/${safe}.timer" <<TIMER
[Unit]
Description=FsTunnel health monitor timer for ${unit}
[Timer]
OnBootSec=45s
OnUnitActiveSec=15s
RandomizedDelaySec=3s
AccuracySec=5s
Unit=${safe}.service
[Install]
WantedBy=timers.target
TIMER
  systemctl daemon-reload || return 1
  systemctl enable --now "${safe}.timer" >/dev/null 2>&1 || return 1
}
remove_guard(){
  local unit="$1" safe="fstunnel-guard-${1}" svcdir="${SERVICE_DIR:-/etc/systemd/system}"
  [[ "$unit" =~ ^[A-Za-z0-9_.@-]+$ ]] || return 1
  # Stop the timer and any currently-running oneshot before deleting this instance.
  systemctl disable --now "${safe}.timer" >/dev/null 2>&1 || true
  systemctl stop "${safe}.service" >/dev/null 2>&1 || true
  rm -f "${svcdir}/${safe}.timer" "${svcdir}/${safe}.service"
  rm -f "${FST_GUARD_STATE}/${unit}.json" "${FST_GUARD_STATE}/${unit}.tmp" "${FST_GUARD_STATE}/${unit}.lock"
  rmdir "${FST_GUARD_STATE}" 2>/dev/null || true
  systemctl daemon-reload >/dev/null 2>&1 || true
}
