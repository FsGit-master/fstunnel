from pathlib import Path
import base64,gzip,hashlib,json,subprocess,tarfile
R=Path(__file__).resolve().parents[1]
S=(R/'install.sh').read_text(encoding='utf-8')
E=R/'engines/daggerconnect'
D=(E/'install.sh').read_text(encoding='utf-8')
W=(E/'DaggerConnect').read_bytes()
assert hashlib.sha256(W).hexdigest()=='8da689f9fe74759e21db6f8e5e9ef5cf34437ee3dfacaa9e64656f2fff47e4d8'
chunks=[]
for line in W.splitlines():
    if line.startswith(b'#CP_CORE:'): chunks.append(line[9:].strip())
    elif line==b'#CP_CORE_END': break
core=gzip.decompress(base64.b64decode(b''.join(chunks),validate=True))
assert len(core)==25988908 and hashlib.sha256(core).hexdigest()=='00faafdbac0fe0c202c5440335a0665c0bc959a63a322962b6c50d769f6e4eb7'
manifest=json.loads((E/'runtime-manifest.json').read_text())
archive=E/'runtime.tar.gz'
assert hashlib.sha256(archive.read_bytes()).hexdigest()==manifest['archive_sha256']
with tarfile.open(archive,'r:gz') as tf:
    ms={m.name:m for m in tf.getmembers()}
    assert set(ms)==set(manifest['files'])
    for n,m in ms.items(): assert m.isfile() and hashlib.sha256(tf.extractfile(m).read()).hexdigest()==manifest['files'][n]
for t in ('tcp','ws','wss','http','https','quantum','quantum+','tun','xhttp','xhttps','dc6','quantum-gaming','nova'):
    assert t in D, t
for role in ('server','client'):
    for mode in ('tcp','ws','wss','http','https','quantum','quantumplus','tun','xhttp','dc6','nova'):
        assert f'write_{role}_config_{mode}' in D, (role,mode)
assert 'if [[ "$cat" == "8" ]]; then GO_DAGGERCONNECT=1' in S
assert '[[ "$side" == "1" ]] && action=client || action=server' in S
assert 'fstunnel-dc-${id}.service' in S
assert 'ProtectSystem=full' in D and 'AmbientCapabilities=CAP_NET_ADMIN CAP_NET_RAW CAP_NET_BIND_SERVICE CAP_SYS_RESOURCE' in D
assert 'install -d -m 700 "$CONFIG_DIR"' in D
assert 'ensure_runtime_dependencies || error' in D and 'have_libpcap || error' in D
assert not (R/'engines/securelink').exists() and not (R/'engines/quantum').exists()
assert 'securelink' not in S.lower() and 'engines/quantum' not in S
assert 'DaggerConnect Installer' not in D and 'Patched By @CyberPatcher' not in D
assert 'This transport engine is managed by the FsTunnel menu.' in D
print('1.1.55: embedded core/runtime integrity, 13 transport declarations, FsTunnel integration, service isolation and legacy-module removal passed')

