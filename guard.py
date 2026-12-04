#!/usr/bin/env python3
"""Low-overhead, per-tunnel recovery guard for FsTunnel."""
import fcntl
import json
import os
import re
import shutil
import socket
import subprocess
import sys
import time
from pathlib import Path

STATE_DIR = Path('/var/lib/fstunnel/guard')
SNAPSHOT_DIR = Path('/run/fstunnel/guard')
SNAPSHOT_META = SNAPSHOT_DIR / 'manifest.json'
SNAPSHOT_DATA_DIR = SNAPSHOT_DIR / 'sockets'
SNAPSHOT_LOCK = SNAPSHOT_DIR / 'sockets.lock'
SNAPSHOT_TTL = 18
MANAGED_PROCESS_RE = re.compile(r'(?:fstunnel|gost|eztunnel|quantum)', re.I)
FAIL_SECONDS = 45
RESTART_COOLDOWN = 180
UNIT_RE = re.compile(r'^[A-Za-z0-9_.@-]{1,200}$')


def run(args, timeout=3):
    try:
        p = subprocess.run(args, text=True, stdout=subprocess.PIPE,
                           stderr=subprocess.DEVNULL, timeout=timeout,
                           check=False)
        return p.stdout.strip()
    except (OSError, subprocess.SubprocessError):
        return ''


def unit_snapshot(unit):
    """Read activity, cgroup and main PID in one systemd invocation."""
    out = run(['systemctl', 'show', '--no-pager',
               '--property=ActiveState', '--property=ControlGroup',
               '--property=MainPID', unit])
    values = {}
    for line in out.splitlines():
        if '=' in line:
            k, v = line.split('=', 1)
            values[k] = v
    if not values:
        return None
    if values.get('ActiveState') != 'active':
        return {'active': False, 'pids': set()}
    cg = values.get('ControlGroup', '').strip()
    pids = set()
    if cg:
        proc_file = Path('/sys/fs/cgroup') / cg.lstrip('/') / 'cgroup.procs'
        try:
            pids = {x.strip() for x in proc_file.read_text().splitlines()
                    if x.strip().isdigit()}
        except OSError:
            pass
    if not pids:
        pid = values.get('MainPID', '0').strip()
        if pid.isdigit() and pid != '0':
            pids.add(pid)
    return {'active': True, 'pids': pids}


def read_config(config):
    p = Path(config)
    try:
        raw = p.read_text()
    except OSError:
        return None, ''
    if p.suffix.lower() == '.json':
        try:
            d = json.loads(raw)
            return d if isinstance(d, dict) else {}, raw
        except (ValueError, TypeError):
            return {}, raw
    d = {'tun': {}}
    in_tun = False
    for line in raw.splitlines():
        m = re.match(r'^\s*\[([^]]+)\]', line)
        if m:
            in_tun = m.group(1).strip().lower() == 'tun'
            continue
        if in_tun:
            m = re.match(r'^\s*(name|peer_address|address)\s*=\s*["\']([^"\']+)', line)
            if m:
                d['tun'][m.group(1)] = m.group(2)
    hp = re.search(r'(?m)^\s*health_port\s*=\s*(\d+)', raw)
    if hp:
        d['health_port'] = int(hp.group(1))
    return d, raw


def tun_probe(config):
    """One bounded ping to the explicitly configured peer/interface."""
    d, _ = read_config(config)
    if not isinstance(d, dict):
        return None
    tun = d.get('tun') if isinstance(d.get('tun'), dict) else {}
    peer = str(tun.get('peer_address', '')).split('/')[0]
    iface = str(tun.get('name', ''))
    if (not peer or not iface or
            not re.fullmatch(r'[A-Za-z0-9_.:-]{1,64}', iface) or
            not shutil.which('ping')):
        return None
    try:
        family = socket.AF_INET6 if ':' in peer else socket.AF_INET
        socket.inet_pton(family, peer)
    except OSError:
        return None
    if not Path('/sys/class/net', iface).exists():
        return False
    output = run(['ping', '-n', '-I', iface, '-c', '1', '-W', '1', peer], timeout=2)
    return 'bytes from' in output.lower()


def native_peer(config):
    import urllib.request
    d, raw = read_config(config)
    if d is None:
        return None
    port = d.get('health_port')
    if not port:
        m = re.search(r'(?m)^\s*health_port\s*=\s*(\d+)', raw)
        port = int(m.group(1)) if m else None
    if not port:
        return False
    try:
        req = urllib.request.Request('http://127.0.0.1:%s/health' % int(port))
        with urllib.request.urlopen(req, timeout=1.5) as r:
            health = json.loads(r.read(16384).decode())
        return bool(health.get('alive') is True and int(health.get('peers', 0)) > 0)
    except Exception:
        return False


def pid_match(line, pids):
    return any(re.search(r'\bpid=%s\b' % re.escape(pid), line) for pid in pids)


def iter_ss_lines(args, timeout=3):
    """Stream ss output instead of buffering every socket on the host in RAM."""
    timeout_bin = shutil.which('timeout')
    command = ([timeout_bin, '--signal=TERM', f'{int(timeout)}s'] if timeout_bin else []) + list(args)
    try:
        proc = subprocess.Popen(command, text=True, stdout=subprocess.PIPE,
                                stderr=subprocess.DEVNULL, bufsize=1)
    except OSError:
        return
    try:
        if proc.stdout is not None:
            for raw in proc.stdout:
                yield raw.rstrip('\n')
    finally:
        if proc.poll() is None:
            proc.terminate()
            try:
                proc.wait(timeout=1)
            except subprocess.TimeoutExpired:
                proc.kill()
                proc.wait()
        if proc.stdout is not None:
            proc.stdout.close()


def _socket_pids(line):
    return re.findall(r'\bpid=(\d+)\b', line)


def _process_is_managed(line):
    m = re.search(r'users:\(\("([^"]+)"', line)
    return bool(m and MANAGED_PROCESS_RE.search(m.group(1)))


def _tcp_row(block):
    line = block[0]
    joined = ' '.join(block)
    fields = line.split()
    key = '|'.join(fields[3:5]) if len(fields) >= 5 else line[:180]
    ack = re.search(r'bytes_acked:(\d+)', joined)
    received = re.search(r'bytes_received:(\d+)', joined)
    unacked = re.search(r'\bunacked:(\d+)', joined)
    retrans = re.search(r'\bretrans:(\d+)/(\d+)', joined)
    return {'key': key,
            'bytes': int(ack.group(1)) if ack else 0,
            'rx': int(received.group(1)) if received else 0,
            'unacked': int(unacked.group(1)) if unacked else 0,
            'retrans_total': int(retrans.group(2)) if retrans else 0}


def _build_socket_snapshot(required_pids):
    tcp = {}
    tcp_present = set()
    udp = {}
    pids_seen = set()
    pids_with_sockets = set()
    block = []
    block_pids = []
    keep_block = False

    def flush_tcp():
        if not block or not keep_block:
            return
        row = _tcp_row(block)
        for pid in block_pids:
            tcp_present.add(pid)
            # Keep only outstanding retransmitting sockets; ordinary TCP sockets
            # need only a presence bit, not a per-flow progress record.
            if row['unacked'] > 0 and row['retrans_total'] > 0:
                tcp.setdefault(pid, []).append(row)

    for line in iter_ss_lines(['ss', '-Htinp', 'state', 'established'], timeout=3):
        if line.startswith('ESTAB '):
            flush_tcp()
            block = [line]
            block_pids = _socket_pids(line)
            pids_seen.update(block_pids)
            keep_block = _process_is_managed(line) or bool(set(block_pids) & required_pids)
            if keep_block:
                pids_with_sockets.update(block_pids)
        elif block and keep_block:
            block.append(line)
    flush_tcp()

    for line in iter_ss_lines(['ss', '-Huanp'], timeout=3):
        pids = _socket_pids(line)
        if not pids:
            continue
        pids_seen.update(pids)
        if not (_process_is_managed(line) or (set(pids) & required_pids)):
            continue
        pids_with_sockets.update(pids)
        fields = line.split()
        if len(fields) >= 5 and fields[4] not in ('*:*', '0.0.0.0:*', '[::]:*'):
            for pid in pids:
                udp[pid] = True
    return {'timestamp': time.time(), 'tcp': tcp, 'tcp_present': sorted(tcp_present), 'udp': udp,
            'pids_seen': sorted(pids_seen), 'pids_with_sockets': sorted(pids_with_sockets)}


def shared_socket_snapshot(required_pids):
    """Share one short-lived socket snapshot across all per-tunnel guards.

    One guard scans the host at most once per TTL. The manifest is small and each
    guard reads only per-PID files, so neither scan work nor a full socket table is
    multiplied by the number of tunnel services. Restart state remains per tunnel.
    """
    required_pids = {str(x) for x in required_pids}
    try:
        SNAPSHOT_DIR.mkdir(parents=True, exist_ok=True, mode=0o700)
        SNAPSHOT_DATA_DIR.mkdir(parents=True, exist_ok=True, mode=0o700)
        os.chmod(SNAPSHOT_DIR, 0o700)
        os.chmod(SNAPSHOT_DATA_DIR, 0o700)
    except OSError:
        return _build_socket_snapshot(required_pids)

    def load_fresh():
        try:
            manifest = json.loads(SNAPSHOT_META.read_text())
            age = time.time() - float(manifest.get('timestamp', 0))
            if age > SNAPSHOT_TTL:
                return None
            seen = set(map(str, manifest.get('pids_seen', [])))
            written = set(map(str, manifest.get('pids_with_sockets', [])))
            if (required_pids & seen) - written:
                return None  # An unfamiliar process name; refresh including its PID.
            tcp, tcp_present, udp = {}, {}, {}
            for pid in required_pids & written:
                item = json.loads((SNAPSHOT_DATA_DIR / (pid + '.json')).read_text())
                if item.get('tcp'):
                    tcp[pid] = item['tcp']
                if item.get('tcp_present'):
                    tcp_present[pid] = True
                if item.get('udp'):
                    udp[pid] = True
            return {'timestamp': manifest['timestamp'], 'tcp': tcp, 'tcp_present': tcp_present, 'udp': udp,
                    'pids_seen': sorted(seen)}
        except (OSError, ValueError, TypeError, AttributeError, KeyError):
            return None

    cached = load_fresh()
    if cached is not None:
        return cached
    try:
        lock_fd = os.open(SNAPSHOT_LOCK, os.O_CREAT | os.O_RDWR, 0o600)
        os.chmod(SNAPSHOT_LOCK, 0o600)
    except OSError:
        return _build_socket_snapshot(required_pids)
    try:
        fcntl.flock(lock_fd, fcntl.LOCK_EX)
        cached = load_fresh()
        if cached is not None:
            return cached
        data = _build_socket_snapshot(required_pids)
        written = set(data.get('pids_with_sockets', []))
        for pid in written:
            item = {'tcp': data['tcp'].get(pid, []), 'tcp_present': pid in data['tcp_present'], 'udp': bool(data['udp'].get(pid))}
            tmp = SNAPSHOT_DATA_DIR / (pid + '.tmp')
            target = SNAPSHOT_DATA_DIR / (pid + '.json')
            try:
                tmp.write_text(json.dumps(item, separators=(',', ':')))
                os.chmod(tmp, 0o600)
                os.replace(tmp, target)
            except OSError:
                try:
                    tmp.unlink(missing_ok=True)
                except OSError:
                    pass
        # Remove only stale shared snapshot records, never per-tunnel state.
        for old in SNAPSHOT_DATA_DIR.glob('*.json'):
            if old.stem not in written:
                try:
                    old.unlink()
                except OSError:
                    pass
        manifest = {'timestamp': data['timestamp'], 'pids_seen': data['pids_seen'],
                    'pids_with_sockets': sorted(written)}
        tmp_meta = SNAPSHOT_META.with_suffix('.tmp')
        try:
            tmp_meta.write_text(json.dumps(manifest, separators=(',', ':')))
            os.chmod(tmp_meta, 0o600)
            os.replace(tmp_meta, SNAPSHOT_META)
        except OSError:
            pass
        return {'timestamp': data['timestamp'],
                'tcp': {pid: data['tcp'][pid] for pid in required_pids if pid in data['tcp']},
                'tcp_present': {pid: True for pid in required_pids if pid in data['tcp_present']},
                'udp': {pid: True for pid in required_pids if data['udp'].get(pid)},
                'pids_seen': data['pids_seen']}
    finally:
        os.close(lock_fd)


def socket_rows(pids, snapshot=None):
    """Get only this tunnel's rows from the shared, streamed host snapshot."""
    if not pids:
        return [], False
    snapshot = snapshot or shared_socket_snapshot(pids)
    result = []
    for pid in pids:
        result.extend(snapshot.get('tcp', {}).get(str(pid), []))
    return result, True


def process_peer(pids, config, state, now):
    if not pids:
        return False, False, False
    snapshot = shared_socket_snapshot(pids)
    sockets, has_pid = socket_rows(pids, snapshot)
    if not has_pid:
        return False, False, False
    connected = (any(snapshot.get('tcp_present', {}).get(str(pid)) for pid in pids) or
                 any(snapshot.get('udp', {}).get(str(pid)) for pid in pids))
    traffic_seen = False
    stalled = False
    progress = state.setdefault('tcp_progress', {})
    live_keys = set()
    for row in sockets:
        key = row['key']
        live_keys.add(key)
        total = row['bytes'] + row['rx']
        if total > 0:
            traffic_seen = True
        old = progress.get(key, {})
        if total != old.get('total'):
            old = {'total': total, 'last_progress': now}
        else:
            old.setdefault('last_progress', now)
        if (row['unacked'] > 0 and row['retrans_total'] > 0 and
                now - float(old['last_progress']) >= FAIL_SECONDS):
            stalled = True
        progress[key] = old
    for key in list(progress):
        if key not in live_keys:
            progress.pop(key, None)
    probe = tun_probe(config)
    if probe is False:
        state['tun_probe_failures'] = int(state.get('tun_probe_failures', 0)) + 1
    elif probe is True:
        state['tun_probe_failures'] = 0
        traffic_seen = True
    if int(state.get('tun_probe_failures', 0)) >= 3:
        stalled = True
    return connected, traffic_seen, stalled


def main():
    if len(sys.argv) != 4:
        return 2
    kind, unit, config = sys.argv[1:]
    if kind not in ('native', 'quantum', 'process') or not UNIT_RE.fullmatch(unit):
        return 2
    if not os.path.isabs(config):
        return 2
    STATE_DIR.mkdir(parents=True, exist_ok=True, mode=0o700)
    state_file = STATE_DIR / (unit + '.json')
    lock_file = STATE_DIR / (unit + '.lock')
    try:
        lock_fd = os.open(lock_file, os.O_CREAT | os.O_RDWR, 0o600)
    except OSError:
        return 0
    try:
        try:
            fcntl.flock(lock_fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            return 0
        snap = unit_snapshot(unit)
        if not snap or not snap['active']:
            return 0  # A deliberate stop is never undone.
        try:
            state = json.loads(state_file.read_text())
            if not isinstance(state, dict):
                state = {}
        except (OSError, ValueError, TypeError):
            state = {}
        now = time.time()
        connected = False
        traffic_seen = False
        stalled = False
        if kind == 'native':
            connected = native_peer(config)
            probe = tun_probe(config)
            if probe is True:
                traffic_seen = True
                state['tun_probe_failures'] = 0
            elif probe is False:
                state['tun_probe_failures'] = int(state.get('tun_probe_failures', 0)) + 1
                connected = False
            stalled = int(state.get('tun_probe_failures', 0)) >= 3
        else:
            connected, traffic_seen, stalled = process_peer(snap['pids'], config, state, now)
        if connected or traffic_seen:
            state['seen'] = True
        if connected:
            state['last_peer'] = now
        elif state.get('seen') and now - float(state.get('last_peer', now)) >= FAIL_SECONDS:
            stalled = True
        last_restart = float(state.get('last_restart', 0))
        if stalled and state.get('seen') and now - last_restart >= RESTART_COOLDOWN:
            try:
                result = subprocess.run(['systemctl', 'restart', '--no-block', unit],
                                        stdout=subprocess.DEVNULL,
                                        stderr=subprocess.DEVNULL, timeout=4,
                                        check=False).returncode
            except (OSError, subprocess.SubprocessError):
                result = 1
            if result == 0:
                state['last_restart'] = now
                state['last_peer'] = now
                state['tun_probe_failures'] = 0
                print('FsTunnel guard: sustained peer/data-path failure; restart requested for %s' % unit)
        # Bound stale TCP keys and state-file growth.
        if len(state.get('tcp_progress', {})) > 2048:
            state['tcp_progress'] = dict(list(state['tcp_progress'].items())[-1024:])
        tmp = state_file.with_suffix('.tmp')
        tmp.write_text(json.dumps(state, separators=(',', ':')))
        os.chmod(tmp, 0o600)
        os.replace(tmp, state_file)
        return 0
    finally:
        os.close(lock_fd)


if __name__ == '__main__':
    sys.exit(main())
