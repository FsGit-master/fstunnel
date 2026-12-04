from pathlib import Path

root = Path(__file__).resolve().parents[1]
engine = (root / 'engines/pengu/install.sh').read_text()
manager = (root / 'install.sh').read_text()

assert 'INSTALL_DIR="/root/fstunnel/pengu"' in engine
assert 'BIN_PATH="/root/fstunnel/pengu/pengutunnel"' in engine
assert 'LOG=/root/fstunnel/pengu/keeper.log' in engine
assert 'migrate_legacy_install_dir(){' in engine
assert "sed -i 's|/root/pengutunnel|/root/fstunnel/pengu|g'" in engine
assert 'rm -rf -- "$legacy"' in engine
assert '/root/pengutunnel' not in manager
assert 'local pcfg="/root/fstunnel/pengu/${id}.toml"' in manager
assert '"/root/fstunnel/pengu/${id}.log"' in manager
assert '"/root/fstunnel/pengu/${pid}.toml"' in manager
print('1.1.49 path and migration tests passed')
