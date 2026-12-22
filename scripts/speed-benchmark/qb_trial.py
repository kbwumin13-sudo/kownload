#!/usr/bin/env python3
"""Build an opt-in desktop core and run one supervised, loopback-only qB trial."""
import argparse
import base64
import contextlib
import ctypes
import hashlib
import http.client
import http.cookiejar
import http.server
import json
import os
from pathlib import Path
import secrets
import socket
import struct
import subprocess
import tempfile
import threading
import time
import urllib.parse
import urllib.request

from bt_trial import StartResult

ROOT = Path(__file__).resolve().parents[2]


def build(output):
    # Only the isolated build replaces the registration. Never alter the tree.
    model = ROOT / 'pkg/download/model.go'
    src = model.read_text()
    original = '"github.com/GopeedLab/gopeed/internal/protocol/bt"'
    if src.count(original) != 1:
        raise RuntimeError('review the BT manager registration before building')
    if output.exists():
        raise FileExistsError(output)
    with tempfile.TemporaryDirectory() as scratch:
        tmp = Path(scratch)
        override = tmp / 'trial-model.go'
        override.write_text(src.replace(original, 'bt "github.com/GopeedLab/gopeed/internal/protocol/qbtrial"'))
        overlay = tmp / 'overlay.json'
        overlay.write_text(json.dumps({'Replace': {str(model): str(override)}}))
        subprocess.run(['go', 'build', '-tags', 'nosqlite,qbtrial', '-overlay', str(overlay),
                        '-trimpath', '-buildmode=c-shared', '-ldflags=-w -s',
                        '-o', str(output), './bind/desktop'], cwd=ROOT, check=True)


def driver(tool, params):
    return json.loads(subprocess.check_output(['cua-driver', 'call', tool, json.dumps(params)]))


def require(condition, reason):
    if not condition:
        raise RuntimeError(reason)


def wait_for(predicate, seconds=10):
    end = time.monotonic() + seconds
    while time.monotonic() < end:
        if predicate():
            return
        time.sleep(.1)
    raise TimeoutError('trial condition not reached')


@contextlib.contextmanager
def isolated_qb(app, root):
    profile = root / 'profile'
    config = profile / 'qBittorrent/config'
    config.mkdir(parents=True)
    with socket.socket() as sock:
        sock.bind(('127.0.0.1', 0))
        port = sock.getsockname()[1]
    password = secrets.token_hex(24)
    salt = secrets.token_bytes(16)
    digest = hashlib.pbkdf2_hmac('sha512', password.encode(), salt, 100000, 64)
    verifier = ':'.join(base64.b64encode(x).decode() for x in (salt, digest))
    (config / 'qBittorrent.ini').write_text(rf"""[BitTorrent]
Session\Interface=lo0
Session\InterfaceName=lo0
Session\DHTEnabled=false
Session\LSDEnabled=false
Session\PeXEnabled=false
[Preferences]
General\StartMinimized=true
General\CheckForUpdates=false
WebUI\Address=127.0.0.1
WebUI\Enabled=true
WebUI\Port={port}
WebUI\Username=trial
WebUI\Password_PBKDF2="@ByteArray({verifier})"
WebUI\LocalHostAuth=true
[Network]
PortForwardingEnabled=false
""")
    running = {a['pid'] for a in driver('list_apps', {})['apps'] if a.get('running')}
    instance = driver('launch_app', dict(name=str(app), creates_new_application_instance=True,
        additional_arguments=['--no-splash', '--confirm-legal-notice', '--profile=' + str(profile),
                              '--webui-port=' + str(port)]))
    pid = instance['pid']
    require(pid not in running, 'expected a fresh qB instance')
    origin = f'http://127.0.0.1:{port}'
    jar = http.cookiejar.CookieJar()

    class NoRedirect(urllib.request.HTTPRedirectHandler):
        def redirect_request(self, *args):
            return None

    opener = urllib.request.build_opener(urllib.request.ProxyHandler({}),
                                         urllib.request.HTTPCookieProcessor(jar), NoRedirect())

    def api(path, data=None):
        body = urllib.parse.urlencode(data).encode() if data is not None else None
        req = urllib.request.Request(origin + '/api/v2/' + path, data=body, headers={'Referer': origin + '/'})
        with opener.open(req, timeout=4) as res:
            return res.read().decode()

    def owned():
        proc = subprocess.run(['ps', '-p', str(pid), '-o', 'args='], capture_output=True, text=True)
        return ('--profile=' + str(profile)) in proc.stdout and ('--webui-port=' + str(port)) in proc.stdout

    def login():
        try:
            return api('auth/login', {'username': 'trial', 'password': password}).strip() in ('Ok.', '')
        except OSError:
            return False

    authenticated = False
    try:
        wait_for(owned)
        wait_for(login)
        authenticated = True
        require(api('app/version').strip() == 'v5.2.3', 'unexpected qB version')
        require(not json.loads(api('torrents/info')), 'profile is not empty')
        prefs = dict(refresh_interval=300, upnp=False, bittorrent_protocol=1,
                     dht=False, pex=False, lsd=False, proxy_type='None')
        api('app/setPreferences', {'json': json.dumps(prefs)})
        current = json.loads(api('app/preferences'))
        require(current['current_network_interface'] == 'lo0' and current['web_ui_address'] == '127.0.0.1'
                and not any(current[k] for k in ('dht', 'pex', 'lsd', 'upnp')), 'route mismatch')
        sid = next(c.value for c in jar if c.name == f'QBT_SID_{port}')
        yield port, sid, api
    finally:
        if owned():
            if authenticated:
                with contextlib.suppress(OSError):
                    api('app/shutdown', {})
            if not authenticated and owned():
                subprocess.run(['kill', '-TERM', str(pid)], check=False)
            wait_for(lambda: not owned(), 15)


@contextlib.contextmanager
def fixture(root):
    import libtorrent as lt

    source = root / 'seed'
    source.mkdir()
    payload = hashlib.shake_256(b'qbtrial').digest(12 << 20)
    (source / 'payload.bin').write_bytes(payload)
    files = lt.file_storage()
    files.add_file('payload.bin', len(payload))
    b = lt.create_torrent(files, 256 << 10, flags=lt.create_torrent.v1_only)
    lt.set_piece_hashes(b, str(source))
    ti = lt.torrent_info(b.generate())
    session = lt.session(dict(listen_interfaces='127.0.0.1:0', enable_dht=False,
        enable_natpmp=False, enable_upnp=False, enable_lsd=False,
        enable_incoming_utp=False, enable_outgoing_utp=False))
    h = session.add_torrent(dict(ti=ti, save_path=str(source)))
    h.set_upload_limit(1 << 20)
    wait_for(lambda: h.status().is_seeding)
    ih = str(ti.info_hashes().v1)

    class Tracker(http.server.BaseHTTPRequestHandler):
        def log_message(self, *args):
            pass

        def do_GET(self):
            peers = socket.inet_aton('127.0.0.1') + struct.pack('!H', session.listen_port())
            body = lt.bencode({b'complete': 1, b'peers': peers, b'interval': 60})
            self.send_response(200)
            self.send_header('Content-Length', str(len(body)))
            self.end_headers()
            self.wfile.write(body)

    with http.server.ThreadingHTTPServer(('127.0.0.1', 0), Tracker) as server:
        threading.Thread(target=server.serve_forever, daemon=True).start()
        try:
            tracker = f'http://127.0.0.1:{server.server_port}/announce'
            yield ih, 'magnet:?xt=urn:btih:' + ih + '&tr=' + urllib.parse.quote(tracker, safe=''), payload
        finally:
            server.shutdown()
            session.remove_torrent(h)


def exercise(lib, app, root):
    out = root / 'out'
    out.mkdir()
    with fixture(root) as (ih, uri, payload), isolated_qb(app, root) as (port, sid, qb):
        desc = dict(port=port, sid=sid, root=str(out), hash=ih, recover=True,
                    input=hashlib.sha256(uri.encode()).hexdigest())
        with os.fdopen(os.open('.qb-trial.json', os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600), 'w') as fh:
            json.dump(desc, fh)
        core = ctypes.CDLL(str(lib))
        core.Start.argtypes = [ctypes.c_char_p]
        core.Start.restype = StartResult
        core.Stop.restype = None
        token = secrets.token_hex(24)
        server = core.Start(json.dumps(dict(network='tcp', address='127.0.0.1:0', apiToken=token,
                             storage='mem', storageDir=str(root / 'state'), refreshInterval=100)).encode())
        require(not server.error, 'trial core did not start')

        def api(path, data=None, method='GET'):
            c = http.client.HTTPConnection('127.0.0.1', server.port, timeout=10)
            try:
                c.request(method, '/api/v1/' + path, body=json.dumps(data) if data else None,
                          headers={'Content-Type': 'application/json', 'X-Api-Token': token})
                result = json.load(c.getresponse())
                require(result['code'] == 0, 'trial API rejected operation')
                return result.get('data')
            finally:
                c.close()

        try:
            require(not api('tasks'), 'unexpected task history')
            key = 'tasks/' + api('tasks', {'req': {'url': uri, 'protocol': 'bt'},
                                            'opts': {'path': str(out)}}, 'POST')
            wait_for(lambda: api(key)['progress']['downloaded'] >= 1 << 20, 30)
            api(key + '/pause', method='PUT')
            wait_for(lambda: json.loads(qb('torrents/info'))[0]['state'] == 'stoppedDL')
            before = json.loads(qb('torrents/info'))[0]['completed']
            time.sleep(1)
            require(json.loads(qb('torrents/info'))[0]['completed'] == before, 'pause not held')
            api(key + '/continue', method='PUT')
            wait_for(lambda: api(key)['status'] in ('done', 'error'), 75)
            require(api(key)['status'] == 'done', 'task failed')
            api(key + '?force=false', method='DELETE')
            wait_for(lambda: not json.loads(qb('torrents/info')))
            require(not api('tasks') and (out / 'payload.bin').read_bytes() == payload, 'output mismatch')
            print(json.dumps(dict(verified=True, pauseHeld=True, removed=True, size=len(payload))))
        finally:
            core.Stop()


if __name__ == '__main__':
    parser = argparse.ArgumentParser()
    parser.add_argument('--app', required=True, type=Path, help='qBittorrent 5.2.3 app on macOS')
    args = parser.parse_args()
    app = args.app.resolve(strict=True)
    with tempfile.TemporaryDirectory(prefix='qb-lab-') as tmp:
        work = Path(tmp).resolve()
        binary = work / 'core.dylib'
        build(binary)
        with contextlib.chdir(work):
            exercise(binary, app, work)
