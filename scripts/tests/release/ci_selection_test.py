"""CI 生成选择、测试分组与汇总必须保留完整覆盖。"""
import importlib.util
import os
import unittest
import subprocess
import sys
import tempfile
import zipfile
from unittest.mock import patch
from pathlib import Path
ROOT = Path(__file__).resolve().parents[3]
if __name__ == '__main__':
    sys.path.insert(0, str(ROOT))
from scripts.tests.git_fixture import init_git_fixture
spec = importlib.util.spec_from_file_location('ci_plan', ROOT / 'scripts/check/ci/plan.py')
plan = importlib.util.module_from_spec(spec)
spec.loader.exec_module(plan)
spec = importlib.util.spec_from_file_location('ci_changes', ROOT / 'scripts/check/ci/changes.py')
changes = importlib.util.module_from_spec(spec)
spec.loader.exec_module(changes)

class SelectionTest(unittest.TestCase):
    def test_Cargokit变更选择构建工具回归(self):
        for source in ('packages/ubaa_bindings/cargokit/build_tool/lib/src/rustup.dart',
                       'packages/ubaa_bindings/cargokit/build_tool/test/host_toolchain_test.dart',
                       'crates/ubaa_flutter_bridge/cargokit.yaml', 'rust-toolchain.toml'):
            with self.subTest(source=source):
                self.assertTrue((ROOT / source).is_file())
                selected = changes.select([source])
                self.assertTrue(selected['flutter'])
                self.assertTrue(selected['cargokit'])
        self.assertFalse(changes.select(['packages/ubaa_ui/lib/src/app/shell.dart'])['cargokit'])
        self.assertTrue(changes.select(None)['cargokit'])

    def test_dev按构建输入选择目标和矩阵(self):
        cases = {
            'scripts/build/command.py': ({'cli', 'linux-bundle', 'windows', 'macos'},
                                         ['linux', 'windows', 'macos']),
            'apps/ubaa_flutter/ios/Runner/AppDelegate.swift': ({'ios-simulator'}, ['ios-simulator']),
            'packages/ubaa_bindings/android/build.gradle': ({'android-apk'}, ['android-apk'] * 3),
            'packages/ubaa_platform/native/linux/command_materials.cc': ({'cli', 'linux-bundle'}, ['linux']),
            'apps/ubaa_flutter/linux/CMakeLists.txt': ({'linux', 'linux-bundle'}, ['linux']),
            'crates/ubaa_command/src/lib.rs': ({'cli', 'linux-bundle', 'macos', 'windows'},
                                              ['linux', 'windows', 'macos']),
            'apps/ubaa_flutter/integration_test/synthetic/cache/shared_lifecycle_test.dart': (
                {'macos'}, ['macos']),
            'packages/connectivity_plus_ohos/ohos/src/main/ets/Plugin.ets': ({'ohos'}, []),
            'docs/project/status.md': (set(), []),
        }
        for source, (expected, platforms) in cases.items():
            with self.subTest(source=source):
                targets = changes.select([source])['build_targets']
                self.assertEqual(set(targets), expected)
                self.assertEqual([row['platform'] for row in changes.native_matrix(targets)['include']],
                                 platforms)

    def test_FRB配置同时选择生成检查与绑定消费者(self):
        selected = changes.select(['packages/ubaa_bindings/flutter_rust_bridge.yaml'])
        self.assertTrue(selected['codegen'])
        self.assertCountEqual(selected['build_targets'], [
            'android-apk', 'ios-simulator', 'linux', 'macos', 'windows', 'ohos', 'linux-bundle',
        ])

    def test_共享运行时修改覆盖六端和命令宿主(self):
        for path in ('crates/ubaa_runtime/src/lib.rs', 'crates/ubaa_runtime/src/shared.rs',
                     'crates/ubaa_runtime/Cargo.toml'):
            with self.subTest(path=path):
                selected = changes.select([path])
                self.assertTrue(selected['rust'])
                self.assertFalse(selected['desktop_rust_only'])
                self.assertEqual(selected['build_targets'], changes.build_targets(None))

    def test_dev纯桌面Rust不触发Flutter或移动端构建(self):
        members = {name: {'manifest_path': str(ROOT / 'crates' / name.replace('-', '_') / 'Cargo.toml'),
                          'dependencies': []} for name in ('ubaa-vault', 'ubaa-runtime', 'ubaa-cli')}
        with patch('rust_workspace.members', return_value=members):
            for path in ('crates/ubaa_vault/src/lib.rs', 'crates/ubaa_vault/Cargo.toml',
                         'crates/ubaa_vault/native/service.cc', 'crates/ubaa_runtime/src/desktop.rs',
                         'crates/ubaa_cli/src/main.rs', 'crates/ubaa_cli/Cargo.toml'):
                with self.subTest(path=path):
                    selected = changes.select([path])
                    self.assertTrue(selected['rust'])
                    self.assertTrue(selected['desktop_rust_only'])
                    self.assertFalse(selected['flutter'] or selected['cargokit'] or selected['build_targets'])
                    self.assertFalse(selected['codegen'])
        with patch('rust_workspace.members', side_effect=ValueError('无法确定本地依赖')):
            fallback = changes.select(['crates/ubaa_vault/src/lib.rs'])
            self.assertTrue(fallback['codegen'])
            self.assertFalse(fallback['desktop_rust_only'])
        shared = changes.select(['packages/ubaa_platform/native/linux/command_materials.cc'])
        self.assertTrue(shared['rust'] and shared['flutter'])
        self.assertFalse(shared['desktop_rust_only'])
        self.assertCountEqual(shared['build_targets'], ['cli', 'linux-bundle'])
        for other in ('crates/ubaa_core/src/lib.rs', 'crates/ubaa_command/src/lib.rs',
                      'packages/ubaa_ui/lib/src/app/shell.dart', 'Cargo.lock', 'scripts/check/fast.py'):
            self.assertFalse(changes.select(['crates/ubaa_cli/src/main.rs', other])['desktop_rust_only'])
        self.assertFalse(changes.select(None)['desktop_rust_only'])

    def test_回环命令测试入口选择体验测试而不构建图形安装包(self):
        for path in ('crates/ubaa_cli/examples/account_command_worker.rs', 'crates/ubaa_vault/src/synthetic.rs'):
            with self.subTest(path=path):
                selected = changes.select([path])
                self.assertTrue(selected['rust'])
                self.assertFalse(selected['desktop_rust_only'] or selected['codegen'] or selected['build_targets'])
                self.assertIn(['just', 'ux-e2e'], plan.select_checks(ROOT, [path])['extra'])

    def test_共享校园工具同时影响命令和六端但不改变绑定(self):
        selected = changes.select(['crates/ubaa_tools/src/campus.rs'])
        self.assertTrue(selected['rust'])
        self.assertFalse(selected['desktop_rust_only'] or selected['codegen'])
        self.assertEqual(selected['build_targets'], changes.build_targets(None))

    def test_dev单独修改AI源码选择Rust和所有原生构建(self):
        selected = changes.select(['crates/ubaa_ai/src/lib.rs'])
        self.assertTrue(selected['rust'])
        self.assertFalse(selected['codegen'])
        self.assertEqual(selected['build_targets'], sorted(set(changes.build_targets(None)) - {'cli'}))
        self.assertIn('ohos', selected['build_targets'])
        self.assertEqual(changes.build_targets(['crates/ubaa_test_support/src/lib.rs']), [])

    def test_平台手写文件必须有构建目标(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            init_git_fixture(root)
            owned = root / 'apps/ubaa_flutter/linux/runner/runner.cc'
            owned.parent.mkdir(parents=True)
            owned.write_text('// 合成夹具\n', encoding='utf-8')
            self.assertEqual(changes.unowned_platform_sources(root), [])

            relative = 'packages/ubaa_app/windows/unowned.cc'
            unowned = root / relative
            unowned.parent.mkdir(parents=True)
            unowned.write_text('// 合成夹具\n', encoding='utf-8')
            self.assertEqual(changes.unowned_platform_sources(root), [relative])

    def test_dev复用合并验收的生成选择(self):
        for source, expected in (('crates/ubaa_flutter_bridge/src/api/simple.rs', True),
                                 ('crates/ubaa_core/src/features/finance/parser.rs', False)):
            with self.subTest(source=source):
                self.assertEqual(changes.select([source])['codegen'], expected)
                self.assertEqual(changes.select([source])['codegen'],
                                 plan.codegen_required([source]))

    def test_夜间只跳过同一dev提交实际通过的运行(self):
        spec = importlib.util.spec_from_file_location('ci_nightly', ROOT / 'scripts/check/ci/nightly.py')
        nightly = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(nightly)
        repository = 'example/repo'
        sha = 'a' * 40
        ci_path = f'{repository}/.github/workflows/ci.yml@refs/heads/dev'
        runs = [{'workflow_runs': [
            {'id': 10, 'conclusion': 'success', 'referenced_workflows': [{'path': ci_path, 'sha': 'b' * 40}]},
            {'id': 11, 'conclusion': 'failure', 'referenced_workflows': [{'path': ci_path, 'sha': sha}]},
            {'id': 12, 'conclusion': 'success', 'referenced_workflows': [{'path': ci_path, 'sha': sha}]},
        ]}]
        skipped = [{'jobs': [{'name': 'verify', 'conclusion': 'skipped'}]}]
        accepted = [{'jobs': [{'name': 'verify / main-required', 'conclusion': 'success'}]}]
        for gate, expected in [(skipped, False), (accepted, True)]:
            with self.subTest(expected=expected), patch.object(nightly, 'api_pages', side_effect=[runs, gate]) as api:
                self.assertEqual(nightly.previously_accepted(repository, sha), expected)
                self.assertIn('/actions/runs/12/jobs', api.call_args.args[0])
                self.assertEqual(api.call_count, 2)

    def test_dev选择Flutter改动包及其消费者(self):
        selected = changes.select(['packages/ubaa_ui/lib/src/app/shell.dart'])
        self.assertTrue(selected['flutter'])
        self.assertCountEqual(selected['flutter_packages'],
                              ['ubaa_ui', 'ubaa_host', 'ubaa_flutter', 'ubaa_test_support', 'ubaa_app'])
        selected = changes.select(['docs/project/status.md'])
        self.assertFalse(selected['flutter'])
        self.assertEqual(selected['flutter_packages'], [])

    def test_dev共享改动和无比较基线选择全部Flutter包(self):
        for path in ('.github/workflows/dev.yml', 'scripts/check/ci/changes.py', 'justfile', 'pubspec.yaml',
                     'pubspec.lock', 'analysis_options.yaml'):
            with self.subTest(path=path):
                self.assertEqual(changes.select([path])['flutter_packages'], list(plan.PACKAGES))
        self.assertEqual(changes.select(None)['flutter_packages'], list(plan.PACKAGES))

    def test_dev单独修改Rust原因定义会运行Dart原因守卫(self):
        for path in ('crates/ubaa_core/src/features/finance/parser.rs',
                     'crates/ubaa_flutter_bridge/src/api/client.rs',
                     'crates/ubaa_flutter_bridge/src/api/offline.rs',
                     'crates/ubaa_flutter_bridge/src/bhpan_transfers.rs',
                     'crates/ubaa_flutter_bridge/src/hangzhou_challenge.rs',
                     'crates/ubaa_flutter_bridge/src/shared_logout.rs'):
            with self.subTest(path=path):
                selected = changes.select([path])
                self.assertTrue(selected['flutter'])
                self.assertLessEqual({'ubaa_app', 'ubaa_host', 'ubaa_ui', 'ubaa_flutter'},
                                     set(selected['flutter_packages']))
        selected = changes.select(['crates/ubaa_flutter_bridge/src/frb_generated.rs'])
        self.assertTrue(selected['codegen'])
        self.assertEqual(selected['flutter_packages'], [])

    def test_dev单独修改原生通道会运行Flutter通道守卫(self):
        for path in ('apps/ubaa_flutter/android/app/src/main/kotlin/WidgetChannel.kt',
                     'apps/ubaa_flutter/ios/Runner/BhpanPreviewPlugin.swift',
                     'apps/ubaa_flutter/macos/Runner/CommandRunner.swift',
                     'apps/ubaa_flutter/windows/runner/command_main.cpp',
                     'apps/ubaa_ohos/ohos/entry/src/main/ets/platform/GalleryImagePlugin.ets'):
            with self.subTest(path=path):
                selected = changes.select([path])
                self.assertTrue(selected['flutter'])
                self.assertIn('ubaa_platform', selected['flutter_packages'])

    def test_dev单独修改CLI_Schema会运行Rust合同守卫(self):
        selected = changes.select(['docs/contracts/cli-json.schema.json'])
        self.assertTrue(selected['rust'])

    def test_devFlutter入口不重复准备且只运行所选非golden测试(self):
        private = Path(os.environ.get('UBAA_TEST_TMP') or ROOT / 'target/test_tmp') / 'ci_selection'
        private.mkdir(parents=True, exist_ok=True)
        with tempfile.TemporaryDirectory(dir=private) as folder:
            fake_just = Path(folder) / 'just'
            fake_just.write_text('#!/bin/bash\nprintf "%s\\n" "${PWD##*/}" "$@"\n')
            fake_just.chmod(0o700)
            result = subprocess.run(
                ['bash', 'scripts/check/flutter-workspace.sh', 'test-non-golden', '["ubaa_ui","ubaa_host"]'],
                cwd=ROOT, capture_output=True, text=True,
                env={**os.environ, 'PATH': f'{folder}{os.pathsep}{os.environ["PATH"]}', 'UBAA_FLUTTER_HOME': ''})
        self.assertEqual(result.returncode, 0, result.stderr)
        ui = sorted(plan.flutter_files(ROOT, 'ubaa_ui', '0') + plan.flutter_files(ROOT, 'ubaa_ui', '1'))
        host = plan.flutter_files(ROOT, 'ubaa_host', 'all')
        self.assertTrue(plan.flutter_files(ROOT, 'ubaa_ui', 'golden'))
        self.assertEqual(result.stdout.splitlines(), [
            'ubaa_ui', 'flutter', 'test', '--no-pub', *ui, 'ubaa_host', 'flutter', 'test', '--no-pub', *host])

    def test_生成输入与实现改动分别选择(self):
        for path in ('crates/ubaa_flutter_bridge/src/api/account.rs', 'Cargo.lock',
                     'packages/ubaa_bindings/flutter_rust_bridge.yaml',
                     'packages/ubaa_bindings/lib/src/rust/frb_generated.dart'):
            self.assertTrue(plan.codegen_required([path]), path)
        for path in ('crates/ubaa_core/src/auth.rs', 'docs/site/guide/start.md',
                     'packages/ubaa_app/lib/state.dart'):
            self.assertFalse(plan.codegen_required([path]), path)
        self.assertTrue(plan.codegen_required(None))
        self.assertTrue(plan.codegen_required(['new_unknown_input']))

    def test_每个测试文件只分配一次且golden保持macOS(self):
        matrix = plan.flutter_matrix(ROOT)
        found = []
        for group in matrix['include']:
            paths = plan.flutter_files(ROOT, group['package'], group['group'])
            self.assertTrue(paths)
            found.extend((group['package'], path) for path in paths)
            if group['group'] == 'golden':
                self.assertEqual(group['os'], 'macos-26')
        expected = [(package, str(path.relative_to(ROOT / directory)))
                    for package, directory in plan.PACKAGES.items()
                    for path in (ROOT / directory / 'test').rglob('*_test.dart')]
        self.assertCountEqual(found, expected)
        self.assertEqual(len(found), len(set(found)))

    def test_只允许明确不需要的生成作业跳过(self):
        jobs = {'plan': {'result': 'success'}, 'rust-tests': {'result': 'success'},
                'codegen': {'result': 'skipped'}}
        self.assertTrue(plan.accepted(jobs, False))
        self.assertFalse(plan.accepted(jobs, True))
        for result in ('failure', 'cancelled', 'skipped'):
            jobs['rust-tests']['result'] = result
            self.assertFalse(plan.accepted(jobs, False))

    def test_Android单架构检查拒绝缺少库和混入其他架构(self):
        private = Path(os.environ.get('UBAA_TEST_TMP') or ROOT / 'target/test_tmp') / 'ci_selection'
        private.mkdir(parents=True, exist_ok=True)
        with tempfile.TemporaryDirectory(dir=private) as folder:
            artifact = Path(folder) / 'app.apk'
            base = ['classes.dex', 'assets/flutter_assets/AssetManifest.bin',
                    'lib/arm64-v8a/libubaa_flutter_bridge.so', 'lib/arm64-v8a/libflutter.so']
            for files, abi, expected in [(base, 'arm64-v8a', 0),
                                          (base[:-1], 'arm64-v8a', 1),
                                          (base + ['lib/x86_64/libextra.so'], 'arm64-v8a', 1),
                                          (base, 'unknown', 2), (base, '', 1)]:
                with self.subTest(abi=abi, files=files):
                    with zipfile.ZipFile(artifact, 'w', compression=zipfile.ZIP_DEFLATED) as archive:
                        for name in files:
                            archive.writestr(name, 'fixture')
                    result = subprocess.run(['bash', str(ROOT / 'scripts/release/verify-flutter-artifact.sh'),
                                             'android-apk', str(artifact), abi], capture_output=True, text=True)
                    self.assertEqual(result.returncode, expected, result.stdout + result.stderr)

    def test_Android产物检查拒绝任意未压缩原生库(self):
        private = Path(os.environ.get('UBAA_TEST_TMP') or ROOT / 'target/test_tmp') / 'ci_selection'
        private.mkdir(parents=True, exist_ok=True)
        with tempfile.TemporaryDirectory(dir=private) as folder:
            artifact = Path(folder) / 'app.apk'
            for abi in ('', 'arm64-v8a'):
                for stored in (False, True):
                    with self.subTest(abi=abi, stored=stored):
                        with zipfile.ZipFile(artifact, 'w', compression=zipfile.ZIP_DEFLATED) as archive:
                            archive.writestr('classes.dex', 'fixture')
                            archive.writestr('assets/flutter_assets/AssetManifest.bin', 'fixture')
                            abis = (abi,) if abi else ('arm64-v8a', 'armeabi-v7a', 'x86_64')
                            for target in abis:
                                for name in ('libubaa_flutter_bridge.so', 'libflutter.so'):
                                    archive.writestr(f'lib/{target}/{name}', 'fixture')
                            archive.writestr('lib/arm64-v8a/libextra.so', 'fixture',
                                             compress_type=zipfile.ZIP_STORED if stored else zipfile.ZIP_DEFLATED)
                        result = subprocess.run(['bash', str(ROOT / 'scripts/release/verify-flutter-artifact.sh'),
                                                 'android-apk', str(artifact), abi], capture_output=True, text=True)
                        self.assertEqual(result.returncode, 1 if stored else 0, result.stdout + result.stderr)

if __name__ == '__main__':
    unittest.main()
