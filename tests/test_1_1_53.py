from pathlib import Path
ROOT=Path(__file__).resolve().parents[1]
S=(ROOT/'install.sh').read_text(encoding='utf-8')
D=(ROOT/'engines/daggerconnect/install.sh').read_text(encoding='utf-8')
assert 'GO_DAGGERCONNECT=1' in S and 'configure_daggerconnect' in S
assert 'CONFIG_DIR="/etc/fstunnel/daggerconnect"' in D
assert 'LAUNCHER="/usr/local/lib/fstunnel/daggerconnect/bin/DaggerLauncher"' in D
assert 'SERVICE_NAME="fstunnel-dc-${LABEL}"' in D
assert 'UMask=0077' in D and 'NoNewPrivileges=true' in D
assert 'ensure_runtime_dependencies || error' in D
assert 'have_libpcap || error' in D
print('1.1.53 regression: private paths, isolated service namespace and systemd hardening passed')
