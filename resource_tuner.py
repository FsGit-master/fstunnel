#!/usr/bin/env python3
"""Apply conservative, shared resource hints to every active FsTunnel engine."""
from __future__ import annotations
import argparse, os, re, subprocess
from pathlib import Path

UNIT_DIRS = (Path('/etc/systemd/system'), Path('/lib/systemd/system'), Path('/usr/lib/systemd/system'))
EXCLUDE = ('fstunnel-guard-', '.firewall.service')

def effective_memory_mb() -> int:
    # Respect cgroup v2 memory.max when present, otherwise MemAvailable.
    for p in (Path('/sys/fs/cgroup/memory.max'), Path('/sys/fs/cgroup/memory/memory.limit_in_bytes')):
        try:
            raw=p.read_text().strip()
            if raw != 'max':
                n=int(raw)
                if 0 < n < (1 << 60): return max(128, n // 1048576)
        except (OSError, ValueError): pass
    try:
        for line in Path('/proc/meminfo').read_text().splitlines():
            if line.startswith('MemAvailable:'): return max(128, int(line.split()[1]) // 1024)
    except (OSError, ValueError, IndexError): pass
    return 1024

def active_units() -> list[str]:
    try:
        out=subprocess.check_output(['systemctl','list-units','--type=service','--state=running','--no-legend','--plain'], text=True, stderr=subprocess.DEVNULL)
    except (OSError, subprocess.CalledProcessError): return []
    units=[]
    for line in out.splitlines():
        fields=line.split()
        if not fields: continue
        u=fields[0]
        if not u.endswith('.service') or any(x in u for x in EXCLUDE): continue
        managed=u.startswith(('fstunnel-','eztunnel-','gost-','pengutunnel-'))
        if not managed:
            try:
                exec_start=subprocess.check_output(['systemctl','show','-p','ExecStart','--value',u],text=True,stderr=subprocess.DEVNULL)
                managed=('fstunnel-advanced' in exec_start or 'fstunnel-quantum' in exec_start or 'quantum-engine' in exec_start)
            except (OSError,subprocess.CalledProcessError):
                managed=False
        if managed: units.append(u)
    return sorted(set(units))

def current_memory_mb(unit: str) -> int:
    try:
        raw=subprocess.check_output(['systemctl','show','-p','MemoryCurrent','--value',unit],text=True,stderr=subprocess.DEVNULL).strip()
        n=int(raw)
        return max(0,n//1048576)
    except (OSError,ValueError,subprocess.CalledProcessError): return 0

def tune(units: list[str], ram_mb: int, dry_run: bool=False) -> list[tuple[str,int]]:
    if not units: return []
    # Keep a substantial reserve for the OS and applications; MemoryHigh is a soft
    # reclaim threshold, deliberately no MemoryMax/CPUQuota to avoid killing or throttling tunnels.
    total=max(128, int(ram_mb * 0.55))
    per=max(96, total // len(units))
    # On very small hosts don't force a budget larger than the available shared pool.
    rows=[]; changed=False
    for unit in units:
        drop=Path('/etc/systemd/system') / (unit + '.d') / '40-fstunnel-resources.conf'
        # Never push a running process below its current footprint; MemoryHigh is a soft hint.
        high=max(per, int(current_memory_mb(unit)*1.25)) if not dry_run else per
        body='[Service]\nCPUWeight=100\nIOWeight=100\nTasksMax=4096\nMemoryHigh=%dM\n' % high
        rows.append((unit,high))
        if dry_run: continue
        try:
            drop.parent.mkdir(parents=True, exist_ok=True)
            if not drop.exists() or drop.read_text()!=body:
                tmp=drop.with_suffix('.conf.tmp')
                tmp.write_text(body); os.chmod(tmp,0o644); os.replace(tmp,drop); changed=True
            subprocess.run(['systemctl','set-property','--runtime',unit,f'MemoryHigh={high}M','CPUWeight=100','IOWeight=100','TasksMax=4096'], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, check=False)
        except OSError: pass
    if not dry_run and changed:
        subprocess.run(['systemctl','daemon-reload'], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, check=False)
    return rows

def main() -> int:
    p=argparse.ArgumentParser(); p.add_argument('--dry-run',action='store_true'); p.add_argument('--ram-mb',type=int); p.add_argument('--units',nargs='*'); a=p.parse_args()
    units=a.units if a.units is not None else active_units(); ram=a.ram_mb or effective_memory_mb()
    for unit,mb in tune(units,ram,a.dry_run): print(f'{unit}: MemoryHigh={mb}M CPUWeight=100')
    print(f'Active managed tunnels: {len(units)} | RAM basis: {ram} MiB | OS reserve: 45%')
    return 0
if __name__=='__main__': raise SystemExit(main())
