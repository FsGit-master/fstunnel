#!/usr/bin/env python3
"""Generate a per-tunnel GOST v3 configuration for FsTunnel."""
from __future__ import annotations
import argparse
import json
import hashlib
from pathlib import Path

SECURE_TRANSPORTS = {"mtls", "mwss", "grpc", "h2", "quic"}
MUX_TRANSPORTS = {"mtcp", "mtls", "mws", "mwss"}
VALID_TRANSPORTS = MUX_TRANSPORTS | {"grpc", "h2", "quic", "kcp"}


def parse_mappings(value: str) -> list[tuple[int, int]]:
    mappings: list[tuple[int, int]] = []
    seen: set[int] = set()
    for raw in value.split(","):
        spec = raw.strip()
        if not spec:
            continue
        if "=" in spec:
            left, right = spec.split("=", 1)
            if "-" in left or "-" in right:
                raise ValueError(f"range mapping must use one range only: {spec}")
            pairs = [(int(left), int(right))]
        elif "-" in spec:
            a, b = map(int, spec.split("-", 1))
            if b < a or b - a > 1024:
                raise ValueError(f"invalid/oversized port range: {spec}")
            pairs = [(n, n) for n in range(a, b + 1)]
        else:
            n = int(spec)
            pairs = [(n, n)]
        for public_port, target_port in pairs:
            if not (1 <= public_port <= 65535 and 1 <= target_port <= 65535):
                raise ValueError(f"port out of range in {spec}")
            if public_port in seen:
                raise ValueError(f"duplicate public port: {public_port}")
            seen.add(public_port)
            mappings.append((public_port, target_port))
    if not mappings:
        raise ValueError("at least one port mapping is required")
    return mappings


def peer_address(host: str, port: int) -> str:
    host = host.strip()
    if host.startswith("[") and host.endswith("]"):
        return f"{host}:{port}"
    if ":" in host:
        return f"[{host}]:{port}"
    return f"{host}:{port}"


def carrier_metadata(transport: str, mux_type: str, password: str, side: str) -> dict:
    meta: dict = {}
    path_token = hashlib.sha256(password.encode("utf-8")).hexdigest()[:20]
    if transport == "mtcp":
        meta.update({
            "mux.type": mux_type,
            "mux.version": 2,
            "mux.keepaliveDisabled": False,
            "mux.keepaliveInterval": "10s",
            "mux.keepaliveTimeout": "30s",
            "mux.maxFrameSize": 32768,
            "mux.maxReceiveBuffer": 4194304,
            "mux.maxStreamBuffer": 1048576,
        })
        if mux_type == "yamux":
            meta["mux.maxStreamWindow"] = 4194304
    elif transport in {"mtls", "mws", "mwss"}:
        meta.update({
            "muxType": mux_type,
            "muxKeepAliveDisabled": False,
            "muxKeepAliveInterval": "10s",
            "muxKeepAliveTimeout": "30s",
            "muxMaxFrameSize": 32768,
            "muxMaxReceiveBuffer": 4194304,
            "muxMaxStreamBuffer": 1048576,
        })
        if transport in {"mws", "mwss"}:
            meta["readBufferSize"] = 65536
            meta["writeBufferSize"] = 65536
        if mux_type == "yamux":
            meta["muxMaxStreamWindow"] = 4194304
    if transport in {"mws", "mwss"}:
        meta["path"] = f"/t/{path_token}"
    elif transport == "h2":
        meta["path"] = f"/h2/{path_token}"
    elif transport == "grpc":
        meta.update({
            "path": f"/t/{path_token}/Tunnel",
            "keepalive": True,
            "keepalive.time": "90s" if side == "listener" else "60s",
            "keepalive.timeout": "20s",
            "keepalive.permitWithoutStream": True,
        })
        if side == "listener":
            meta["keepalive.minTime"] = "30s"
    elif transport == "quic":
        meta.update({"keepalive": True, "ttl": "10s"})
    elif transport == "kcp":
        kcp = {
            "key": password[:32], "crypt": "aes", "mode": "fast", "mtu": 1350,
            "sndwnd": 1024, "rcvwnd": 1024, "datashard": 10, "parityshard": 1,
            "nodelay": 1, "interval": 20, "resend": 2, "nc": 0,
            "acknodelay": True, "smuxver": 1, "sockbuf": 4194304,
            "smuxbuf": 4194304, "streambuf": 1048576, "keepalive": 10,
            "tcp": False,
        }
        # GOST v3 listener metadata uses kcp.config; its dialer metadata uses config.
        meta["kcp.config" if side == "listener" else "config"] = kcp
    return meta


def build_config(*, role: str, direction: str, transport: str, port: int,
                 peer: str, username: str, password: str, mux_type: str,
                 pool: int, cert_file: str, key_file: str, ca_file: str,
                 server_name: str, forwards: str, udp_forward: str) -> dict:
    if transport not in VALID_TRANSPORTS:
        raise ValueError(f"unsupported transport: {transport}")
    if role not in {"server", "client"} or direction not in {"reverse", "direct"}:
        raise ValueError("invalid role or direction")
    if not (1 <= port <= 65535):
        raise ValueError("carrier port must be between 1 and 65535")
    if mux_type not in {"smux", "yamux"}:
        raise ValueError("mux backend must be smux or yamux")
    if not (1 <= pool <= 16):
        raise ValueError("pool must be between 1 and 16")
    if udp_forward not in {"y", "n"}:
        raise ValueError("udp_forward must be y or n")

    secure = transport in SECURE_TRANSPORTS
    auth = {"username": username, "password": password}
    services: list[dict] = []
    config: dict = {"services": services, "log": {"level": "info", "format": "json"}}

    if role == "server":
        handler = {"type": "relay", "auth": auth, "metadata": {}}
        if direction == "reverse":
            handler["metadata"]["bind"] = True
        listener = {
            "type": transport,
            "metadata": carrier_metadata(transport, mux_type, password, "listener"),
        }
        if secure:
            listener["tls"] = {
                "certFile": cert_file,
                "keyFile": key_file,
                "options": {"minVersion": "VersionTLS13", "maxVersion": "VersionTLS13"},
            }
        services.append({"name": "carrier", "addr": f":{port}",
                         "handler": handler, "listener": listener})
        return config

    if not peer:
        raise ValueError("peer address is required on the dialing side")
    mappings = parse_mappings(forwards) if forwards.strip() else []
    nodes = []
    for i in range(pool):
        dialer_metadata = carrier_metadata(transport, mux_type, password, "dialer")
        # gRPC separates TLS SNI/certificate verification from HTTP/2 :authority.
        # Pin both to the certificate DNS name so IP-based dialing also works
        # behind strict HTTP/2 frontends and virtual-host listeners.
        if transport in {"grpc", "h2"} and server_name:
            dialer_metadata["host"] = server_name
        dialer = {"type": transport, "metadata": dialer_metadata}
        if secure:
            dialer["tls"] = {"caFile": ca_file, "secure": True, "serverName": server_name}
        nodes.append({
            "name": f"carrier-{i + 1}",
            "addr": peer_address(peer, port),
            "connector": {"type": "relay", "auth": auth, "metadata": {"nodelay": True}},
            "dialer": dialer,
        })
    config["chains"] = [{
        "name": "chain-0",
        "hops": [{"name": "hop-0", "selector": {"strategy": "round", "maxFails": 1, "failTimeout": "30s"}, "nodes": nodes}],
    }]

    for public_port, target_port in mappings:
        target = {"nodes": [{"name": f"target-{target_port}",
                             "addr": f"127.0.0.1:{target_port}"}]}
        if direction == "reverse":
            services.append({
                "name": f"tcp-{public_port}", "addr": f":{public_port}",
                "handler": {"type": "rtcp"},
                "listener": {"type": "rtcp", "chain": "chain-0"},
                "forwarder": target,
            })
            if udp_forward == "y":
                services.append({
                    "name": f"udp-{public_port}", "addr": f":{public_port}",
                    "handler": {"type": "rudp"},
                    "listener": {"type": "rudp", "chain": "chain-0",
                                 "metadata": {"keepalive": True, "ttl": "60s"}},
                    "forwarder": target,
                })
        else:
            services.append({
                "name": f"tcp-{public_port}", "addr": f":{public_port}",
                "handler": {"type": "tcp", "chain": "chain-0"},
                "listener": {"type": "tcp"},
                "forwarder": target,
            })
            if udp_forward == "y":
                services.append({
                    "name": f"udp-{public_port}", "addr": f":{public_port}",
                    "handler": {"type": "udp", "chain": "chain-0"},
                    "listener": {"type": "udp", "metadata": {"keepalive": True, "ttl": "60s"}},
                    "forwarder": target,
                })
    return config


def main() -> None:
    ap = argparse.ArgumentParser()
    for name in ("output", "role", "direction", "transport", "port", "peer", "username", "password",
                 "mux-type", "pool", "cert-file", "key-file", "ca-file", "server-name", "forwards", "udp-forward"):
        ap.add_argument("--" + name, required=True)
    a = ap.parse_args()
    try:
        cfg = build_config(
            role=a.role, direction=a.direction, transport=a.transport, port=int(a.port),
            peer=a.peer, username=a.username, password=a.password, mux_type=a.mux_type,
            pool=int(a.pool), cert_file=a.cert_file, key_file=a.key_file, ca_file=a.ca_file,
            server_name=a.server_name, forwards=a.forwards, udp_forward=a.udp_forward,
        )
        Path(a.output).write_text(json.dumps(cfg, indent=2) + "\n", encoding="utf-8")
    except (ValueError, TypeError) as e:
        raise SystemExit(str(e))

if __name__ == "__main__":
    main()
