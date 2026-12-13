"""布局棘轮检查工作区和 Git index，并保留文件分类与读错保护。"""
import json
import os
from pathlib import Path
from shutil import copyfile
import subprocess
import tempfile
import unittest
from unittest.mock import patch

from scripts.tests.git_fixture import init_git_fixture

from scripts.lib import layout, source_files

ROOT = Path(__file__).resolve().parents[3]
CHECKER = ROOT / 'scripts/check/layout.sh'


class LayoutGateTest(unittest.TestCase):
    def setUp(self):
        self.root = Path(self.enterContext(tempfile.TemporaryDirectory()))
        init_git_fixture(self.root)
        for path in (CHECKER, Path(layout.__file__).resolve(), Path(source_files.__file__).resolve(),
                     ROOT / 'scripts/check/structure/ratchet.py'):
            target = self.root / path.relative_to(ROOT)
            target.parent.mkdir(parents=True, exist_ok=True)
            copyfile(path, target)

    def git(self, *args):
        subprocess.run(['git', '-C', str(self.root), *args], check=True)

    def commit_fixture(self):
        self.git('commit', '-qm', '比较提交')

    def write_source(self, relative, contents):
        path = self.root / relative
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(contents)

    def run_checker(self):
        return subprocess.run(['bash', str(self.root / 'scripts/check/layout.sh')], cwd=ROOT,
                              text=True, capture_output=True, check=False,
                              env={key: value for key, value in os.environ.items()
                                   if key != 'UBAA_STRUCTURE_BASE'})

    def write_baseline(self, allowances):
        self.write_source('scripts/check/structure/baseline/A1.json', json.dumps(allowances))

    def test_hook_git_dir_does_not_move_worktree_root_to_scripts(self):
        self.write_baseline({})
        self.git('add', '--', 'scripts/check/structure/baseline/A1.json')
        self.commit_fixture()
        # 关联工作树的提交钩子会传入绝对 GIT_DIR，但不设置 GIT_WORK_TREE。
        with patch.dict(os.environ, {'GIT_DIR': str(self.root / '.git')}):
            self.write_source('src/main.rs', '// 行\n' * 1001)
            result = self.run_checker()
            self.assertIn('src/main.rs：1001 行 > 1000', result.stderr)

    def test_new_oversize_file_fails(self):
        self.write_source('src/含 空格.rs', '// 行\n' * 1000)
        self.assertEqual(self.run_checker().returncode, 0)
        self.write_source('src/含 空格.rs', '// 行\n' * 1000 + '// 无尾换行')
        result = self.run_checker()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('src/含 空格.rs：1001 行 > 1000', result.stderr)

    def test_existing_oversize_file_cannot_grow(self):
        self.write_baseline({'file:src/source.rs': 1001})
        self.git('add', '--', 'scripts/check/structure/baseline/A1.json')
        self.commit_fixture()
        self.write_source('src/source.rs', '// 行\n' * 1002)
        result = self.run_checker()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('src/source.rs：1002 行 > 1001', result.stderr)

    def test_new_crowded_directory_fails(self):
        for number in range(17):
            self.write_source(f'crowded/source_{number}.dart', '')
        result = self.run_checker()
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_existing_oversize_passes_and_reduction_suggests_lower_allowance(self):
        self.write_baseline({'file:src/source.rs': 1002})
        self.git('add', '--', 'scripts/check/structure/baseline/A1.json')
        self.commit_fixture()
        self.write_source('src/source.rs', '// 行\n' * 1002)
        result = self.run_checker()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertNotIn('可收紧', result.stdout)
        self.write_source('src/source.rs', '// 行\n' * 1001)
        result = self.run_checker()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn('src/source.rs：1001 行（额度 1002，可收紧）', result.stdout)

    def test_first_baseline_accepts_only_reference_violations(self):
        self.write_source('src/existing.rs', '// 行\n' * 1001)
        self.git('add', '--', 'src/existing.rs')
        self.commit_fixture()
        self.write_baseline({'file:src/existing.rs': 1001})
        self.assertEqual(self.run_checker().returncode, 0)
        self.write_source('src/new.rs', '// 行\n' * 1001)
        self.write_baseline({'file:src/existing.rs': 1001, 'file:src/new.rs': 1001})
        result = self.run_checker()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('file:src/new.rs：额度 1001 > 1000', result.stderr)

    def test_candidate_cannot_raise_committed_allowance(self):
        self.write_baseline({'file:src/source.rs': 1001})
        self.git('add', '--', 'scripts/check/structure/baseline/A1.json')
        self.git('commit', '-qm', '已有额度')
        self.write_baseline({'file:src/source.rs': 1002})
        self.write_source('src/source.rs', '// 行\n' * 1002)
        result = self.run_checker()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('file:src/source.rs：额度 1002 > 1001', result.stderr)

    def test_cleared_allowances_keep_the_baseline_for_future_comparison(self):
        path = 'scripts/check/structure/baseline/A1.json'
        self.write_baseline({'file:src/source.rs': 1001})
        self.git('add', '--', path)
        self.git('commit', '-qm', '已有额度')
        (self.root / path).unlink()
        result = self.run_checker()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('清空额度时保留 baseline 文件', result.stderr)
        self.write_baseline({})
        self.assertEqual(self.run_checker().returncode, 0)

    def test_index_and_worktree_are_independent(self):
        for name, staged, worktree in [('index', 1001, 1000), ('worktree', 1000, 1001)]:
            relative = f'src/{name}.swift'
            self.write_source(relative, '// 行\n' * staged)
            self.git('add', '--', relative)
            self.write_source(relative, '// 行\n' * worktree)
        result = self.run_checker()
        self.assertNotEqual(result.returncode, 0)
        for name in ('index', 'worktree'):
            self.assertIn(f'{name} src/{name}.swift：1001 行', result.stderr)

    def test_generated_vendored_and_ignored_exclusions(self):
        header = '\n'.join(marker.decode() for marker in source_files.GENERATED_HEADERS) + '\n'
        long = '// 行\n' * 1001
        self.write_source('.gitignore', 'ignored/\n')
        self.write_source('ignored/source.rs', long)
        self.write_source('crates/ubaa_flutter_bridge/src/frb_generated.rs', header + long)
        self.write_source('packages/ubaa_bindings/lib/src/rust/frb_generated.dart', header + long)
        self.write_source('packages/ubaa_bindings/cargokit/tool/src/large.cc', long)
        self.write_source('src/.rs', header + long)
        self.write_source('packages/ubaa_bindings/lib/src/rust/manual.dart', long)
        result = self.run_checker()
        self.assertNotEqual(result.returncode, 0)
        violations = [line for line in result.stderr.splitlines() if '行 > 1000' in line]
        self.assertEqual(len(violations), 2, violations)
        self.assertIn('src/.rs', result.stderr)
        self.assertIn('manual.dart', result.stderr)

    def test_source_extensions_are_scanned(self):
        for extension in ('rs dart kt kts ets ts tsx js mjs cjs py java swift m mm c cc cpp h hpp sh').split():
            with self.subTest(extension=extension):
                self.assertTrue(layout.supported(f'src/source.{extension}', []))

    def test_source_symlink_is_rejected(self):
        self.write_source('target.txt', '')
        (self.root / 'linked.rs').symlink_to('target.txt')
        result = self.run_checker()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('源码符号链接不允许：linked.rs', result.stderr)

    def test_git_failures_keep_layout_failing(self):
        self.write_source('src/index.rs', '')
        self.git('add', '--', 'src/index.rs')
        run = subprocess.run
        for argument in ('--stage', '--others', '--batch'):
            with self.subTest(argument=argument):
                def fail_selected(command, **kwargs):
                    if argument in command:
                        return subprocess.CompletedProcess(command, 73)
                    return run(command, **kwargs)

                with patch.object(subprocess, 'run', side_effect=fail_selected):
                    with self.assertRaisesRegex(ValueError, '退出码 73'):
                        layout.main(self.root)
