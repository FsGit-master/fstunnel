#!/usr/bin/env python3
"""Small, authenticated IP-spoof reachability tester for FsTunnel."""
from __future__ import annotations
import argparse
import hashlib
import hmac
import ipaddress
import os
import random
import socket
import struct
import sys
import time

MAGIC = b"FSTIPSP1"
MAX_CANDIDATES = 512


def checksum(data: bytes) -> int:
    if len(data) & 1:
        data += b"\0"
    total = sum(struct.unpack("!%dH" % (len(data) // 2), data))
    total = (total & 0xffff) + (total >> 16)
    total = (total & 0xffff) + (total >> 16)
    return (~total) & 0xffff


def expand(spec: str) -> list[ipaddress.IPv4Address]:
    items: list[ipaddress.IPv4Address] = []
    if spec.startswith("@"):
        with open(spec[1:], "r", encoding="utf-8") as f:
            specs = [line.strip() for line in f if line.strip() and not line.lstrip().startswith("#")]
    else:
        specs = [x.strip() for x in spec.split(",") if x.strip()]
    for item in specs:
        if "-" in item and "/" not in item:
            left, right = item.split("-", 1)
            a, b = ipaddress.IPv4Address(left.strip()), ipaddress.IPv4Address(right.strip())
            if int(b) < int(a):
                raise ValueError(f"invalid range: {item}")
            if int(b) - int(a) > MAX_CANDIDATES:
                raise ValueError(f"range too large (maximum {MAX_CANDIDATES} addresses): {item}")
            values = (ipaddress.IPv4Address(n) for n in range(int(a), int(b) + 1))
        elif "/" in item:
            net = ipaddress.IPv4Network(item, strict=False)
            values = net.hosts()
        else:
            values = [ipaddress.IPv4Address(item)]
        for value in values:
            if value not in items:
                items.append(value)
            if len(items) > MAX_CANDIDATES:
                raise ValueError(f"too many candidate addresses (maximum {MAX_CANDIDATES})")
    return items


def make_packet(src: ipaddress.IPv4Address, dst: ipaddress.IPv4Address,
                sport: int, dport: int, token: bytes, seq: int) -> bytes:
    src_b, dst_b = src.packed, dst.packed
    nonce = struct.pack("!I", seq)
    tag = hmac.new(token, MAGIC + nonce, hashlib.sha256).digest()[:16]
    payload = MAGIC + nonce + tag
    udp_len = 8 + len(payload)
    pseudo = src_b + dst_b + b"\0\x11" + struct.pack("!H", udp_len)
    udp0 = struct.pack("!HHHH", sport, dport, udp_len, 0) + payload
    udp_sum = checksum(pseudo + udp0) or 0xffff
    udp = struct.pack("!HHHH", sport, dport, udp_len, udp_sum) + payload
    total = 20 + len(udp)
    ident = random.randrange(0, 65536)
    ip0 = struct.pack("!BBHHHBBH4s4s", 0x45, 0, total, ident, 0, 64, 17, 0, src_b, dst_b)
    ip_sum = checksum(ip0)
    iphdr = struct.pack("!BBHHHBBH4s4s", 0x45, 0, total, ident, 0, 64, 17, ip_sum, src_b, dst_b)
    return iphdr + udp


def receiver(args: argparse.Namespace) -> int:
    token = args.token.encode("utf-8")
    sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    sock.bind(("0.0.0.0", args.port))
    sock.settimeout(0.5)
    counts: dict[str, set[int]] = {}
    deadline = time.monotonic() + args.window
    print(f"Listening on UDP/{args.port} for {args.window}s; start the sender now.", flush=True)
    while time.monotonic() < deadline:
        try:
            data, addr = sock.recvfrom(2048)
        except socket.timeout:
            continue
        if len(data) != len(MAGIC) + 4 + 16 or not data.startswith(MAGIC):
            continue
        seq = struct.unpack("!I", data[len(MAGIC):len(MAGIC)+4])[0]
        want = hmac.new(token, MAGIC + struct.pack("!I", seq), hashlib.sha256).digest()[:16]
        if hmac.compare_digest(data[len(MAGIC)+4:], want):
            counts.setdefault(addr[0], set()).add(seq)
    sock.close()
    if not counts:
        print("No authenticated probes arrived. Check target IP, firewall, token and sender.")
        return 1
    print(f"\n{'SPOOF_IP':<18} {'ARRIVED':<12} LOSS%")
    passing = []
    for ip in sorted(counts, key=lambda x: int(ipaddress.IPv4Address(x))):
        arrived = len(counts[ip])
        loss = max(0.0, (args.attempts - arrived) * 100.0 / args.attempts)
        print(f"{ip:<18} {arrived}/{args.attempts:<10} {loss:5.1f}")
        if loss <= args.max_loss:
            passing.append(ip)
    print(f"\n{len(passing)} source address(es) passed at <= {args.max_loss}% loss.")
    if args.output and passing:
        with open(args.output, "w", encoding="utf-8") as f:
            f.write("\n".join(passing) + "\n")
        os.chmod(args.output, 0o600)
        print(f"Passing addresses saved to {args.output}")
    if not passing:
        print("If every address is 0/N, the upstream network is filtering forged sources; no tunnel setting can fix that.")
    return 0


def sender(args: argparse.Namespace) -> int:
    if os.geteuid() != 0:
        print("Sender requires root/CAP_NET_RAW.", file=sys.stderr)
        return 2
    target = ipaddress.IPv4Address(args.peer)
    candidates = expand(args.sources)
    if not candidates:
        raise ValueError("no candidate addresses supplied")
    token = args.token.encode("utf-8")
    sock = socket.socket(socket.AF_INET, socket.SOCK_RAW, socket.IPPROTO_RAW)
    sock.setsockopt(socket.IPPROTO_IP, socket.IP_HDRINCL, 1)
    if args.iface:
        sock.setsockopt(socket.SOL_SOCKET, socket.SO_BINDTODEVICE, args.iface.encode() + b"\0")
    total = len(candidates) * args.attempts
    done = 0
    for src in candidates:
        for n in range(args.attempts):
            seq = (int(time.time()) & 0xffff) * 65536 + (done & 0xffff)
            packet = make_packet(src, target, random.randint(49152, 65535), args.port, token, seq)
            sock.sendto(packet, (str(target), 0))
            done += 1
            if done == total or done % 32 == 0:
                print(f"\rSent {done}/{total} probes", end="", flush=True)
            time.sleep(args.delay)
    sock.close()
    print("\nDone. Read the results on the receiver.")
    return 0


def main() -> int:
    p = argparse.ArgumentParser(description="Authenticated forged-source reachability test")
    sub = p.add_subparsers(dest="role", required=True)
    r = sub.add_parser("receiver")
    r.add_argument("--token", required=True)
    r.add_argument("--port", type=int, default=45000)
    r.add_argument("--attempts", type=int, default=5)
    r.add_argument("--window", type=int, default=60)
    r.add_argument("--max-loss", type=float, default=20)
    r.add_argument("--output", default="")
    s = sub.add_parser("sender")
    s.add_argument("--token", required=True)
    s.add_argument("--peer", required=True)
    s.add_argument("--port", type=int, default=45000)
    s.add_argument("--attempts", type=int, default=5)
    s.add_argument("--delay", type=float, default=0.005)
    s.add_argument("--sources", required=True)
    s.add_argument("--iface", default="")
    args = p.parse_args()
    if not 1 <= args.port <= 65535:
        p.error("port must be 1..65535")
    if args.attempts < 1 or args.attempts > 20:
        p.error("attempts must be 1..20")
    if args.role == "receiver":
        if args.window < 5 or args.window > 600:
            p.error("window must be 5..600 seconds")
        if args.max_loss < 0 or args.max_loss > 100:
            p.error("max-loss must be 0..100 percent")
    elif args.delay < 0.001 or args.delay > 0.5:
        p.error("delay must be 0.001..0.5 seconds")
    try:
        return receiver(args) if args.role == "receiver" else sender(args)
    except (OSError, ValueError) as e:
        print(f"Error: {e}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
