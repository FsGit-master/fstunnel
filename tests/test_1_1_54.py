from pathlib import Path
ROOT=Path(__file__).resolve().parents[1]
S=(ROOT/'install.sh').read_text(encoding='utf-8')
D=(ROOT/'engines/daggerconnect/install.sh').read_text(encoding='utf-8')
for t in ('tcp','ws','wss','http','https','quantum','quantum+','tun','xhttp','xhttps','dc6','quantum-gaming','nova'):
    assert t in D, t
assert 'bash "$helper" "$action"' in S
assert 'elif [[ "$kind" == "dagger" ]]' in S
assert 'Advanced transport status' in S
assert 'This transport engine is managed by the FsTunnel menu.' in D
print('1.1.54 regression: all v5 transport choices, integrated management and no standalone menu passed')
