from pathlib import Path
import importlib.util
import os
import re
import subprocess
import tempfile
import sys
sys.dont_write_bytecode = True

root = Path(__file__).resolve().parents[1]
installer = (root / "install.sh").read_text(encoding="utf-8")
module = (root / "engines/ipspoof/ipspoof.sh").read_text(encoding="utf-8")
probe = (root / "engines/ipspoof/probe.py").read_text(encoding="utf-8")
notice = (root / "engines/ipspoof/UPSTREAM-NOTICE.txt").read_text(encoding="utf-8")
readme = (root / "engines/ipspoof/README-fa.txt").read_text(encoding="utf-8")
link_spec = importlib.util.spec_from_file_location("sharelink", root / "engines/ipspoof/sharelink.py")
sharelink = importlib.util.module_from_spec(link_spec)
link_spec.loader.exec_module(sharelink)

assert re.search(r'SCRIPT_VERSION="1\.1\.\d+"', installer)
assert 'source "${BUNDLE_DIR}/engines/ipspoof/ipspoof.sh"' in installer
assert 'echo "  ${B}[9]${N} IP Spoof' in installer
assert 'echo "  ${B}[10]${N} Network optimization' in installer
assert '9) ipspoof_menu' in installer
assert '10) run_network_optimizer' in installer

optimizer = installer.split("run_network_optimizer(){", 1)[1].split("\n}\n\nmenu(){", 1)[0]
assert "ensure_eztunnel" not in optimizer
assert "EZT_BIN" not in optimizer
assert "sysctl -w" in installer
assert "NETOPT_CONF=\"/etc/sysctl.d/zz-fstunnel-network-optimization.conf\"" in installer
assert 'refusing to overwrite an existing sysctl file' in installer
assert "netopt_undo" in installer

assert 'IPSOOF_VERSION="v2.0.0"' in module
assert 'IPSOOF_ARCHIVE_SHA256="6e38749a1d749cbf11eb293457ddc94142a96659350acf6047fc7ef44a6115d3"' in module
assert 'tar -xOzf "$archive" backpack' in module
assert '"$staged" -v' in module
assert 'carrier = "spoof"' in module
assert 'spoof_profile' in module and 'spoof_src_pool' in module
assert 'spoof_peer_ip' in module and 'spoof_xdp_interface' in module
assert 'Restart=always' in module and 'RestartSec=2' in module
assert 'ipspoof_rpf_strict' in module and 'rpf-enabled' in module
assert 'fstunnel-ipspoof-' in module
assert 'ipspoof_manage_one' in installer and 'ipspoof_status' in installer
assert 'Stop and disable auto-start' in module and 'Enable and start' in module
assert 'ipspoof_rpf_release' in installer and 'NETOPT_BACKUP' in installer
assert 'port_protocol' not in module

assert 'IP_HDRINCL' in probe
assert 'hmac.compare_digest' in probe
assert 'MAX_CANDIDATES = 512' in probe
assert 'No authenticated probes arrived' in probe
link = sharelink.encode(["n=ipspoof-test", "t=" + "a" * 32, "p=9000", "h=203.0.113.10", "li=10.253.0.1/30", "pi=10.253.0.2", "sp=udp", "am=n", "sl=y", "ss=198.51.100.10"])
link_data = sharelink.decode(link)
assert link.startswith("fstunnel-ipspoof://1.") and link_data["am"] is False and link_data["sl"] is True
assert link_data["h"] == "203.0.113.10" and link_data["ss"] == "198.51.100.10"

# Shared uplink rp_filter state is restored only after the final tunnel stops.
with tempfile.TemporaryDirectory() as td:
    td = Path(td)
    conf, state, bindir = td / "conf", td / "state", td / "bin"
    conf.mkdir(); state.mkdir(); bindir.mkdir()
    (conf / "a.rpfdev").write_text("eth0\n")
    (conf / "b.rpfdev").write_text("eth0\n")
    (state / "rpf-eth0.orig").write_text("1\n")
    log = td / "sysctl.log"
    fake_sysctl = bindir / "sysctl"
    fake_sysctl.write_text("#!/bin/sh\nprintf '%s\\n' \"$*\" >> \"$SYSCTL_LOG\"\n")
    fake_sysctl.chmod(0o755)
    helper = root / "engines/ipspoof/ipspoof.sh"
    lines = [
        f'source "{helper}"',
        f'IPSOOF_CONF_DIR="{conf}"',
        f'IPSOOF_STATE_DIR="{state}"',
        'ipspoof_rpf_release a',
        f'test ! -e "{conf / "a.rpfdev"}" && test -e "{conf / "b.rpfdev"}" && test -e "{state / "rpf-eth0.orig"}" || exit 11',
        'ipspoof_rpf_release b',
        f'test ! -e "{conf / "b.rpfdev"}" && test ! -e "{state / "rpf-eth0.orig"}" || exit 12',
    ]
    env = os.environ.copy()
    env["PATH"] = str(bindir) + os.pathsep + env["PATH"]
    env["SYSCTL_LOG"] = str(log)
    subprocess.run(["bash", "-c", "\n".join(lines)], env=env, check=True)
    assert log.read_text().strip() == "-w net.ipv4.conf.eth0.rp_filter=1"
assert 'does not run' in notice and 'AGPL-3.0' in notice
assert 'گزینه 9' in readme and 'fstunnel-ipspoof-' in readme
assert 'Setup Link' in module and 'IPSOOF_LINK' in module

# The main optimizer must not install or invoke the upstream engine.
assert not re.search(r'run_network_optimizer\(\).*?ensure_eztunnel', installer, re.S)
print("1.1.50 IP Spoof, service lifecycle, tester and native optimizer tests passed")
