from pathlib import Path
ROOT=Path(__file__).resolve().parents[1]
S=(ROOT/'install.sh').read_text(encoding='utf-8')
assert not (ROOT/'engines/quantum').exists(), 'legacy Dagger v4.3.1 engine must not ship'
assert 'engines/quantum/quantum-installer.sh' not in S
assert 'FSTUNNEL_QUANTUM_ACTION=install-engine' not in S
assert 'GO_DAGGERCONNECT=1' in S
print('1.1.51 compatibility check: legacy Dagger v4 engine removed; v5 transport entry retained')
