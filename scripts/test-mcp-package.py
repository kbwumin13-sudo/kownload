#!/usr/bin/env python3
"""Package behavior checks, with real temporary bytes and mocked signing tools."""
import hashlib
import importlib.util
import io
import json
import pathlib
import shutil
import sys
import tarfile
import tempfile
import unittest
from unittest import mock


def load(name, filename):
    spec = importlib.util.spec_from_file_location(name, pathlib.Path(__file__).with_name(filename))
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


build = load('kownload_build_test', 'build-macos.py')
notices = load('kownload_notice_test', 'collect-macos-notices.py')


class PreviewHomeTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix='p', dir='/private/tmp')
        self.addCleanup(self.temp.cleanup)
        self.root = pathlib.Path(self.temp.name)
        self.home = self.root / 'h'
        self.home.mkdir(mode=0o700)
        self.identity = {'bundleId': 'io.github.kbwumin13-sudo.kownload',
                         'apiSocket': 'ipc/api.sock', 'hostSocket': 'ipc/host.sock'}

    def storage(self, home=None, identity=None):
        return build.private_preview_storage(home or self.home, identity or self.identity)

    def test_standard_root_is_selected_without_creating_it(self):
        expected = self.home / 'Library/Application Support' / self.identity['bundleId']
        self.assertEqual(self.storage(), expected)
        self.assertFalse((self.home / 'Library').exists())
        self.assertEqual(self.storage(), expected)

    def test_invalid_home_type_alias_or_scope_refuses(self):
        file = self.root / 'file'
        file.write_bytes(b'keep')
        link = self.root / 'link'
        link.symlink_to(self.home, target_is_directory=True)
        for home in [pathlib.Path('relative'), pathlib.Path('/private/tmp'),
                     pathlib.Path('/tmp') / self.root.name / 'h', file, link,
                     self.root / 'missing', self.root / 'h/../h']:
            with self.subTest(home=home), self.assertRaises(RuntimeError):
                self.storage(home)
        self.assertEqual(file.read_bytes(), b'keep')

    def test_unsafe_owner_and_permissions_refuse_without_changes(self):
        before = self.home.stat()
        with mock.patch.object(build.os, 'getuid', return_value=before.st_uid + 1):
            with self.assertRaisesRegex(RuntimeError, 'owner'):
                self.storage()
        self.home.chmod(0o770)
        with self.assertRaisesRegex(RuntimeError, 'permissions'):
            self.storage()
        self.assertEqual(self.home.stat().st_mode & 0o777, 0o770)

    def test_existing_standard_root_ancestors_are_validated(self):
        library = self.home / 'Library'
        library.symlink_to(self.root, target_is_directory=True)
        with self.assertRaises(RuntimeError):
            self.storage()
        library.unlink()
        library.write_bytes(b'keep non-directory')
        with self.assertRaises(RuntimeError):
            self.storage()
        self.assertEqual(library.read_bytes(), b'keep non-directory')
        library.unlink()
        library.mkdir(mode=0o700)
        library.chmod(0o777)
        with self.assertRaisesRegex(RuntimeError, 'permissions'):
            self.storage()
        self.assertEqual(library.stat().st_mode & 0o777, 0o777)

    def test_inspection_permission_failure_propagates_without_writing(self):
        with mock.patch.object(pathlib.Path, 'lstat', side_effect=PermissionError('fixture')):
            with self.assertRaisesRegex(RuntimeError, 'cannot be inspected'):
                self.storage()
        self.assertFalse((self.home / 'Library').exists())

    def test_existing_ipc_link_refuses_without_following_or_modifying_it(self):
        storage = self.storage()
        storage.mkdir(parents=True, mode=0o700)
        target = self.root / 'elsewhere'
        target.mkdir(mode=0o700)
        (target / 'keep').write_bytes(b'unchanged')
        (storage / 'ipc').symlink_to(target, target_is_directory=True)
        with self.assertRaises(RuntimeError):
            self.storage()
        self.assertTrue((storage / 'ipc').is_symlink())
        self.assertEqual((target / 'keep').read_bytes(), b'unchanged')

    def test_socket_limit_uses_utf8_bytes_and_rejects_unsafe_identity(self):
        unicode_home = self.root / ('界' * 3)
        unicode_home.mkdir(mode=0o700)
        socket = unicode_home / 'Library/Application Support' / self.identity['bundleId'] / 'ipc/host.sock'
        self.assertLessEqual(len(str(socket)), 103)
        self.assertGreater(len(str(socket).encode('utf-8')), 103)
        with self.assertRaisesRegex(RuntimeError, 'socket'):
            self.storage(unicode_home)
        for changes in [{'hostSocket': '../host.sock'}, {'apiSocket': '/api.sock'},
                        {'bundleId': '../other'}, {'hostSocket': 'ipc/' + 'x' * 104}]:
            with self.subTest(changes=changes), self.assertRaises(RuntimeError):
                self.storage(identity={**self.identity, **changes})

    def test_main_rejects_before_creating_any_build_destination(self):
        config = self.root / 'repo/config'
        config.mkdir(parents=True)
        (config / 'identity.json').write_text(json.dumps(self.identity))
        destination = self.root / 'output'
        work = self.root / 'work'
        invalid = self.root / 'missing'
        cases = [[ '--preview-home', str(self.home)],
                 ['--preview', '--preview-home', str(invalid)]]
        for extra in cases:
            argv = ['build-macos.py', '--output', str(destination), '--work-dir', str(work), *extra]
            with self.subTest(extra=extra), mock.patch.object(sys, 'argv', argv), \
                 mock.patch.object(build, 'REPO', config.parent), \
                 mock.patch.object(build, 'output', side_effect=['', 'a' * 40, 'a' * 40]), \
                 mock.patch.object(build, 'run') as run, \
                 mock.patch.object(build.subprocess, 'check_output') as subprocess_output:
                with self.assertRaises((SystemExit, RuntimeError)):
                    build.main()
                run.assert_not_called()
                subprocess_output.assert_not_called()
                self.assertFalse(destination.exists())
                self.assertFalse(work.exists())


class PackageTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix='k14-mcp-package-')
        self.addCleanup(self.temp.cleanup)
        self.root = pathlib.Path(self.temp.name)
        self.app = self.root / 'kownload.app'
        self.helper = self.app / build.MCP_HELPER
        self.helper.parent.mkdir(parents=True)
        (self.app / 'Contents/Resources').mkdir()
        self.helper.write_bytes(b'\xcf\xfa\xed\xfeMCP fixture')
        self.manifest = {'sourceCommit': 'a' * 40, 'releaseVersion': '1.9.3-kownload.26',
                         'architecture': 'arm64', 'preview': True}
        self.calls = []
        self.verified = False
        self.break_outer = False

    def signer(self, *args, **kwargs):
        self.calls.append(args)
        if args[0] != 'codesign':
            return
        target = pathlib.Path(args[-1])
        if '--force' in args:
            self.assertNotIn('--deep', args)
            if target == self.helper:
                self.helper.write_bytes(self.helper.read_bytes() + b'signed bytes')
            if target == self.app:
                metadata = json.loads((self.app / 'Contents/Resources/build-manifest.json').read_text())
                self.assertEqual(metadata['mcp']['sha256'], hashlib.sha256(self.helper.read_bytes()).hexdigest())
                if self.break_outer:
                    self.helper.write_bytes(self.helper.read_bytes() + b'late recursive change')
        elif '--verify' in args and target == self.app:
            self.verified = True

    def version(self, *args, **kwargs):
        self.assertTrue(self.verified, 'must verify App before executing packaged version')
        self.assertEqual(args, (self.helper, '--version'))
        return 'kownload-mcp ' + build.mcp_version(self.manifest['releaseVersion'], self.manifest['sourceCommit']) + ' read-api=1'

    def seal(self):
        with mock.patch.object(build, 'run', self.signer), mock.patch.object(build, 'output', self.version):
            build.seal_candidate(self.app, self.root / 'entitlements', self.manifest, build.MCP_SDK_VERSION)

    def test_hash_is_after_inner_signing_and_version_after_outer_verification(self):
        old = hashlib.sha256(self.helper.read_bytes()).hexdigest()
        self.seal()
        self.assertNotEqual(self.manifest['mcp']['sha256'], old)
        self.assertEqual(self.manifest['mcp']['sha256'], hashlib.sha256(self.helper.read_bytes()).hexdigest())
        self.assertEqual(self.manifest['mcp']['sourceCommit'], self.manifest['sourceCommit'])
        self.assertEqual(self.manifest['mcp']['readApiVersion'], 1)

    def test_go_mcp_skips_apple_strip_but_keeps_signing_and_other_stripping(self):
        executable = self.app / 'Contents/MacOS/kownload'
        executable.parent.mkdir()
        executable.write_bytes(b'\xcf\xfa\xed\xfeApp fixture')
        sign = self.signer

        def reject_mcp_strip(*args, **kwargs):
            if args[:2] == ('xcrun', 'strip') and args[-1] == self.helper:
                raise RuntimeError('indirect symbols cannot be stripped')
            sign(*args, **kwargs)

        with mock.patch.object(build, 'run', reject_mcp_strip), mock.patch.object(build, 'output', self.version):
            build.seal_candidate(self.app, self.root / 'entitlements', self.manifest, build.MCP_SDK_VERSION)
        self.assertIn(('xcrun', 'strip', '-S', '-x', executable), self.calls)
        self.assertIn(('codesign', '--force', '--sign', '-', self.helper), self.calls)
        self.assertTrue(self.verified)

    def test_unexpected_outer_resigning_is_detected_before_version_execution(self):
        self.break_outer = True
        with self.assertRaisesRegex(RuntimeError, 'digest differs'):
            self.seal()

    def test_final_image_bytes_are_checked_again(self):
        self.seal()
        mounted = self.root / 'mounted.app'
        shutil.copytree(self.app, mounted)
        metadata = json.loads((mounted / 'Contents/Resources/build-manifest.json').read_text())
        build.verify_packaged_mcp(mounted, metadata)
        (mounted / build.MCP_HELPER).write_bytes(b'changed image bytes')
        with self.assertRaisesRegex(RuntimeError, 'digest differs'):
            build.verify_packaged_mcp(mounted, metadata)

    def test_unknown_helper_path_is_not_executed(self):
        self.manifest['mcp'] = build.mcp_metadata(self.app, self.manifest, build.MCP_SDK_VERSION)
        self.manifest['mcp']['helperPath'] = '../unknown'
        with mock.patch.object(build, 'output') as output:
            with self.assertRaises(RuntimeError):
                build.verify_packaged_mcp(self.app, self.manifest, execute_version=True)
            output.assert_not_called()

    def test_symlink_helper_and_parents_refuse(self):
        target = self.root / 'elsewhere'
        self.helper.rename(target)
        self.helper.symlink_to(target)
        with self.assertRaisesRegex(RuntimeError, 'ordinary'):
            build.mcp_metadata(self.app, self.manifest, build.MCP_SDK_VERSION)
        self.helper.unlink()
        self.helper.parent.rmdir()
        self.helper.parent.symlink_to(self.root)
        with self.assertRaisesRegex(RuntimeError, 'ordinary'):
            build.mcp_metadata(self.app, self.manifest, build.MCP_SDK_VERSION)

    def test_incompatible_version_or_sdk_refuses(self):
        self.manifest['mcp'] = build.mcp_metadata(self.app, self.manifest, build.MCP_SDK_VERSION)
        with mock.patch.object(build, 'output', return_value='kownload-mcp old read-api=1'):
            with self.assertRaisesRegex(RuntimeError, 'version differs'):
                build.verify_packaged_mcp(self.app, self.manifest, execute_version=True)
        with self.assertRaisesRegex(RuntimeError, 'SDK'):
            build.mcp_metadata(self.app, self.manifest, 'v9.0.0')

    def test_existing_non_mcp_package_does_not_claim_or_execute_mcp(self):
        self.helper.unlink()
        def sign(*args, **kwargs):
            self.calls.append(args)
        with mock.patch.object(build, 'run', sign), mock.patch.object(build, 'output') as output:
            build.seal_candidate(self.app, self.root / 'entitlements', self.manifest)
            output.assert_not_called()
        self.assertNotIn('mcp', self.manifest)

    def test_nested_dependencies_and_root_sources_share_complete_archive(self):
        deps = [{'module': 'example.invalid/core', 'version': 'v1.0.0', 'sum': 'h1:core'},
                {'module': 'github.com/modelcontextprotocol/go-sdk', 'version': 'v1.7.0', 'sum': 'h1:sdk'}]
        nested = {'modulePath': 'cmd/kownload-mcp', 'modules': [deps[1]]}
        zips = {}
        for i, dep in enumerate(deps):
            z = self.root / f'module-{i}.zip'
            z.write_bytes(b'original source zip ' + dep['module'].encode())
            zips[dep['module'] + '@' + dep['version']] = str(z)
            context = self.root if i == 0 else self.root / 'cmd/kownload-mcp'
            context.mkdir(parents=True, exist_ok=True)
            (context / 'go.sum').write_text(f"{dep['module']} {dep['version']} {dep['sum']}\n{dep['module']} {dep['version']}/go.mod h1:mod\n")
        def metadata(*args, **kwargs):
            i = 0 if args[-1].startswith('example.invalid/core@') else 1
            dep = deps[i]
            self.assertEqual(kwargs['cwd'], self.root if i == 0 else self.root / 'cmd/kownload-mcp')
            return json.dumps({'Path': dep['module'], 'Version': dep['version'], 'Sum': dep['sum'], 'Zip': zips[args[-1]]})
        archive = self.root / 'source.tar.gz'
        with tarfile.open(archive, 'w:gz') as bundle, mock.patch.object(build, 'load', return_value=notices), mock.patch.object(notices, 'run', metadata):
            original = b'original tracked source'
            entry = tarfile.TarInfo('cmd/kownload-mcp/go.mod')
            entry.size = len(original)
            bundle.addfile(entry, io.BytesIO(original))
            build.add_module_sources(bundle, deps, 'go', self.root, nested)
        with tarfile.open(archive) as bundle:
            self.assertEqual(bundle.extractfile('cmd/kownload-mcp/go.mod').read(), original)
            self.assertEqual(json.load(bundle.extractfile('mcp-go-modules.json')), nested)
            self.assertEqual(json.load(bundle.extractfile('go-modules.json')), deps)
            archived = [bundle.extractfile(m).read() for m in bundle.getmembers() if m.name.endswith('.zip')]
            self.assertCountEqual(archived, [pathlib.Path(p).read_bytes() for p in zips.values()])

    def test_binary_index_includes_nested_sdk(self):
        raw = 'binary:\n\tpath\tkownload-mcp\n\tdep\tgithub.com/modelcontextprotocol/go-sdk\tv1.7.0\th1:fixture\n'
        with mock.patch.object(notices, 'run', return_value=raw):
            self.assertEqual(notices.binary_modules('go', self.helper),
                             [{'module': 'github.com/modelcontextprotocol/go-sdk', 'version': 'v1.7.0', 'sum': 'h1:fixture'}])

    def test_notices_use_nested_locked_checksums_without_mutating_root(self):
        nested = self.root / 'cmd/kownload-mcp'
        nested.mkdir(parents=True)
        module = 'example.invalid/nested'
        lock = f'{module} v1.0.0 h1:fixture\n{module} v1.0.0/go.mod h1:mod\n'
        (nested / 'go.sum').write_text(lock)
        (self.root / 'go.sum').write_text('# unchanged root lock\n')
        (self.root / 'third_party').mkdir()
        for name in ['LICENSE', 'THIRD_PARTY_NOTICES.md']:
            (self.root / name).write_text(name)
        dep = self.root / 'module'; dep.mkdir(); (dep / 'LICENSE').write_text('original license')
        goroot = self.root / 'go'; goroot.mkdir(); (goroot / 'LICENSE').write_text('Go license')
        flutter = self.root / 'flutter'; flutter.mkdir(); (flutter / 'LICENSE').write_text('Flutter license')
        pods = self.root / 'ui/flutter/macos/Pods/Target Support Files/Pods-Runner/Pods-Runner-acknowledgements.plist'
        pods.parent.mkdir(parents=True); pods.write_text('native acknowledgements')

        def query(*args, **kwargs):
            if args[1:3] == ('version', '-m'):
                return f'binary:\n\tdep\t{module}\tv1.0.0\th1:fixture\n'
            if args[1:4] == ('mod', 'download', '-json'):
                self.assertEqual(kwargs['cwd'], nested)
                return json.dumps({'Path': module, 'Version': 'v1.0.0', 'Sum': 'h1:fixture', 'Dir': str(dep)})
            self.assertEqual(args[1:], ('env', 'GOROOT'))
            return str(goroot)

        with mock.patch.object(notices, 'run', query):
            result = notices.collect(self.root, self.root / 'legal', [self.helper], 'go', flutter)
        self.assertEqual(result[0]['sum'], 'h1:fixture')
        self.assertEqual((self.root / 'go.sum').read_text(), '# unchanged root lock\n')
        self.assertEqual((nested / 'go.sum').read_text(), lock)

    def test_unknown_module_lock_and_mismatched_source_refuse(self):
        dep = {'module': 'example.invalid/core', 'version': 'v1.0.0', 'sum': 'h1:expected'}
        with mock.patch.object(notices, 'run') as query:
            with self.assertRaisesRegex(RuntimeError, 'no matching source lock'):
                notices.module_source('go', self.root, dep)
            query.assert_not_called()
        (self.root / 'go.sum').write_text('example.invalid/core v1.0.0 h1:expected\nexample.invalid/core v1.0.0/go.mod h1:mod\n')
        for patch in [{'Path': 'other'}, {'Version': 'v2.0.0'}, {'Sum': 'h1:other'}, {'Error': 'unavailable'}]:
            meta = {'Path': dep['module'], 'Version': dep['version'], 'Sum': dep['sum'], **patch}
            with self.subTest(patch=patch), mock.patch.object(notices, 'run', return_value=json.dumps(meta)):
                with self.assertRaisesRegex(RuntimeError, 'differs from binary'):
                    notices.module_source('go', self.root, dep)


class RepositorySourceTests(unittest.TestCase):
    commit = 'a' * 40

    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix='k14-self-source-')
        self.addCleanup(self.temp.cleanup)
        self.repo = pathlib.Path(self.temp.name)
        self.nested = self.repo / 'cmd/kownload-mcp'
        self.nested.mkdir(parents=True)
        files = {'go.mod': 'module ' + notices.SELF_MODULE + '\n',
                 'go.sum': '# root lock\n',
                 'cmd/kownload-mcp/go.mod': 'module ' + notices.MCP_MODULE + '\n',
                 'cmd/kownload-mcp/go.sum': '# nested lock\n',
                 'LICENSE': 'original root license\n',
                 'THIRD_PARTY_NOTICES.md': 'original notices\n',
                 'pkg/mcpwritepolicy/policy.go': 'package mcpwritepolicy\n'}
        for name, value in files.items():
            path = self.repo / name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text(value)
        self.files = list(files)
        self.dep = {'module': notices.SELF_MODULE, 'version': 'v0.0.0', 'sum': '',
                    'replace': {'path': '../..', 'version': '(devel)', 'sum': ''}}
        self.metadata = {'Path': notices.SELF_MODULE, 'Version': 'v0.0.0',
                         'Dir': str(self.repo), 'GoMod': str(self.repo / 'go.mod'),
                         'Replace': {'Path': '../..', 'Dir': str(self.repo),
                                     'GoMod': str(self.repo / 'go.mod')}}
        self.index = {**self.dep, 'sourceKind': 'repository', 'sourceCommit': self.commit,
                      'sourcePath': '.', 'source': '.',
                      'notices': ['LICENSE', 'THIRD_PARTY_NOTICES.md']}

    def query(self, *args, **kwargs):
        self.assertEqual(args, ('go', 'list', '-m', '-mod=readonly', '-json',
                                notices.SELF_MODULE))
        self.assertEqual(kwargs['cwd'], self.nested)
        return json.dumps(self.metadata)

    def archive(self, commit=None):
        stream = io.BytesIO()
        with tarfile.open(fileobj=stream, mode='w', format=tarfile.PAX_FORMAT,
                          pax_headers={'comment': commit or self.commit}) as bundle:
            for name in self.files:
                raw = (self.repo / name).read_bytes()
                member = tarfile.TarInfo(name)
                member.size = len(raw)
                bundle.addfile(member, io.BytesIO(raw))
        return stream.getvalue()

    def package_source(self, archive, *, original=None, omit=()):
        stream = io.BytesIO()
        with tarfile.open(fileobj=stream, mode='w') as bundle:
            with tarfile.open(fileobj=io.BytesIO(archive)) as tree:
                for member in tree:
                    if member.name not in omit:
                        bundle.addfile(member, tree.extractfile(member))
            with mock.patch.object(build, 'load', return_value=notices), \
                    mock.patch.object(notices, 'run', self.query):
                build.add_module_sources(bundle, [self.index], 'go', self.repo,
                                         source_commit=self.commit,
                                         original_archive=original if original is not None else archive)
        return stream.getvalue()

    def test_binary_index_keeps_self_replacement_and_old_external_shape(self):
        raw = ('binary:\n\tdep\t' + notices.SELF_MODULE + '\tv0.0.0\n'
               '\t=>\t../..\t(devel)\t\n\t\n'
               '\tdep\tgithub.com/modelcontextprotocol/go-sdk\tv1.7.0\th1:locked\n')
        with mock.patch.object(notices, 'run', return_value=raw):
            self.assertEqual(notices.binary_modules('go', 'binary'), [
                self.dep, {'module': 'github.com/modelcontextprotocol/go-sdk',
                           'version': 'v1.7.0', 'sum': 'h1:locked'}])
        for raw in ['\t=>\t../..\t(devel)\n',
                    '\tdep\tx\tv0.0.0\n\t=>\t../..\t(devel)\n\t=>\t../..\t(devel)\n',
                    '\tdep\tx\tv0.0.0\n\t=>\t../..\t(devel)\t\tunknown\n',
                    '\tdep\tx\n']:
            with mock.patch.object(notices, 'run', return_value=raw), self.assertRaises(RuntimeError):
                notices.binary_modules('go', 'binary')

    def test_self_source_has_no_fabricated_sum_zip_or_download(self):
        with mock.patch.object(notices, 'run', self.query):
            meta = notices.module_source('go', self.repo, self.dep, self.commit)
        self.assertEqual(meta['SourceKind'], 'repository')
        self.assertEqual(meta['SourceCommit'], self.commit)
        self.assertEqual(meta['SourcePath'], '.')
        self.assertNotIn('Sum', meta)
        self.assertNotIn('Zip', meta)
        archive = self.package_source(self.archive())
        with tarfile.open(fileobj=io.BytesIO(archive)) as bundle:
            self.assertFalse(any(n.endswith('.zip') for n in bundle.getnames()))
            self.assertEqual(json.load(bundle.extractfile('go-modules.json')), [self.index])
            for name in self.files:
                self.assertEqual(bundle.extractfile(name).read(), (self.repo / name).read_bytes())

    def test_foreign_replacements_versions_and_missing_commit_refuse(self):
        variants = [{**self.dep, 'module': 'example.invalid/foreign'},
                    {**self.dep, 'version': 'v1.0.0'}, {**self.dep, 'sum': 'h1:fake'},
                    {k: v for k, v in self.dep.items() if k != 'replace'}]
        for path in ['../sibling', '../../outside', str(self.repo)]:
            variants.append({**self.dep, 'replace': {**self.dep['replace'], 'path': path}})
        for dep in variants:
            with self.subTest(dep=dep), mock.patch.object(notices, 'run') as query, \
                    self.assertRaises(RuntimeError):
                notices.module_source('go', self.repo, dep, self.commit)
            query.assert_not_called()
        for commit in [None, '', 'b' * 39, 'A' * 40]:
            with self.subTest(commit=commit), self.assertRaises(RuntimeError):
                notices.module_source('go', self.repo, self.dep, commit)

    def test_actual_go_list_root_and_both_module_identities_must_match(self):
        for scope in ['root', 'nested']:
            file = (self.repo if scope == 'root' else self.nested) / 'go.mod'
            old = file.read_bytes()
            file.write_text('module example.invalid/other\n')
            with self.subTest(scope=scope), mock.patch.object(notices, 'run') as query, \
                    self.assertRaises(RuntimeError):
                notices.module_source('go', self.repo, self.dep, self.commit)
            query.assert_not_called()
            file.write_bytes(old)
        for patch in [{'Dir': str(self.repo.parent)},
                      {'Replace': {**self.metadata['Replace'], 'Dir': str(self.repo.parent)}},
                      {'Replace': {**self.metadata['Replace'], 'GoMod': str(self.nested / 'go.mod')}},
                      {'Replace': {**self.metadata['Replace'], 'Version': 'v1.0.0'}},
                      {'Sum': 'h1:fake'}, {'Version': 'v1.0.0'}]:
            with self.subTest(patch=patch), mock.patch.object(
                    notices, 'run', return_value=json.dumps({**self.metadata, **patch})), \
                    self.assertRaises(RuntimeError):
                notices.module_source('go', self.repo, self.dep, self.commit)

    def test_archive_commit_missing_members_and_changed_source_refuse(self):
        with self.assertRaisesRegex(RuntimeError, 'commit differs'):
            self.package_source(self.archive('b' * 40))
        archive = self.archive()
        with self.assertRaisesRegex(RuntimeError, 'absent'):
            self.package_source(archive, omit=['go.mod'])
        (self.repo / 'pkg/mcpwritepolicy/policy.go').write_text('package foreign\n')
        with self.assertRaisesRegex(RuntimeError, 'differs from the original'):
            self.package_source(archive)
        with tarfile.open(fileobj=io.BytesIO(), mode='w') as bundle, \
                mock.patch.object(build, 'load', return_value=notices), \
                mock.patch.object(notices, 'run', self.query), self.assertRaises(RuntimeError):
            build.add_module_sources(bundle, [self.index], 'go', self.repo,
                                     source_commit=self.commit)

    def test_collector_marks_only_self_as_repository_and_copies_root_notices(self):
        (self.repo / 'third_party').mkdir()
        goroot = self.repo / 'sdk-go'
        flutter = self.repo / 'sdk-flutter'
        for directory in [goroot, flutter]:
            directory.mkdir()
            (directory / 'LICENSE').write_text('SDK license\n')
        pods = self.repo / 'ui/flutter/macos/Pods/Target Support Files/Pods-Runner/Pods-Runner-acknowledgements.plist'
        pods.parent.mkdir(parents=True)
        pods.write_text('native fixture\n')

        def query(*args, **kwargs):
            if args[1:3] == ('version', '-m'):
                return '\tdep\t' + notices.SELF_MODULE + '\tv0.0.0\n\t=>\t../..\t(devel)\n'
            if args[1:3] == ('list', '-m'):
                return self.query(*args, **kwargs)
            self.assertEqual(args[1:], ('env', 'GOROOT'))
            return str(goroot)

        with mock.patch.object(notices, 'run', query):
            index = notices.collect(self.repo, self.repo / 'legal', ['binary'], 'go',
                                    flutter, self.commit)
        self.assertEqual(index, [self.index])
        for name in self.index['notices']:
            self.assertEqual((self.repo / 'legal' / name).read_bytes(),
                             (self.repo / name).read_bytes())

    def torrent_fixture(self):
        root = self.repo / notices.TORRENT_SOURCE
        files = {'go.mod': f'module {notices.TORRENT_MODULE}\n', 'go.sum': '# upstream lock\n',
                 'NOTICE.md': 'Backport provenance\n', 'announcer.go': 'package torrent\n',
                 'testdata/fixture.bin': 'tracker test fixture\n'}
        for name, content in files.items():
            path = root / name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text(content)
        upstream = pathlib.Path(notices.__file__).resolve().parents[1] / notices.TORRENT_SOURCE
        for name in notices.TORRENT_LICENSES:
            (root / name).parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(upstream / name, root / name)
        self.files += [f'{notices.TORRENT_SOURCE}/{name}' for name in [*files, *notices.TORRENT_LICENSES]]
        dep = {'module': notices.TORRENT_MODULE, 'version': notices.TORRENT_VERSION,
               'sum': '', 'replace': {'path': './' + notices.TORRENT_SOURCE,
                                      'version': '(devel)', 'sum': ''}}
        return root, dep

    def torrent_query(self, *args, cwd):
        self.assertEqual(args, ('go', 'list', '-m', '-mod=readonly', '-json',
                                notices.TORRENT_MODULE))
        self.assertIn(cwd, [self.repo, self.nested])
        path = './' if cwd == self.repo else '../../'
        root = (self.repo / notices.TORRENT_SOURCE).resolve()
        location = {'Dir': str(root), 'GoMod': str(root / 'go.mod')}
        return json.dumps({'Path': notices.TORRENT_MODULE, 'Version': notices.TORRENT_VERSION,
                           **location, 'Replace': {'Path': path + notices.TORRENT_SOURCE, **location}})

    def test_fixed_torrent_replacement_resolves_from_both_modules(self):
        root, dep = self.torrent_fixture()
        nested = {**dep, 'replace': {**dep['replace'], 'path': '../../' + notices.TORRENT_SOURCE}}
        for binary in [dep, nested]:
            with self.subTest(binary=binary), mock.patch.object(notices, 'run', self.torrent_query):
                meta = notices.module_source('go', self.repo, binary, self.commit)
                self.assertEqual(meta['Dir'], str(root.resolve()))
                self.assertEqual(meta['SourcePath'], notices.TORRENT_SOURCE)
                self.assertNotIn('Sum', meta)
                self.assertNotIn('Zip', meta)
        for bad in [{**dep, 'version': 'v1.62.0'}, {**dep, 'sum': 'h1:upstream'},
                    {**dep, 'replace': {**dep['replace'], 'version': 'v1.62.0'}},
                    {**dep, 'replace': {**dep['replace'], 'path': str(root)}},
                    {**dep, 'replace': {**dep['replace'], 'path': './other/../' + notices.TORRENT_SOURCE}}]:
            with self.subTest(bad=bad), mock.patch.object(notices, 'run') as query, \
                    self.assertRaisesRegex(RuntimeError, 'Unsupported torrent backport'):
                notices.module_source('go', self.repo, bad, self.commit)
            query.assert_not_called()

    def test_torrent_go_list_must_resolve_each_reviewed_context(self):
        root, dep = self.torrent_fixture()

        def wrong_nested_location(*args, cwd):
            meta = json.loads(self.torrent_query(*args, cwd=cwd))
            if cwd == self.nested:
                meta['Replace']['Dir'] = str(root.parent)
            return json.dumps(meta)

        with mock.patch.object(notices, 'run', wrong_nested_location), \
                self.assertRaisesRegex(RuntimeError, 'does not use this source root'):
            notices.module_source('go', self.repo, dep, self.commit)

    def test_torrent_notices_stay_original_and_source_links_refuse(self):
        root, dep = self.torrent_fixture()
        legal = self.repo / 'legal'
        notices.copy_third_party_notices(self.repo, legal)
        self.assertEqual({p.relative_to(legal / notices.TORRENT_SOURCE).as_posix()
                          for p in (legal / notices.TORRENT_SOURCE).rglob('*') if p.is_file()},
                         set(notices.TORRENT_NOTICES))
        for name in notices.TORRENT_NOTICES:
            self.assertEqual((legal / notices.TORRENT_SOURCE / name).read_bytes(),
                             (root / name).read_bytes())
        source = root / 'announcer.go'
        source.rename(root / 'original.go')
        source.symlink_to('original.go')
        with self.assertRaisesRegex(RuntimeError, 'non-regular source entry'):
            notices.module_source('go', self.repo, dep, self.commit)
        source.unlink()
        (root / 'LICENSE').write_text('different license')
        with self.assertRaisesRegex(RuntimeError, 'license differs from upstream'):
            notices.module_source('go', self.repo, dep, self.commit)

    def test_torrent_bundle_keeps_the_exact_patched_tree_and_attribution(self):
        root, dep = self.torrent_fixture()
        with mock.patch.object(notices, 'run', self.torrent_query):
            meta = notices.module_source('go', self.repo, dep, self.commit)
        index = notices.repository_index(dep, meta)
        result = self.repo / 'source-fixture.tar.gz'
        original = self.archive()
        with mock.patch.object(build, 'load', return_value=notices), \
                mock.patch.object(notices, 'run', self.torrent_query):
            build.write_source_bundle(result, original, [index], 'go', self.repo, None, self.commit)
            with self.assertRaisesRegex(RuntimeError, 'source context differs'):
                build.write_source_bundle(self.repo / 'wrong-index.tar.gz', original,
                                          [{**index, 'sourcePath': '.'}], 'go', self.repo, None, self.commit)
            (root / 'testdata/fixture.bin').write_text('another test fixture\n')
            with self.assertRaisesRegex(RuntimeError, 'differs from the original Git archive'):
                build.write_source_bundle(self.repo / 'wrong-source.tar.gz', original, [index],
                                          'go', self.repo, None, self.commit)
        with tarfile.open(result) as bundle:
            self.assertEqual(json.load(bundle.extractfile('go-modules.json')), [index])
            self.assertFalse(any(name.endswith('.zip') for name in bundle.getnames()))
        with self.assertRaisesRegex(RuntimeError, 'source bytes differ in the source bundle'):
            build.verify_bundled_repository_sources(result, self.repo, meta['SourceFiles'])


if __name__ == '__main__':
    unittest.main()
