"""Isolated v1 magnet experiment. libtorrent never owns the download directory.

Only use on generated fixtures or approved public test magnets. The benchmark
supplies the same session settings and trackers as its standalone control.
Run the worker from a separate interpreter so its session is gone before the
primary client opens any file. No user profile or persistent node storage.
"""
from __future__ import annotations

import base64
import hashlib
import ipaddress
import json
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import time

LIMIT = 8 << 20
MAX_PEERS = 12


def allowed_peers(addresses, loopback):
    """Pass only literal addresses in the experiment's network scope."""
    result = []
    for host, port in addresses:
        try:
            ip = ipaddress.ip_address(host)
        except ValueError:
            continue
        if not isinstance(host, str) or type(port) is not int or not 0 < port <= 65535 or '%' in host:
            continue
        if ip.version == 6 and ip.ipv4_mapped:
            ip = ip.ipv4_mapped
        if loopback:
            if str(ip) != '127.0.0.1':
                continue
        elif not ip.is_global or ip.is_multicast or ip.is_reserved:
            continue
        endpoint = f'[{ip}]:{port}' if ip.version == 6 else f'{ip}:{port}'
        if endpoint not in result:
            result.append(endpoint)
            if len(result) >= MAX_PEERS:
                break
    return result


def envelope(hash_hex, raw, decode):
    # Preserve the exact bytes that the primary client must check again.
    if not raw or len(raw) + 8 > LIMIT or hashlib.sha1(raw).hexdigest() != hash_hex:
        return None
    info = decode(raw)
    if not isinstance(info, dict) or info.get(b'private') or b'meta version' in info:
        return None
    return b'd4:info' + raw + b'e'


def lookup(hash_hex, settings, budget):
    """Isolated DHT-only trial. No torrent handle, storage or announce_peer."""
    import libtorrent as lt

    if not settings.get('enable_dht') or not re.fullmatch('[0-9a-f]{40}', hash_hex):
        return {'reason': 'unsupported'}
    mask = lt.alert.category_t.dht_notification | lt.alert.category_t.dht_operation_notification
    session = lt.session(dict(settings, alert_mask=int(mask)))
    ih = lt.sha1_hash(bytes.fromhex(hash_hex))
    deadline = time.monotonic() + budget
    time.sleep(.35)
    session.dht_get_peers(ih)
    while time.monotonic() < deadline:
        for alert in session.pop_alerts():
            if isinstance(alert, lt.dht_get_peers_reply_alert) and alert.info_hash == ih:
                addresses = alert.peers()[:64]
                if allowed_peers(addresses, False):
                    return {'reason': 'peers', 'addresses': addresses}
        time.sleep(.035)
    return {'reason': 'timeout'}


def worker(request, scratch):
    import libtorrent as lt

    ih = request['hash']
    if not re.fullmatch('[0-9a-f]{40}', ih):
        raise ValueError('expected a v1 hash')
    if request.get('lookup_only'):
        return lookup(ih, request['settings'], request['budget'])
    # Reserve time to close tracker connections before the primary starts.
    session = lt.session(dict(request['settings'], stop_tracker_timeout=1))
    params = lt.parse_magnet_uri('magnet:?xt=urn:btih:' + ih)
    params.save_path = str(scratch)
    params.trackers = request['trackers']
    params.tracker_tiers = list(range(len(params.trackers)))
    flags = lt.torrent_flags
    params.flags &= ~(flags.auto_managed | flags.paused)
    params.flags |= flags.upload_mode
    handle = session.add_torrent(params)
    handle.resume()
    peers = []
    deadline = time.monotonic() + request['budget']
    try:
        while time.monotonic() < deadline:
            state = handle.status()
            if state.total_done or state.total_payload_download:
                raise RuntimeError('scout received payload')
            if not state.paused:
                peers = [p.ip for p in handle.get_peer_info() if p.ip] or peers
            if state.has_metadata:
                data = handle.torrent_file().metadata()
                if not envelope(ih, data, lt.bdecode):
                    return {'reason': 'unsupported'}
                return {'reason': 'ready', 'info': base64.b64encode(data).decode(),
                        'addresses': peers[:64], 'payload': state.total_payload_download}
            time.sleep(.035)
        return {'reason': 'timeout'}
    finally:
        session.remove_torrent(handle)


def scout(hash_hex, settings, trackers, *, loopback, budget=8, lookup_only=False):
    """Return a verified metadata envelope and ephemeral peer hints, or fall back."""
    import libtorrent as lt

    if not 2 <= budget <= 30:
        raise ValueError('invalid scout budget')
    if lookup_only and (trackers or loopback):
        raise ValueError('DHT lookup requires a public trackerless test')
    request = dict(hash=hash_hex, trackers=trackers, settings=settings,
                   budget=budget - (.5 if lookup_only else 1.5), lookup_only=lookup_only)
    try:
        with tempfile.TemporaryDirectory(prefix='bt-scout-') as scratch:
            proc = subprocess.run([sys.executable, str(Path(__file__).resolve())],
                                  cwd=scratch, input=json.dumps(request).encode(),
                                  capture_output=True, timeout=budget)
            if proc.returncode or any(p.is_file() and p.stat().st_size
                                      for p in Path(scratch).rglob('*')):
                return 'worker-error', None, []
            result = json.loads(proc.stdout)
        if lookup_only and result['reason'] == 'peers':
            return 'peers', None, allowed_peers(result['addresses'], False)
        if result['reason'] != 'ready':
            return result['reason'], None, []
        raw = base64.b64decode(result['info'], validate=True)
        body = envelope(hash_hex, raw, lt.bdecode)
        if not body or result['payload'] != 0:
            return 'invalid', None, []
        return 'ready', body, allowed_peers(result['addresses'], loopback)
    except subprocess.TimeoutExpired:
        return 'worker-timeout', None, []
    except (OSError, ValueError, KeyError, TypeError, RuntimeError):
        return 'worker-error', None, []


if __name__ == '__main__':
    print(json.dumps(worker(json.load(sys.stdin), Path.cwd())))
