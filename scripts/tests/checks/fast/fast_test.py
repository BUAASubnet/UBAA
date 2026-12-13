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
            names = [name for name, _, _ in FAST.build_plan(root, 'commit', ['docs/README.md'], None)]
            self.assertIn('sensitive', names)
            self.assertIn('docs-link-check', names)
            self.assertIn('cargo-lock-check', names)
            self.assertNotIn('structure-source', names)
            self.assertNotIn('rust-fmt', names)
            self.assertNotIn('dart-fmt', names)
            self.assertNotIn('dart-guard', names)

    def test_桌面Rust和共享原生输入不漏快检(self):
        for path in ('crates/ubaa_vault/native/service.cc', 'crates/ubaa_vault/build.rs',
                     'crates/ubaa_runtime/Cargo.toml', 'crates/ubaa_cli/src/main.rs',
                     'packages/ubaa_platform/native/linux/command_materials.cc'):
            with self.subTest(path=path):
                names = {name for name, _, _ in FAST.build_plan(REPO_ROOT, 'push', [path], 'HEAD')}
                self.assertTrue({'structure-source', 'rust-fmt', 'rust-clippy', 'rust-guard', 'cli-guard'} <= names)
                self.assertFalse({'flutter-analyze', 'dart-guard'} & names)

    def test_rust_commit_and_push_plans(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            commit_names = [
                name for name, _, _ in FAST.build_plan(root, 'commit', ['crates/ubaa_core/src/lib.rs'], None)
            ]
            self.assertIn('structure-source', commit_names)
            self.assertIn('rust-fmt', commit_names)
            self.assertNotIn('rust-clippy', commit_names)
            self.assertNotIn('flutter-analyze', commit_names)

            push_steps = FAST.build_plan(root, 'push', ['crates/ubaa_core/src/lib.rs'], 'origin/dev')
            push_names = [name for name, _, _ in push_steps]
            self.assertIn('rust-fmt', push_names)
            self.assertIn('rust-clippy', push_names)
            self.assertIn('rust-guard', push_names)
            self.assertNotIn('test-diff', push_names)
            envs = {name: env for name, _, env in push_steps}
            self.assertEqual(envs['structure-source'], {'UBAA_STRUCTURE_BASE': 'origin/dev'})
            self.assertEqual(envs['rust-guard'], {'UBAA_STRUCTURE_BASE': 'origin/dev'})
            clippy_cmd = dict((n, c) for n, c, _ in push_steps)['rust-clippy']
            self.assertIn('--locked', clippy_cmd)
            self.assertIn('--keep-going', clippy_cmd)

    def test_dart_prod_commit_and_push_plans(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            target = root / 'packages/ubaa_ui/lib/src/sample.dart'
            target.parent.mkdir(parents=True)
            target.write_text('void main() {}\n')

            commit_names = [
                name for name, _, _ in FAST.build_plan(root, 'commit', ['packages/ubaa_ui/lib/src/sample.dart'], None)
            ]
            self.assertIn('structure-source', commit_names)
            self.assertIn('dart-fmt', commit_names)
            self.assertIn('dart-guard', commit_names)
            self.assertNotIn('cli-guard', commit_names)
            self.assertNotIn('flutter-analyze', commit_names)

            push_steps = FAST.build_plan(root, 'push', ['packages/ubaa_ui/lib/src/sample.dart'], 'origin/dev')
            push_names = [name for name, _, _ in push_steps]
            self.assertIn('dart-guard', push_names)
            self.assertNotIn('cli-guard', push_names)
            self.assertIn('flutter-analyze', push_names)
            self.assertNotIn('dart-fmt', push_names)  # flutter-workspace.sh analyze 已包含格式检查
            self.assertEqual(
                {name: env for name, _, env in push_steps}['dart-guard'],
                {'UBAA_STRUCTURE_BASE': 'origin/dev'},
            )

    def test_dart_test_only_skips_dart_guard(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            for rel in (
                'packages/ubaa_domain/test/sample_test.dart',
                'packages/ubaa_ui/test/sample_test.dart',
            ):
                target = root / rel
                target.parent.mkdir(parents=True)
                target.write_text('void main() {}\n')

            domain_names = [
                name for name, _, _ in FAST.build_plan(
                    root, 'commit', ['packages/ubaa_domain/test/sample_test.dart'], None,
                )
            ]
            self.assertIn('dart-fmt', domain_names)
            self.assertNotIn('dart-guard', domain_names)
            self.assertNotIn('cli-guard', domain_names)

            ui_test_names = [
                name for name, _, _ in FAST.build_plan(
                    root, 'commit', ['packages/ubaa_ui/test/sample_test.dart'], None,
                )
            ]
            self.assertIn('dart-guard', ui_test_names)
            self.assertNotIn('cli-guard', ui_test_names)

    def test_bridge_changes_trigger_contract_version_and_shape_in_commit(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            names = [
                name for name, _, _ in FAST.build_plan(
                    root, 'commit', ['crates/ubaa_flutter_bridge/src/api/client.rs'], None,
                )
            ]
            self.assertIn('contract-version-check', names)
            self.assertIn('bridge-contract', names)

    def test_cli_contract_inputs_get_local_shape_check(self):
        for path in ('docs/contracts/cli-json.schema.json',
                     'crates/ubaa_command/src/io/schema.rs',
                     'scripts/check/structure/baseline/P3-cli.json'):
            with self.subTest(path=path), tempfile.TemporaryDirectory() as tmp:
                steps = FAST.build_plan(Path(tmp), 'push', [path], 'origin/dev')
                envs = {name: env for name, _, env in steps}
                self.assertIn('contract-version-check', envs)
                self.assertEqual(envs['cli-contract'], {'UBAA_STRUCTURE_BASE': 'origin/dev'})

    def test_host_app_tests_reach_test_constructor_guard(self):
        for directory in ('test', 'test_ux', 'integration_test'):
            with self.subTest(directory=directory), tempfile.TemporaryDirectory() as tmp:
                path = f'apps/ubaa_flutter/{directory}/case_test.dart'
                steps = FAST.build_plan(Path(tmp), 'commit', [path], None)
                self.assertIn('dart-guard', [name for name, _, _ in steps])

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
