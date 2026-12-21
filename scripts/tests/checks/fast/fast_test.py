"""scripts/check/fast.py 按改动域选择快检步骤的合同测试。"""
import importlib.util
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch

REPO_ROOT = Path(__file__).resolve().parents[4]
FAST_PATH = REPO_ROOT / 'scripts/check/fast.py'
SPEC = importlib.util.spec_from_file_location('ubaa_check_fast', FAST_PATH)
FAST = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(FAST)


class FastCheckPlanTest(unittest.TestCase):
    def setUp(self):
        names = ('ubaa-core', 'ubaa_flutter_bridge', 'ubaa-cli', 'ubaa-runtime')
        packages = {name: {'manifest_path': REPO_ROOT / 'crates' / name.replace('-', '_') / 'Cargo.toml'}
                    for name in names}
        self.enterContext(patch.object(FAST, 'members', return_value=packages))

    def test_docs_only_skips_rust_and_dart_checks(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            names = [name for name, _, _ in FAST.build_plan(root, 'commit', ['docs/README.md'])]
            self.assertIn('sensitive', names)
            self.assertIn('docs-link-check', names)
            self.assertNotIn('rust-fmt', names)
            self.assertNotIn('dart-fmt', names)
            self.assertNotIn('rust-clippy', names)
            self.assertNotIn('flutter-analyze', names)

    def test_桌面Rust和共享原生输入不漏快检(self):
        for path in ('crates/ubaa_runtime/native/prompt.h', 'crates/ubaa_runtime/native/service.cc', 'crates/ubaa_runtime/build.rs',
                     'crates/ubaa_runtime/Cargo.toml', 'crates/ubaa_cli/src/main.rs',
                     'crates/ubaa_runtime/src/vault/paths.rs'):
            with self.subTest(path=path):
                names = {name for name, _, _ in FAST.build_plan(REPO_ROOT, 'push', [path])}
                self.assertTrue({'rust-fmt', 'rust-clippy'} <= names)
                self.assertEqual('flutter-analyze' in names, 'ubaa_cli' not in path)

    def test_rust_commit_and_push_plans(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            commit_names = [
                name for name, _, _ in FAST.build_plan(root, 'commit', ['crates/ubaa_core/src/lib.rs'])
            ]
            self.assertIn('rust-fmt', commit_names)
            self.assertNotIn('rust-clippy', commit_names)
            self.assertNotIn('flutter-analyze', commit_names)

    def test_快检直接执行对应脚本(self):
        paths = ['.githooks/pre-push', 'docs/index.md', 'crates/ubaa_cli/src/command/io/schema.rs']
        commands = {name: args for name, args, _ in FAST.build_plan(REPO_ROOT, 'commit', paths)}
        self.assertEqual(commands['sensitive'], [sys.executable, 'scripts/check/sensitive.py'])
        self.assertEqual(commands['shell-check'], ['bash', 'scripts/check/shell.sh', 'lenient'])
        self.assertEqual(commands['docs-link-check'], [sys.executable, 'scripts/check/docs_links.py'])
        self.assertEqual(commands['contract-version-check'], ['bash', 'scripts/check/contract-versions.sh'])

    def test_推送只检查改动包且根清单触发工作区(self):
        for paths, expected, features in [
            (['crates/ubaa_core/src/lib.rs', 'crates/ubaa_flutter_bridge/Cargo.toml'],
             ['-p', 'ubaa-core', '-p', 'ubaa_flutter_bridge'], ['--all-features']),
            (['Cargo.toml'], ['--workspace'], []),
            (['Cargo.lock'], ['--workspace'], []),
            (['rust-toolchain.toml'], ['--workspace'], []),
        ]:
            with self.subTest(paths=paths):
                steps = FAST.build_plan(REPO_ROOT, 'push', paths)
                clippy = next(args for name, args, _ in steps if name == 'rust-clippy')
                self.assertEqual(clippy, ['cargo', 'clippy', '--locked', *expected, '--all-targets',
                                          *features, '--keep-going', '--', '-D', 'warnings'])

    def test_dart_prod_commit_and_push_plans(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            target = root / 'packages/ubaa_ui/lib/src/sample.dart'
            target.parent.mkdir(parents=True)
            target.write_text('void main() {}\n')

            commit_names = [
                name for name, _, _ in FAST.build_plan(root, 'commit', ['packages/ubaa_ui/lib/src/sample.dart'])
            ]
            self.assertIn('dart-fmt', commit_names)
            self.assertNotIn('flutter-analyze', commit_names)

            push_steps = FAST.build_plan(root, 'push', ['packages/ubaa_ui/lib/src/sample.dart'])
            push_names = [name for name, _, _ in push_steps]
            self.assertIn('flutter-analyze', push_names)
            self.assertNotIn('dart-fmt', push_names)  # flutter-workspace.sh analyze 已包含格式检查

    def test_cli_changes_trigger_contract_version_check(self):
        for path in (
            'docs/contracts/cli-json.schema.json',
            'crates/ubaa_cli/src/command/io/schema.rs',
        ):
            with self.subTest(path=path), tempfile.TemporaryDirectory() as tmp:
                names = [name for name, _, _ in FAST.build_plan(Path(tmp), 'commit', [path])]
                self.assertIn('contract-version-check', names)
        with tempfile.TemporaryDirectory() as tmp:
            names = [
                name
                for name, _, _ in FAST.build_plan(
                    Path(tmp), 'commit', ['crates/ubaa_flutter_bridge/src/api/client.rs']
                )
            ]
            self.assertNotIn('contract-version-check', names)

    def test_run_steps_runs_all_by_default_and_respects_fail_fast(self):
        steps = [
            ('first', ['cmd1'], {}),
            ('second', ['cmd2'], {}),
            ('third', ['cmd3'], {}),
        ]
        seen: list[str] = []

        def fake_runner(command, _root, _env):
            seen.append(command[0])
            return 2 if command[0] == 'cmd1' else (3 if command[0] == 'cmd3' else 0)

        rc = FAST.run_steps(steps, Path('.'), 'push', runner=fake_runner)
        self.assertEqual(rc, 2)
        self.assertEqual(seen, ['cmd1', 'cmd2', 'cmd3'])

        seen.clear()
        rc_fast = FAST.run_steps(steps, Path('.'), 'push', fail_fast=True, runner=fake_runner)
        self.assertEqual(rc_fast, 2)
        self.assertEqual(seen, ['cmd1'])


if __name__ == '__main__':
    unittest.main()
