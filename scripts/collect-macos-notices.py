#!/usr/bin/env python3
"""Collect licenses from the exact Go modules in compiled binaries and SDKs.

The Flutter build emits its own NOTICES.Z. Native Pod acknowledgements are
included separately. Missing module legal material stops packaging.
"""
import argparse
import hashlib
import json
import pathlib
import re
import shutil
import subprocess

SELF_MODULE = 'github.com/GopeedLab/gopeed'
MCP_MODULE = 'github.com/kbwumin13-sudo/kownload/cmd/kownload-mcp'
TORRENT_MODULE = 'github.com/anacrolix/torrent'
TORRENT_VERSION = 'v1.62.1-0.20261117094750-ffbaa65d54e7'
TORRENT_SOURCE = 'third_party/anacrolix-torrent'
TORRENT_LICENSES = {
    'LICENSE': '1f256ecad192880510e84ad60474eab7589218784b9a50bc7ceee34c2b91f1d5',
    'webtorrent/LICENSE': 'b72ab937e8d9ca92ce101e33fcde46b1ab8b362afb1c10c78950f070791f263b',
}
TORRENT_NOTICES = ('NOTICE.md', *TORRENT_LICENSES)
ED2K_MODULE = 'github.com/monkeyWie/goed2k'
ED2K_SOURCE = 'third_party/goed2k'
ED2K_VERSION = 'v0.0.0-20260317100435-7a7575cf2447'
ED2K_LICENSES = {'LICENSE': '48e281a110a19e7967083e41dd1ac8b43d14aedf876e057d732b84d44c34c73d'}
ED2K_NOTICES = ('NOTICE.md', *ED2K_LICENSES)


def run(*args, cwd=None):
    return subprocess.check_output(list(map(str, args)), cwd=cwd, text=True)


def binary_modules(go, binary):
    modules = []
    current = None
    for line in run(go, 'version', '-m', binary).splitlines():
        fields = line.strip().split('\t')
        if fields[0] == 'dep':
            if len(fields) not in [3, 4]:
                raise RuntimeError('Invalid Go binary dependency metadata')
            current = {'module': fields[1], 'version': fields[2],
                       'sum': fields[3] if len(fields) > 3 else ''}
            modules.append(current)
        elif fields[0] == '=>':
            if current is None or 'replace' in current or len(fields) not in [3, 4]:
                raise RuntimeError('Invalid Go binary replacement metadata')
            current['replace'] = {'path': fields[1], 'version': fields[2],
                                  'sum': fields[3] if len(fields) > 3 else ''}
        elif fields[0]:
            current = None
    return modules


def require_directory(directory):
    if directory.is_symlink() or not directory.is_dir():
        raise RuntimeError('Repository replacement directory differs: ' + str(directory))


def require_module_identity(directory, wanted):
    mod = directory / 'go.mod'
    if mod.is_symlink() or not mod.is_file():
        raise RuntimeError('Repository module identity is missing')
    paths = re.findall(r'(?m)^module\s+(\S+)[ \t]*$', mod.read_text())
    if paths != [wanted]:
        raise RuntimeError('Repository module identity differs')


def repository_source(go, repo, module, source_commit):
    if (module['module'] != SELF_MODULE or module['version'] != 'v0.0.0' or
            module['sum'] != '' or module.get('replace') !=
            {'path': '../..', 'version': '(devel)', 'sum': ''} or
            not isinstance(source_commit, str) or
            not re.fullmatch('[0-9a-f]{40}', source_commit)):
        raise RuntimeError('Unsupported Go module replacement')
    repo = pathlib.Path(repo)
    nested = repo / 'cmd/kownload-mcp'
    for directory in [repo, repo / 'cmd', nested]:
        require_directory(directory)
    for directory, wanted in [(repo, SELF_MODULE), (nested, MCP_MODULE)]:
        require_module_identity(directory, wanted)
    meta = json.loads(run(go, 'list', '-m', '-mod=readonly', '-json',
                          SELF_MODULE, cwd=nested))
    replacement = meta.get('Replace', {})
    root = repo.resolve(strict=True)
    if (meta.get('Path') != SELF_MODULE or meta.get('Version') != 'v0.0.0' or
            replacement.get('Path') != '../..' or replacement.get('Version') or
            meta.get('Sum') or replacement.get('Sum') or
            not replacement.get('Dir') or not meta.get('Dir') or
            pathlib.Path(replacement['Dir']).resolve(strict=True) != root or
            pathlib.Path(meta['Dir']).resolve(strict=True) != root or
            not replacement.get('GoMod') or not meta.get('GoMod') or
            pathlib.Path(replacement['GoMod']).resolve(strict=True) != root / 'go.mod' or
            pathlib.Path(meta['GoMod']).resolve(strict=True) != root / 'go.mod'):
        raise RuntimeError('Repository replacement does not use this source root')
    return {'Path': SELF_MODULE, 'Version': 'v0.0.0', 'Dir': str(root),
            'SourceKind': 'repository', 'SourceCommit': source_commit,
            'SourcePath': '.', 'Notices': ['LICENSE', 'THIRD_PARTY_NOTICES.md']}


def backport_source_files(repo, source, notices, licenses):
    root = repo / source
    for directory in [repo, root.parent, root]:
        require_directory(directory)
    files = set()
    for entry in root.rglob('*'):
        if entry.is_symlink() or not (entry.is_file() or entry.is_dir()):
            raise RuntimeError('Torrent backport contains a non-regular source entry: ' + str(entry))
        if entry.is_file():
            files.add(entry.relative_to(root).as_posix())
    if not {'go.mod', 'go.sum', *notices} <= files:
        raise RuntimeError('Torrent backport source or notices are missing')
    for name, expected in licenses.items():
        if hashlib.sha256((root / name).read_bytes()).hexdigest() != expected:
            raise RuntimeError('Torrent backport license differs from upstream: ' + name)
    return files


def backport_source(go, repo, module, source_commit, source, name, version, notices, licenses):
    nested = repo / 'cmd/kownload-mcp'
    contexts = [(repo, SELF_MODULE, './' + source),
                (nested, MCP_MODULE, '../../' + source)]
    allowed = [{'path': path, 'version': '(devel)', 'sum': ''} for _, _, path in contexts]
    if (module['module'] != name or module['version'] != version or module['sum'] != '' or
            module['replace'] not in allowed or not isinstance(source_commit, str) or
            not re.fullmatch('[0-9a-f]{40}', source_commit)):
        raise RuntimeError('Unsupported torrent backport replacement')
    files = backport_source_files(repo, source, notices, licenses)
    require_directory(repo / 'cmd')
    require_directory(nested)
    root = (repo / source).resolve(strict=True)
    require_module_identity(root, name)
    for directory, identity, path in contexts:
        require_module_identity(directory, identity)
        meta = json.loads(run(go, 'list', '-m', '-mod=readonly', '-json',
                              name, cwd=directory))
        replacement = meta.get('Replace', {})
        if ('Error' in meta or meta.get('Path') != name or
                meta.get('Version') != version or meta.get('Sum') or
                replacement.get('Path') != path or replacement.get('Version') or
                replacement.get('Sum') or any(
                    entry.get('Dir') != str(root) or entry.get('GoMod') != str(root / 'go.mod')
                    for entry in [meta, replacement])):
            raise RuntimeError('Torrent backport replacement does not use this source root')
    return {'Path': name, 'Version': version, 'Dir': str(root),
            'SourceKind': 'repository', 'SourceCommit': source_commit,
            'SourcePath': source,
            'SourceFiles': {f'{source}/{name}' for name in files},
            'Notices': [f'{source}/{name}' for name in notices]}


def torrent_source_files(repo):
    return backport_source_files(repo, TORRENT_SOURCE, TORRENT_NOTICES, TORRENT_LICENSES)


def torrent_source(go, repo, module, source_commit):
    return backport_source(go, repo, module, source_commit, TORRENT_SOURCE, TORRENT_MODULE,
                           TORRENT_VERSION, TORRENT_NOTICES, TORRENT_LICENSES)


def repository_index(module, meta):
    return {**module, 'sourceKind': 'repository', 'sourceCommit': meta['SourceCommit'],
            'sourcePath': meta['SourcePath'], 'source': meta['SourcePath'],
            'notices': meta['Notices']}


def module_source(go, repo, module, source_commit=None):
    name, version, checksum = module['module'], module['version'], module['sum']
    if name == ED2K_MODULE and 'replace' in module:
        return backport_source(go, repo, module, source_commit, ED2K_SOURCE, ED2K_MODULE,
                               ED2K_VERSION, ED2K_NOTICES, ED2K_LICENSES)
    if name == TORRENT_MODULE and 'replace' in module:
        return torrent_source(go, repo, module, source_commit)
    if name == SELF_MODULE or 'replace' in module:
        return repository_source(go, repo, module, source_commit)
    # Nested dependencies may not occur in the root go.sum. Use the reviewed
    # lock that owns both checksums, instead of updating the root or requiring
    # a fresh sumdb lookup for an already locked nested module.
    for directory in [repo, repo / 'cmd/kownload-mcp']:
        lock = directory / 'go.sum'
        if not lock.is_file():
            continue
        lines = lock.read_text().splitlines()
        if (not checksum or f'{name} {version} {checksum}' not in lines or
                not any(line.startswith(f'{name} {version}/go.mod h1:') for line in lines)):
            continue
        meta = json.loads(run(go, 'mod', 'download', '-json', name + '@' + version, cwd=directory))
        if ('Error' in meta or meta.get('Path') != name or
                meta.get('Version') != version or meta.get('Sum') != checksum):
            raise RuntimeError('Go module source differs from binary: ' + name)
        return meta
    raise RuntimeError('Go module has no matching source lock: ' + name + '@' + version)


def copy_third_party_notices(repo, destination):
    third_party = repo / 'third_party'
    torrent = repo / TORRENT_SOURCE

    def ignore_torrent_source(directory, names):
        return [torrent.name, 'goed2k'] if pathlib.Path(directory) == third_party else []

    # Keep the full backport in Corresponding Source and ship only its legal
    # material in the app and browser helper, alongside the other notices.
    if torrent.exists() or torrent.is_symlink():
        torrent_source_files(repo)
        for name in TORRENT_NOTICES:
            notice = destination / TORRENT_SOURCE / name
            notice.parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(torrent / name, notice)
    ed2k = repo / ED2K_SOURCE
    if ed2k.exists() or ed2k.is_symlink():
        backport_source_files(repo, ED2K_SOURCE, ED2K_NOTICES, ED2K_LICENSES)
        for name in ED2K_NOTICES:
            notice = destination / ED2K_SOURCE / name
            notice.parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(ed2k / name, notice)
    shutil.copytree(third_party, destination / 'third_party', dirs_exist_ok=True,
                    ignore=ignore_torrent_source)


def collect(repo, destination, binaries, go, flutter, source_commit=None):
    destination.mkdir(parents=True, exist_ok=True)
    for name in ['LICENSE', 'THIRD_PARTY_NOTICES.md']:
        shutil.copy2(repo / name, destination / name)
    copy_third_party_notices(repo, destination)
    modules = {}
    for binary in binaries:
        for module in binary_modules(go, binary):
            key = (module['module'], module['version'])
            if key in modules and modules[key] != module:
                raise RuntimeError('Go binaries use different module sources')
            modules[key] = module
    index = []
    for (name, version), module in sorted(modules.items()):
        checksum = module['sum']
        meta = module_source(go, repo, module, source_commit)
        if meta.get('SourceKind') == 'repository':
            index.append(repository_index(module, meta))
            continue
        root = pathlib.Path(meta['Dir'])
        legal = [p for p in root.iterdir() if p.is_file() and
                 re.match(r'(?i)(licen[sc]e|copying|notice|copyright|patents)', p.name)]
        # Some Go x modules keep their BSD license in a parent source folder.
        if not legal:
            raise RuntimeError('Missing Go license: ' + name + '@' + version)
        target = destination / 'go' / (name.replace('/', '_') + '@' + version)
        target.mkdir(parents=True, exist_ok=True)
        for file in legal:
            shutil.copy2(file, target / file.name)
        escaped = ''.join('!' + c.lower() if c.isupper() else c for c in name)
        index.append({'module': name, 'version': version, 'sum': checksum,
                      'source': 'https://proxy.golang.org/' + escaped + '/@v/' + version + '.zip',
                      'notices': [str(p.relative_to(destination)) for p in target.iterdir()]})
    (destination / 'go-modules.json').write_text(json.dumps(index, indent=2) + '\n')
    sdk = destination / 'sdk'
    sdk.mkdir(exist_ok=True)
    shutil.copy2(pathlib.Path(run(go, 'env', 'GOROOT').strip()) / 'LICENSE', sdk / 'Go-LICENSE')
    shutil.copy2(flutter / 'LICENSE', sdk / 'Flutter-LICENSE')
    dart = flutter / 'bin/cache/dart-sdk/LICENSE'
    if dart.exists():
        shutil.copy2(dart, sdk / 'Dart-LICENSE')
    pods = repo / 'ui/flutter/macos/Pods/Target Support Files/Pods-Runner/Pods-Runner-acknowledgements.plist'
    if not pods.exists():
        raise RuntimeError('Missing native CocoaPods acknowledgements')
    shutil.copy2(pods, destination / 'CocoaPods-acknowledgements.plist')
    return index


if __name__ == '__main__':
    p = argparse.ArgumentParser()
    p.add_argument('--repo', type=pathlib.Path, required=True)
    p.add_argument('--destination', type=pathlib.Path, required=True)
    p.add_argument('--go', required=True)
    p.add_argument('--flutter', type=pathlib.Path, required=True)
    p.add_argument('--source-commit')
    p.add_argument('binaries', type=pathlib.Path, nargs='+')
    a = p.parse_args()
    print('Go modules with notices:', len(collect(
        a.repo, a.destination, a.binaries, a.go, a.flutter, a.source_commit)))
