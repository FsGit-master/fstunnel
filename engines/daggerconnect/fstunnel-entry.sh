#!/usr/bin/env bash
set -o pipefail
HERE="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
INSTALLER="${HERE}/install.sh"
WRAPPER="${HERE}/DaggerConnect"
WRAPPER_SHA256="8da689f9fe74759e21db6f8e5e9ef5cf34437ee3dfacaa9e64656f2fff47e4d8"
CORE_SHA256="00faafdbac0fe0c202c5440335a0665c0bc959a63a322962b6c50d769f6e4eb7"
RUNTIME_SHA256="4a330bd6b3a5a1e2f2c397c13d113c4b989a941fe59e1a8c8ebd463e0b81c1ec"
case "${1:-}" in
  --check)
    set -e
    [[ -f "$WRAPPER" && -f "$INSTALLER" && -f "${HERE}/runtime.tar.gz" && -f "${HERE}/runtime-manifest.json" ]] || exit 1
    [[ "$(sha256sum "$WRAPPER" | awk '{print $1}')" == "$WRAPPER_SHA256" ]] || { echo 'Transport wrapper checksum mismatch' >&2; exit 1; }
    [[ "$(sha256sum "${HERE}/runtime.tar.gz" | awk '{print $1}')" == "$RUNTIME_SHA256" ]] || { echo 'Compatibility runtime checksum mismatch' >&2; exit 1; }
    (cd "$HERE" && sha256sum -c SHA256SUMS >/dev/null)
    bash -n "$INSTALLER"
    bash -n "$WRAPPER"
    python3 - "$WRAPPER" "$HERE/runtime.tar.gz" "$HERE/runtime-manifest.json" "$CORE_SHA256" <<'PY'
import base64,gzip,hashlib,json,pathlib,sys,tarfile
wrapper,archive,manifest,core_sha=sys.argv[1:]
chunks=[]
with open(wrapper,'rb') as f:
    for line in f:
        if line.startswith(b'#CP_CORE:'): chunks.append(line[9:].strip())
        elif line == b'#CP_CORE_END\n': break
if not chunks: raise SystemExit('embedded core payload missing')
core=gzip.decompress(base64.b64decode(b''.join(chunks),validate=True))
if len(core)!=25988908 or hashlib.sha256(core).hexdigest()!=core_sha: raise SystemExit('embedded core integrity check failed')
d=json.load(open(manifest)); want=d.get('files',{})
with tarfile.open(archive,'r:gz') as t:
    members=t.getmembers()
    if len(members)!=len(want) or {m.name for m in members}!=set(want): raise SystemExit('runtime manifest member set mismatch')
    for m in members:
        if not m.isfile() or pathlib.PurePosixPath(m.name).name!=m.name: raise SystemExit('unsafe runtime member')
        if hashlib.sha256(t.extractfile(m).read()).hexdigest()!=want[m.name]: raise SystemExit('runtime member checksum mismatch: '+m.name)
PY
    "$WRAPPER" --version | grep -q 'v5.0.0' || { echo 'Core version smoke test failed' >&2; exit 1; }
    echo 'Bundled transport engine v5.0.0: wrapper, embedded core and compatibility runtime OK'
    ;;
  server|client)
    [[ "$EUID" -eq 0 ]] || { echo 'Run as root.' >&2; exit 1; }
    # shellcheck source=/dev/null
    source "$INSTALLER"
    if [[ "$1" == server ]]; then install_server; else install_client; fi
    ;;
  *) echo 'Usage: fstunnel-entry.sh {server|client|--check}' >&2; exit 2 ;;
esac
