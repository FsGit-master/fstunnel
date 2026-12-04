#!/usr/bin/env python3
"""Local package/config/guard regression checks for FsTunnel 1.1.43."""
import importlib.util
import json
import re
import subprocess
import sys
import tempfile
import unittest
sys.dont_write_bytecode = True
from pathlib import Path
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
INSTALL = (ROOT / "install.sh").read_text(encoding="utf-8")
GUARD_CTL = (ROOT / "guardctl.sh").read_text(encoding="utf-8")
GOST_MUX = (ROOT / "gost_mux.sh").read_text(encoding="utf-8")


def heredoc_blocks():
    return re.findall(r"<<'PYEOF'\n(.*?)\nPYEOF\n", INSTALL, flags=re.S)


def run_config_block(predicate, argv):
    matches = [code for code in heredoc_blocks() if predicate(code)]
    if len(matches) != 1:
        raise AssertionError(f"expected exactly one config block, found {len(matches)}")
    old = sys.argv
    try:
        sys.argv = ["install.sh", *map(str, argv)]
        exec(compile(matches[0], "install.sh:embedded-config", "exec"), {})
    finally:
        sys.argv = old


class PackageTests(unittest.TestCase):
    def test_all_embedded_python_blocks_compile(self):
        blocks = heredoc_blocks()
        self.assertGreaterEqual(len(blocks), 5)
        for i, code in enumerate(blocks):
            compile(code, f"install.sh:PYEOF:{i}", "exec")

    def test_parallax_v2_ipv6_game_server(self):
        with tempfile.TemporaryDirectory() as td:
            conf = Path(td) / "server.json"
            maps = json.dumps([{"type": "udp", "bind": "[::]:5001", "target": "127.0.0.1:5001"}])
            run_config_block(lambda c: "conf,key,transport,port,maps,budget" in c,
                [conf, "shared-key", "parallax", 38471, maps, 128, "packet", "::", "y", 38472, 3, 6, "bbr", "fast3", "off", 2048])
            data = json.loads(conf.read_text())
            listener = data["listeners"][0]
            self.assertEqual(listener["addr"], "[::]:38471")
            self.assertEqual(listener["parallax"], {"mode": "packet", "handshake_timeout_sec": 10,
                "max_pending": listener["parallax"]["max_pending"],
                "max_pending_per_ip": 16, "max_sessions": listener["parallax"]["max_sessions"],
                "lanes": 3, "warmup_min": 32768, "warmup_max": 65536})
            self.assertFalse(listener["fec"]["knock"])
            self.assertEqual(listener["fec"]["nodelay"], True)
            self.assertEqual(data["gaming"], {"control_address": "[::]:38472", "udp_bind": "[::]:38472", "copies": 3, "max_flows": data["gaming"]["max_flows"]})
            self.assertEqual(listener["maps"][0]["type"], "udp")
            self.assertEqual(data["tcp_congestion"], "bbr")
            self.assertEqual(data["worker_threads"], 1)
            self.assertGreaterEqual(data["memory_budget_mb"], 16)

    def test_fec_udp_server_low_cpu_defaults(self):
        with tempfile.TemporaryDirectory() as td:
            conf = Path(td) / "server.json"
            run_config_block(lambda c: "conf,key,transport,port,maps,budget" in c,
                [conf, "shared-key", "fec-udp", 38471, "[]", 64, "stream", "0.0.0.0", "n", "", 3, 4, "cubic", "default", "off", 1024])
            data = json.loads(conf.read_text())
            fec = data["listeners"][0]["fec"]
            self.assertTrue(fec["knock"])
            self.assertEqual(fec["tuner"]["mode"], "off")
            self.assertEqual(fec["sndwnd"], 1024)
            self.assertEqual(data["tcp_congestion"], "cubic")
            self.assertEqual(data["stream_window"], 128)
            self.assertEqual(data["worker_threads"], 1)
            self.assertNotIn("gaming", data)

    def test_parallax_v2_ipv6_game_client(self):
        with tempfile.TemporaryDirectory() as td:
            conf = Path(td) / "client.json"
            run_config_block(lambda c: "conf,key,transport,peer,port,tg,budget" in c,
                [conf, "shared-key", "parallax", "2001:db8::10", 38471, "127.0.0.1:5001", 64,
                 "packet", "::", "y", 38472, 3, 6, "system", "fast3", "off", 1024])
            data = json.loads(conf.read_text())
            path = data["paths"][0]
            self.assertEqual(path["addr"], "[2001:db8::10]:38471")
            self.assertEqual(data["gaming"]["control_address"], "[2001:db8::10]:38472")
            self.assertEqual(data["gaming"]["udp_bind"], "[::]:38472")
            self.assertEqual(path["parallax"]["lanes"], 3)
            self.assertEqual(path["fec"]["interval_ms"], 10)
            self.assertEqual(path["tcp_congestion"], "system")

    def test_raw_fec_tun_config_has_no_unsupported_game_mode(self):
        with tempfile.TemporaryDirectory() as td:
            conf = Path(td) / "raw.json"
            run_config_block(lambda c: "conf,key,role,peer,local,iface" in c,
                [conf, "shared-key", "server", "198.51.100.2", "198.51.100.1", "eth0", 38471,
                 "fsgame0", "10.77.77.1", "10.77.77.2", 1200, "", "tcp", 64, "bbr", "default", "off", 1024])
            data = json.loads(conf.read_text())
            self.assertEqual(data["listeners"][0]["transport"], "fec-raw-gaming")
            self.assertEqual(data["fec" if "fec" in data else "listeners"][0]["fec"]["tuner"]["mode"], "off")
            self.assertNotIn("gaming", data)  # Direct GAME mode does not carry TUN traffic.
            self.assertEqual(data["worker_threads"], 1)

    def test_guard_timer_is_lightweight_and_serialized(self):
        self.assertIn("OnUnitActiveSec=15s", GUARD_CTL)
        self.assertIn("RandomizedDelaySec=3s", GUARD_CTL)
        self.assertIn("MemoryMax=128M", GUARD_CTL)
        self.assertIn("TimeoutStartSec=20s", GUARD_CTL)
        self.assertIn("CPUWeight=10", GUARD_CTL)
        guard = (ROOT / "guard.py").read_text()
        self.assertIn("LOCK_EX | fcntl.LOCK_NB", guard)
        self.assertIn("--property=ActiveState", guard)
        self.assertIn("--property=ControlGroup", guard)
        self.assertIn("--property=MainPID", guard)
        self.assertIn("SNAPSHOT_TTL = 18", guard)
        self.assertIn("FAIL_SECONDS = 45", guard)
        self.assertIn("RESTART_COOLDOWN = 180", guard)

    def test_dynamic_resource_defaults_exist(self):
        self.assertIn("default_workers=$(( cpus / (active_tunnels + 1) ))", INSTALL)
        self.assertIn("default_pool=$(( cpus / (active_tunnels + 1) ))", INSTALL)
        self.assertIn("eztunnel_memory_budget_mb", INSTALL)
        self.assertIn("budget=$(( total_mb / 2 / tunnel_count ))", INSTALL)
        self.assertIn("effective_memory_mb", INSTALL)
        self.assertIn("rebalance_eztunnel_budgets", INSTALL)
        self.assertIn("eztunnel_budget.py", INSTALL)
        self.assertIn("memory.max", INSTALL)
        self.assertIn("gost_default_pool", GOST_MUX)
        self.assertIn("Environment=GOMAXPROCS=${pool}", GOST_MUX)
        self.assertIn("tune_profile:-gaming", INSTALL)

    def test_guard_resolves_unit_in_one_systemd_snapshot(self):
        spec = importlib.util.spec_from_file_location("fst_guard", ROOT / "guard.py")
        guard = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(guard)
        with patch.object(guard, "run", return_value="ActiveState=active\nControlGroup=\nMainPID=4321") as mocked:
            snap = guard.unit_snapshot("eztunnel-demo.service")
        self.assertTrue(snap["active"])
        self.assertEqual(snap["pids"], {"4321"})
        mocked.assert_called_once()

    def test_guard_detects_tcp_progress_and_sustained_stall(self):
        spec = importlib.util.spec_from_file_location("fst_guard2", ROOT / "guard.py")
        guard = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(guard)
        row = {"key": "local|peer", "bytes": 1000, "rx": 500, "unacked": 1, "retrans_total": 2}
        state = {}
        snapshot = {"tcp": {"4321": [row]}, "tcp_present": {"4321": True}, "udp": {}, "pids_seen": ["4321"]}
        with patch.object(guard, "shared_socket_snapshot", return_value=snapshot), \
             patch.object(guard, "tun_probe", return_value=None):
            connected, traffic, stalled = guard.process_peer({"4321"}, "/tmp/config.json", state, 100.0)
            self.assertTrue(connected and traffic)
            self.assertFalse(stalled)
            connected, traffic, stalled = guard.process_peer({"4321"}, "/tmp/config.json", state, 146.0)
            self.assertTrue(stalled)

    def test_guard_deliberate_stop_never_requests_restart(self):
        spec = importlib.util.spec_from_file_location("fst_guard3", ROOT / "guard.py")
        guard = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(guard)
        with tempfile.TemporaryDirectory() as td, patch.object(guard, "STATE_DIR", Path(td)), \
             patch.object(guard, "unit_snapshot", return_value={"active": False, "pids": set()}), \
             patch.object(guard.subprocess, "run") as restart:
            old = sys.argv
            try:
                sys.argv = ["guard.py", "process", "fstunnel-demo.service", "/tmp/demo.json"]
                self.assertEqual(guard.main(), 0)
            finally:
                sys.argv = old
            restart.assert_not_called()


    def test_gost_configuration_matrix_and_reduced_receive_buffers(self):
        spec = importlib.util.spec_from_file_location("fst_gost_config", ROOT / "gost_config.py")
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)
        cases = 0
        for transport in sorted(module.VALID_TRANSPORTS):
            for role in ("server", "client"):
                for direction in ("reverse", "direct"):
                    cfg = module.build_config(role=role, direction=direction, transport=transport,
                        port=443, peer="203.0.113.10", username="fs12345678",
                        password="a"*64, mux_type="yamux", pool=2,
                        cert_file="/tmp/server.crt", key_file="/tmp/server.key",
                        ca_file="/tmp/peer-ca.crt", server_name="fs-demo.internal",
                        forwards="443=443", udp_forward="n")
                    self.assertIn("services" if role == "server" else "chains", cfg)
                    cases += 1
        self.assertEqual(cases, len(module.VALID_TRANSPORTS) * 4)
        mux = module.carrier_metadata("mtcp", "yamux", "a"*64, "listener")
        self.assertEqual(mux["mux.maxReceiveBuffer"], 4194304)
        self.assertEqual(mux["mux.maxStreamBuffer"], 1048576)
        self.assertEqual(mux["mux.maxStreamWindow"], 4194304)

    def test_generated_guard_units_pass_systemd_analyze(self):
        import shutil
        import subprocess
        if not shutil.which("systemd-analyze"):
            self.skipTest("systemd-analyze is not installed in the build environment")
        with tempfile.TemporaryDirectory() as td:
            td = Path(td)
            lib = td / "lib"
            unit_dir = td / "systemd"
            lib.mkdir(); unit_dir.mkdir()
            command = ["bash", "-c", r'''
source "$1/guardctl.sh"
FST_GUARD_LIB="$2/lib"
FST_GUARD_STATE="$2/state"
SERVICE_DIR="$2/systemd"
BUNDLE_DIR="$1"
systemctl(){ return 0; }
install_guard fstunnel-demo process /tmp/demo.json
''', "test", str(ROOT), str(td)]
            subprocess.run(command, check=True, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
            units = [str(unit_dir / "fstunnel-guard-fstunnel-demo.service"), str(unit_dir / "fstunnel-guard-fstunnel-demo.timer")]
            result = subprocess.run(["systemd-analyze", "verify", *units], stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
            self.assertEqual(result.returncode, 0, result.stderr + result.stdout)

    def test_guard_udp_socket_is_presence_not_payload_proof(self):
        spec = importlib.util.spec_from_file_location("fst_guard_udp", ROOT / "guard.py")
        guard = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(guard)
        state = {}
        snapshot = {"tcp": {}, "tcp_present": {}, "udp": {"4321": True}, "pids_seen": ["4321"]}
        with patch.object(guard, "shared_socket_snapshot", return_value=snapshot), \
             patch.object(guard, "tun_probe", return_value=None):
            connected, traffic, stalled = guard.process_peer({"4321"}, "/tmp/config.json", state, 100.0)
        self.assertTrue(connected)
        self.assertFalse(traffic)
        self.assertFalse(stalled)


    def test_socket_snapshot_is_shared_and_caches_only_managed_or_target_pids(self):
        spec = importlib.util.spec_from_file_location("fst_guard_cache", ROOT / "guard.py")
        guard = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(guard)
        with tempfile.TemporaryDirectory() as td:
            td = Path(td)
            tcp_lines = iter([
                'ESTAB 0 0 10.0.0.1:38471 10.0.0.2:38471 users:(("ss2",pid=4321,fd=9))',
                ' cubic rto:200 bytes_acked:100 bytes_received:50 unacked:1 retrans:1/2'
            ])
            udp_lines = iter([])
            with patch.object(guard, "SNAPSHOT_DIR", td), \
                 patch.object(guard, "SNAPSHOT_META", td / "manifest.json"), \
                 patch.object(guard, "SNAPSHOT_DATA_DIR", td / "sockets"), \
                 patch.object(guard, "SNAPSHOT_LOCK", td / "sockets.lock"), \
                 patch.object(guard, "iter_ss_lines", side_effect=[tcp_lines, udp_lines]) as scan:
                first = guard.shared_socket_snapshot({"4321"})
                second = guard.shared_socket_snapshot({"4321"})
            self.assertEqual(first["tcp"]["4321"][0]["bytes"], 100)
            self.assertEqual(second["tcp"]["4321"][0]["rx"], 50)
            self.assertTrue(second["tcp_present"]["4321"])
            self.assertEqual((td / "sockets" / "4321.json").stat().st_mode & 0o777, 0o600)
            self.assertEqual(scan.call_count, 2)  # one TCP and one UDP scan shared by both guards

    def test_eztunnel_budget_rebalancer_updates_only_budget_fields_atomically(self):
        spec = importlib.util.spec_from_file_location("fst_ezt_budget", ROOT / "eztunnel_budget.py")
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)
        with tempfile.TemporaryDirectory() as td:
            cfg = Path(td) / "tunnel-a.json"
            original = {"mode": "server", "memory_budget_mb": 512, "max_connections": 128,
                        "max_streams": 2048, "max_streams_per_ip": 1024,
                        "max_pending_handshakes": 512, "max_pending_per_ip": 256, "stream_window": 256,
                        "listeners": [{"connection_pool": 4,
                            "parallax": {"mode": "stream", "max_pending": 1024, "max_pending_per_ip": 256, "max_sessions": 1024},
                            "fec": {"max_peers": 256, "max_peers_per_ip": 64, "socket_buf_bytes": 16777216,
                                    "tuner": {"mode": "auto", "memory_budget_mb": 512}}}],
                        "paths": [{"connection_pool": 1,
                            "fec": {"tuner": {"mode": "off", "memory_budget_mb": 512}},
                            "gaming": {"max_flows": 4096}}]}
            cfg.write_text(json.dumps(original))
            cfg.chmod(0o600)
            self.assertTrue(module.update_config(cfg, 128, 1024))
            updated = json.loads(cfg.read_text())
            self.assertEqual(updated["memory_budget_mb"], 128)
            self.assertEqual(updated["listeners"][0]["fec"]["tuner"]["memory_budget_mb"], 128)
            self.assertEqual(updated["paths"][0]["fec"]["tuner"]["memory_budget_mb"], 128)
            self.assertEqual(updated["max_connections"], 16)
            self.assertEqual(updated["max_streams"], 1024)
            self.assertEqual(updated["max_streams_per_ip"], 256)
            self.assertEqual(updated["max_pending_handshakes"], 64)
            self.assertEqual(updated["max_pending_per_ip"], 16)
            self.assertEqual(updated["stream_window"], 128)
            listener = updated["listeners"][0]
            self.assertEqual(listener["connection_pool"], 2)
            self.assertEqual(listener["parallax"]["max_sessions"], 32)
            self.assertEqual(listener["parallax"]["max_pending"], 64)
            self.assertEqual(listener["parallax"]["max_pending_per_ip"], 16)
            self.assertEqual(listener["fec"]["max_peers"], 16)
            self.assertEqual(listener["fec"]["max_peers_per_ip"], 16)
            self.assertEqual(listener["fec"]["socket_buf_bytes"], 4194304)
            self.assertEqual(listener["fec"]["tuner"]["mode"], "auto")
            self.assertEqual(updated["paths"][0]["connection_pool"], 1)
            self.assertEqual(updated["paths"][0]["gaming"]["max_flows"], 1024)
            self.assertEqual(cfg.stat().st_mode & 0o777, 0o600)
            raw_cfg = Path(td) / "raw.json"
            raw_cfg.write_text(json.dumps({"memory_budget_mb": 0, "listeners": [{"transport": "fec-raw-gaming", "fec": {"sndwnd": 2048, "tuner": {"mode": "off", "memory_budget_mb": 0}}}]}))
            self.assertTrue(module.update_config(raw_cfg, 128, 1024))
            raw_data = json.loads(raw_cfg.read_text())
            raw_fec = raw_data["listeners"][0]["fec"]
            self.assertNotIn("max_peers", raw_fec)
            self.assertEqual(raw_fec["sndwnd"], 1024)
            self.assertEqual(raw_fec["tuner"]["memory_budget_mb"], 128)

    def test_eztunnel_memory_budget_counts_all_installed_tunnel_types(self):
        match = re.search(r"eztunnel_memory_budget_mb\(\)\{.*?\n\}", INSTALL, re.S)
        self.assertIsNotNone(match)
        shell = match.group(0) + r'''
list_ids(){ printf 'native-a\nnative-b\n'; }
list_gost_ids(){ printf 'gost-a\n'; }
list_ezt_ids(){ printf 'ezt-a\nezt-b\n'; }
list_dagger_ids(){ printf 'dagger-a\n'; }
eztunnel_memory_budget_mb 1024 yes
'''
        result = subprocess.run(["bash", "-c", shell], check=True, text=True, capture_output=True)
        self.assertEqual(result.stdout.strip(), "73")


class Upstream012Tests(unittest.TestCase):
    def test_pinned_upstream_version_and_preset_cli(self):
        self.assertIn('EZT_VERSION="v0.12.0"', INSTALL)
        self.assertIn('many-users', INSTALL)
        self.assertIn('max-capacity', INSTALL)
        self.assertIn('preset "$conf" "$resource_preset" --write', INSTALL)

    def test_budget_caps_pool_by_ram_without_disabling_auto_zero(self):
        spec = importlib.util.spec_from_file_location("fst_ezt_budget_012", ROOT / "eztunnel_budget.py")
        mod = importlib.util.module_from_spec(spec); spec.loader.exec_module(mod)
        caps_low = mod.resource_caps(1024, 128)
        caps_high = mod.resource_caps(8192, 512)
        self.assertEqual(caps_low["max_pool"], 2)
        self.assertEqual(caps_high["max_pool"], 8)
        self.assertEqual(caps_low["max_pool_max"], 4)
        self.assertEqual(caps_high["max_pool_max"], 16)

if __name__ == "__main__":
    unittest.main(verbosity=2)
