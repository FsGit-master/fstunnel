#!/usr/bin/env python3
"""Atomically rebalance EZTunnel memory and concurrency caps across configs."""
import argparse
import json
import os
import re
import stat
from pathlib import Path

ID_RE = re.compile(r"^[A-Za-z0-9_-]{1,80}$")


def _cap(mapping, key, ceiling, default=None):
    if key not in mapping and default is None:
        return
    try:
        value = int(mapping.get(key, default))
    except (TypeError, ValueError):
        return
    mapping[key] = min(value, ceiling)


def _update_nested(node, budget, caps):
    if isinstance(node, dict):
        parallax = node.get("parallax")
        if isinstance(parallax, dict):
            _cap(parallax, "max_pending", caps["max_pending"], 128)
            _cap(parallax, "max_pending_per_ip", 16, 16)
            _cap(parallax, "max_sessions", caps["max_sessions"], 64)
        fec = node.get("fec")
        if isinstance(fec, dict):
            if node.get("transport") != "fec-raw-gaming":
                _cap(fec, "max_peers", caps["max_peers"], 256)
                _cap(fec, "max_peers_per_ip", min(16, caps["max_peers"]), 64)
            _cap(fec, "sndwnd", 1024, 1024)
            _cap(fec, "rcvwnd", 1024, 1024)
            _cap(fec, "socket_buf_bytes", 4 * 1024 * 1024, 4 * 1024 * 1024)
            tuner = fec.get("tuner")
            if isinstance(tuner, dict):
                tuner["memory_budget_mb"] = budget
        gaming = node.get("gaming")
        if isinstance(gaming, dict):
            _cap(gaming, "max_flows", caps["max_flows"], 1024)
        transport = node.get("transport")
        packet_carrier = transport == "fec-udp" or (isinstance(parallax, dict) and parallax.get("mode") == "packet")
        pool_ceiling = min(caps["max_pool"], 8 if packet_carrier else 16)
        pool_max_ceiling = min(caps["max_pool_max"], 8 if packet_carrier else 16)
        if "connection_pool" in node:
            _cap(node, "connection_pool", pool_ceiling)
        if "connection_pool_max" in node:
            _cap(node, "connection_pool_max", pool_max_ceiling)
        for value in node.values():
            _update_nested(value, budget, caps)
    elif isinstance(node, list):
        for value in node:
            _update_nested(value, budget, caps)


def resource_caps(ram_mb: int, budget: int):
    if ram_mb < 2048:
        max_conn, max_streams, max_ip, max_pending = 16, 1024, 256, 64
    elif ram_mb < 4096:
        max_conn, max_streams, max_ip, max_pending = 32, 2048, 512, 128
    elif ram_mb < 8192:
        max_conn, max_streams, max_ip, max_pending = 64, 4096, 1024, 256
    else:
        max_conn, max_streams, max_ip, max_pending = 128, 8192, 2048, 512
    return {
        "max_connections": max_conn,
        "max_streams": max_streams,
        "max_streams_per_ip": max_ip,
        "max_pending": max_pending,
        "max_sessions": max(16, min(max_conn * 2, budget // 4)),
        "max_peers": max(4, min(max_conn, budget // 8)),
        "max_flows": max(64, min(1024, budget * 8)),
        # Preserve upstream preset choices, but keep a RAM-aware ceiling.
        "max_pool": 2 if ram_mb < 2048 else 4 if ram_mb < 4096 else 6 if ram_mb < 8192 else 8,
        "max_pool_max": 4 if ram_mb < 2048 else 8 if ram_mb < 4096 else 12 if ram_mb < 8192 else 16,
    }


def update_config(path: Path, budget: int, ram_mb: int) -> bool:
    tmp = None
    try:
        st = path.stat()
        data = json.loads(path.read_text(encoding="utf-8"))
        if not isinstance(data, dict):
            return False
        caps = resource_caps(ram_mb, budget)
        data["memory_budget_mb"] = budget
        _cap(data, "max_connections", caps["max_connections"], 16)
        _cap(data, "max_streams", caps["max_streams"], 1024)
        _cap(data, "max_streams_per_ip", caps["max_streams_per_ip"], caps["max_streams_per_ip"])
        _cap(data, "max_pending_handshakes", caps["max_pending"], caps["max_pending"])
        _cap(data, "max_pending_per_ip", 16, 16)
        _cap(data, "stream_window", 128, 128)
        _update_nested(data, budget, caps)
        tmp = path.with_name(f".{path.name}.{os.getpid()}.tmp")
        with tmp.open("w", encoding="utf-8") as f:
            json.dump(data, f, ensure_ascii=False, indent=2)
            f.write("\n")
            f.flush()
            os.fsync(f.fileno())
        os.chmod(tmp, stat.S_IMODE(st.st_mode))
        try:
            os.chown(tmp, st.st_uid, st.st_gid)
        except OSError:
            pass
        os.replace(tmp, path)
        return True
    except (OSError, ValueError, TypeError):
        if tmp is not None:
            try:
                tmp.unlink(missing_ok=True)
            except OSError:
                pass
        return False


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--budget", type=int, required=True)
    parser.add_argument("--ram-mb", type=int, required=True)
    parser.add_argument("--config-dir", type=Path, required=True)
    parser.add_argument("--ids", nargs="+", required=True)
    args = parser.parse_args()
    if not 16 <= args.budget <= 512:
        parser.error("--budget must be between 16 and 512 MiB")
    if args.ram_mb < 1:
        parser.error("--ram-mb must be positive")
    updated = 0
    for tunnel_id in sorted(set(args.ids)):
        if not ID_RE.fullmatch(tunnel_id):
            continue
        path = args.config_dir / f"{tunnel_id}.json"
        if path.is_file() and update_config(path, args.budget, args.ram_mb):
            updated += 1
    if updated:
        print(f"Rebalanced {updated} EZTunnel config(s): memory_budget_mb={args.budget}; concurrency caps scaled for {args.ram_mb} MiB RAM. Running processes apply changes after their next restart.")
    else:
        print("No EZTunnel config files needed a resource-budget update.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
