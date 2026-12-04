#!/usr/bin/env python3
"""FsTunnel IP Spoof setup-link encoder/decoder."""
from __future__ import annotations
import base64
import gzip
import io
import ipaddress
import json
import re
import sys

SCHEME = "fstunnel-ipspoof://1."
PROFILES = {"udp", "icmp", "tcp", "icmpv6", "proto58", "ipip", "gre"}
INT_FIELDS = {"v", "mt", "fd", "fp", "gk", "lm"}
BOOL_FIELDS = {"u", "sl", "si"}
POINTER_BOOL_FIELDS = {"am"}
REQUIRED = {"v", "k", "f", "t", "tr", "p", "h", "li", "pi", "sp"}


def _bool(value: str) -> bool:
    return value.strip().lower() in {"1", "true", "yes", "y", "on"}


def _validate(data: dict) -> None:
    if data.get("v") != 1 or data.get("k") != "direct" or data.get("f") != "iran" or data.get("tr") != "spoof" or data.get("e", "gre") != "gre":
        raise ValueError("This is not an Iran-side IP Spoof setup link.")
    missing = sorted(k for k in REQUIRED if k not in data or data[k] in ("", None))
    if missing:
        raise ValueError("Setup link is missing: " + ", ".join(missing))
    if not str(data["t"]) or len(str(data["t"])) < 16:
        raise ValueError("Setup link token is invalid.")
    if not str(data["p"]).isdigit() or not 1 <= int(data["p"]) <= 65535:
        raise ValueError("Setup link tunnel port is invalid.")
    for key in ("h",):
        try:
            ipaddress.IPv4Address(str(data[key]))
        except ValueError as exc:
            raise ValueError("Setup link Iran public IPv4 is invalid.") from exc
    for key in ("li",):
        try:
            addr = ipaddress.ip_interface(str(data[key]))
            if not isinstance(addr.ip, ipaddress.IPv4Address):
                raise ValueError()
        except ValueError as exc:
            raise ValueError("Setup link Iran tunnel address is invalid.") from exc
    try:
        peer = ipaddress.IPv4Address(str(data["pi"]))
        if peer == addr.ip:
            raise ValueError()
    except ValueError as exc:
        raise ValueError("Setup link Kharej tunnel address is invalid.") from exc
    if not re.fullmatch(r"[A-Za-z0-9_-]{1,32}", str(data.get("n", ""))):
        raise ValueError("Setup link tunnel name is invalid.")
    if str(data["sp"]) not in PROFILES:
        raise ValueError("Setup link packet profile is not supported.")
    if str(data.get("pr", "turbo")) not in {"turbo", "balance", "aggressive"}:
        raise ValueError("Setup link tuning preset is not supported.")
    if "ss" in data:
        for source in str(data["ss"]).split(","):
            try:
                ipaddress.IPv4Address(source.strip())
            except ValueError as exc:
                raise ValueError("Setup link forged source list is invalid.") from exc
    if "su" in data and str(data["su"]) not in PROFILES:
        raise ValueError("Setup link uplink profile is not supported.")
    if "sd" in data and str(data["sd"]) not in PROFILES:
        raise ValueError("Setup link downlink profile is not supported.")
    if int(data.get("mt", 1400)) < 576 or int(data.get("mt", 1400)) > 9000:
        raise ValueError("Setup link MTU is outside 576..9000.")
    if int(data.get("fd", 0)) < 0 or int(data.get("fp", 0)) < 0:
        raise ValueError("Setup link FEC values are invalid.")
    if int(data.get("fd", 0)) == 0 and int(data.get("fp", 0)) != 0:
        raise ValueError("Setup link FEC parity requires FEC data.")
    if int(data.get("fd", 0)) > 0 and int(data.get("fp", 0)) >= int(data.get("fd", 0)):
        raise ValueError("Setup link FEC parity must be lower than FEC data.")
    if int(data.get("lm", 0)) < -1 or int(data.get("lm", 0)) > 9000:
        raise ValueError("Setup link MSS clamp is invalid.")


def encode(argv: list[str]) -> str:
    data: dict = {"v": 1, "k": "direct", "f": "iran", "tr": "spoof", "e": "gre"}
    for item in argv:
        if "=" not in item:
            raise ValueError("Fields must be key=value.")
        key, value = item.split("=", 1)
        if key in INT_FIELDS:
            data[key] = int(value)
        elif key in POINTER_BOOL_FIELDS:
            data[key] = _bool(value)
        elif key in BOOL_FIELDS:
            parsed = _bool(value)
            if parsed:
                data[key] = True
        elif value != "":
            data[key] = value
    _validate(data)
    raw = json.dumps(data, ensure_ascii=False, separators=(",", ":")).encode("utf-8")
    stream = io.BytesIO()
    with gzip.GzipFile(fileobj=stream, mode="wb", compresslevel=9, mtime=0) as gz:
        gz.write(raw)
    payload = base64.urlsafe_b64encode(stream.getvalue()).decode("ascii").rstrip("=")
    return SCHEME + payload


def decode(link: str) -> dict:
    link = link.strip()
    if not link.startswith(SCHEME):
        raise ValueError("Paste the full Iran-side link beginning with fstunnel-ipspoof://1.")
    payload = link[len(SCHEME):].strip()
    if not payload or len(payload) > 12000:
        raise ValueError("Setup link is empty or too long.")
    try:
        raw_gz = base64.urlsafe_b64decode(payload + "=" * ((4 - len(payload) % 4) % 4))
        with gzip.GzipFile(fileobj=io.BytesIO(raw_gz), mode="rb") as gz:
            raw = gz.read(65537)
        if len(raw) > 65536:
            raise ValueError("Setup link exceeds 64 KiB.")
        data = json.loads(raw.decode("utf-8"))
    except Exception as exc:
        if isinstance(exc, ValueError) and str(exc).startswith("Setup link exceeds"):
            raise
        raise ValueError("Setup link is damaged or incomplete; copy the whole link again.") from exc
    if not isinstance(data, dict):
        raise ValueError("Setup link payload is not an object.")
    _validate(data)
    return data


def main() -> int:
    if len(sys.argv) < 2 or sys.argv[1] not in {"encode", "decode"}:
        print("Usage: sharelink.py encode key=value ... | decode fstunnel-ipspoof://1.<payload>", file=sys.stderr)
        return 2
    try:
        if sys.argv[1] == "encode":
            print(encode(sys.argv[2:]))
        else:
            if len(sys.argv) != 3:
                raise ValueError("decode expects one setup link")
            print(json.dumps(decode(sys.argv[2]), ensure_ascii=False, separators=(",", ":")))
        return 0
    except (ValueError, OSError, TypeError) as exc:
        print(str(exc), file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
