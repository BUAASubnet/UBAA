"""用真实 Git 提交夹具校验断言收窄和提交说明。"""
from pathlib import Path
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[3]
CHECK = ROOT / 'scripts/check/structure/test_assertions.py'
DART_TEST = 'packages/sample/test/sample_test.dart'
RUST_TEST = 'crates/sample/tests/sample.rs'


class TestAssertionsTest(unittest.TestCase):
    def setUp(self):
        self.root = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.git('init', '-q')
        self.commit('比较基线', {
            DART_TEST: "test('连接成功', () {\n  expect(isReady, isTrue);\n});\n",
            RUST_TEST: '#[test]\nfn available() {\n    assert!(is_ready);\n}\n',
        })
        self.base = self.git('rev-parse', 'HEAD').strip()

    def git(self, *args):
        return subprocess.check_output(['git', '-C', str(self.root), *args], text=True)

    def commit(self, message, changes):
        for relative, contents in changes.items():
            path = self.root / relative
            if contents is None:
                path.unlink()
            else:
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_text(contents, encoding='utf-8')
        self.git('add', '--', *changes)
        self.git('-c', 'user.name=Fixture', '-c', 'user.email=fixture@example.invalid',
                 '-c', 'commit.gpgSign=false', 'commit', '-qm', message)

    def check(self, succeeds=True):
        result = subprocess.run(
            ['python3', str(CHECK), '--root', str(self.root), '--base', self.base],
            text=True, capture_output=True,
        )
        self.assertEqual(result.returncode, 0 if succeeds else 1, result.stderr)
        return result.stderr

    def test_反转时同一推送的其他说明不能代替本提交(self):
        self.check()
        self.commit('反转 Dart 匹配', {
            DART_TEST: "test('连接成功', () {\n  expect(isReady, isFalse);\n});\n",
        })
        self.commit('补夹具\n\n覆盖由哪里保留：另有重试夹具。', {'notes.md': '补充'})
        self.assertIn('断言反转', self.check(succeeds=False))
        self.assertIn(DART_TEST, self.check(succeeds=False))

    def test_多提交推送允许逐提交写明覆盖(self):
        self.commit('反转 Rust 断言\n\n覆盖由哪里保留：可用状态仍由 ready_case 检查。', {
            RUST_TEST: '#[test]\nfn available() {\n    assert!(!is_ready);\n}\n',
        })
        self.commit('增加普通说明', {'notes.md': '补充'})
        self.check()

    def test_新增跳过标记及整例删除都阻断(self):
        self.commit('跳过 Rust 夹具并删除 Dart 夹具', {
            RUST_TEST: '#[test]\n#[ignore = "待验证"]\nfn available() {\n    assert!(is_ready);\n}\n',
            DART_TEST: None,
        })
        error = self.check(succeeds=False)
        self.assertIn(f'{RUST_TEST}（新增跳过）', error)
        self.assertIn(f'{DART_TEST}（整例删除）', error)

    def test_Dart跳过和启用区别(self):
        self.commit('保持 Dart 夹具启用', {
            DART_TEST: "test('连接成功', () {\n  expect(isReady, isTrue);\n}, skip: false);\n",
        })
        self.check()
        self.commit('禁用 Dart 夹具', {
            DART_TEST: "test('连接成功', () {\n  expect(isReady, isTrue);\n}, skip: true);\n",
        })
        self.assertIn('新增跳过', self.check(succeeds=False))

    def test_只在合并提交反转的断言也需要说明(self):
        branch = self.git('branch', '--show-current').strip()
        self.git('switch', '-qc', 'side')
        self.commit('侧分支说明', {'side.md': '补充'})
        self.git('switch', '-q', branch)
        self.commit('主分支说明', {'base.md': '补充'})
        self.git('-c', 'user.name=Fixture', '-c', 'user.email=fixture@example.invalid',
                 '-c', 'commit.gpgSign=false', 'merge', '--no-ff', '--no-commit', 'side')
        self.commit('合并时反转断言', {
            DART_TEST: "test('连接成功', () {\n  expect(isReady, isFalse);\n});\n",
        })
        self.assertIn('断言反转', self.check(succeeds=False))


if __name__ == '__main__':
    unittest.main()
