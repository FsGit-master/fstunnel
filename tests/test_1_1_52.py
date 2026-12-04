from pathlib import Path
ROOT=Path(__file__).resolve().parents[1]
S=(ROOT/'install.sh').read_text(encoding='utf-8')
assert 'SecureLink' not in S and 'securelink' not in S.lower()
assert not (ROOT/'engines/securelink').exists()
assert 'configure_daggerconnect "$side"' in S
assert 'list_dagger_ids' in S and 'svc_of_dagger' in S
print('1.1.52 migration regression: SecureLink module removed and FsTunnel transport integration present')
