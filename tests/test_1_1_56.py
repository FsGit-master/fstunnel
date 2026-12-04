from pathlib import Path
R=Path(__file__).resolve().parents[1]
S=(R/'install.sh').read_text(encoding='utf-8')
assert 'SCRIPT_VERSION="1.1.56"' in S
assert '[[ -f "$helper" && -f "$dc_installer" && -f "$dc_binary" ]]' in S
assert 'chmod 0755 "$helper" "$dc_installer" "$dc_binary"' in S
assert '[[ -x "$helper" && -x "$dc_binary" ]]' in S
assert '[[ "$side" == "1" ]] && action=client || action=server' in S
print('1.1.56: GitHub ZIP executable-bit recovery and Iran/client Kharej/server routing passed')
