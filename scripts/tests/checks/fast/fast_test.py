"""scripts/check/fast.py 按改动域选择快检步骤的合同测试。"""
import importlib.util
from pathlib import Path
import tempfile
import unittest

REPO_ROOT = Path(__file__).resolve().parents[4]
FAST_PATH = REPO_ROOT / 'scripts/check/fast.py'
SPEC = importlib.util.spec_from_file_location('ubaa_check_fast', FAST_PATH)
FAST = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(FAST)


class FastCheckPlanTest(unittest.TestCase):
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
        for path in ('crates/ubaa_vault/native/prompt.h', 'crates/ubaa_vault/native/service.cc', 'crates/ubaa_vault/build.rs',
                     'crates/ubaa_runtime/Cargo.toml', 'crates/ubaa_cli/src/main.rs',
                     'crates/ubaa_vault/src/paths.rs'):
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

            push_steps = FAST.build_plan(root, 'push', ['crates/ubaa_core/src/lib.rs'])
            push_names = [name for name, _, _ in push_steps]
            self.assertIn('rust-fmt', push_names)
            self.assertIn('rust-clippy', push_names)
            clippy = next(command for name, command, _ in push_steps if name == 'rust-clippy')
            self.assertEqual(
                clippy,
                [
                    'cargo',
                    'clippy',
                    '--locked',
                    '--workspace',
                    '--all-targets',
                    '--all-features',
                    '--keep-going',
                    '--',
                    '-D',
                    'warnings',
                ],
            )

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

    def test_bridge_and_cli_changes_trigger_contract_version_check(self):
        for path in (
            'crates/ubaa_flutter_bridge/src/api/client.rs',
            'docs/contracts/cli-json.schema.json',
            'crates/ubaa_command/src/io/schema.rs',
        ):
            with self.subTest(path=path), tempfile.TemporaryDirectory() as tmp:
                names = [name for name, _, _ in FAST.build_plan(Path(tmp), 'commit', [path])]
                self.assertIn('contract-version-check', names)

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
