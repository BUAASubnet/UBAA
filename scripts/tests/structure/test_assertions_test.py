"""用真实 Git 提交夹具校验断言收窄和提交说明。"""
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[3]
if __name__ == '__main__':
    sys.path.insert(0, str(ROOT))
from scripts.tests.git_fixture import init_git_fixture
CHECK = ROOT / 'scripts/check/structure/test_assertions.py'
DART_TEST = 'packages/sample/test/sample_test.dart'
RUST_TEST = 'crates/sample/tests/sample.rs'


class TestAssertionsTest(unittest.TestCase):
    def setUp(self):
        self.root = Path(self.enterContext(tempfile.TemporaryDirectory()))
        init_git_fixture(self.root)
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
        self.git('commit', '-qm', message)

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

    def test_历史提交可按完整提交号补记覆盖(self):
        self.commit('删除旧测试', {DART_TEST: None})
        origin = self.git('rev-parse', 'HEAD').strip()
        self.commit(f'补记覆盖\n\n覆盖由哪里保留（{origin}）：Rust available 保留连接状态断言。',
                    {'notes.md': '覆盖定位'})
        self.check()

    def test_补记其他提交不能放行未说明的删除(self):
        self.commit('删除旧测试', {DART_TEST: None})
        self.commit(f'补记覆盖\n\n覆盖由哪里保留（{self.base}）：基线已有覆盖。',
                    {'notes.md': '覆盖定位'})
        self.check(succeeds=False)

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

    def test_Dart条件跳过扩大为无条件跳过(self):
        self.commit('保留条件跳过', {
            DART_TEST: "test('连接成功', () {\n  expect(isReady, isTrue);\n}, skip: !Platform.isWindows);\n",
        })
        self.base = self.git('rev-parse', 'HEAD').strip()
        self.commit('扩大为无条件跳过', {
            DART_TEST: "test('连接成功', () {\n  expect(isReady, isTrue);\n}, skip: true);\n",
        })
        self.assertIn('新增跳过', self.check(succeeds=False))

    def test_Dart字符串原因从条件跳过扩大为无条件跳过(self):
        before = """test('解析符号链接后仍拒绝指向仓库的目录', () {
  expect(isReady, isTrue);
}, skip: Platform.isWindows ? 'Windows 创建符号链接需要额外系统权限' : false);
"""
        self.commit('登记平台条件跳过', {DART_TEST: before})
        self.base = self.git('rev-parse', 'HEAD').strip()
        self.commit('保留平台条件跳过', {
            DART_TEST: before.replace('Platform.isWindows', "'windows' == Platform.operatingSystem"),
        })
        self.check()
        self.commit('扩大为字符串无条件跳过', {
            DART_TEST: before.replace(
                "Platform.isWindows ? 'Windows 创建符号链接需要额外系统权限' : false",
                "'Windows 创建符号链接需要额外系统权限'",
            ),
        })
        self.assertIn('新增跳过', self.check(succeeds=False))

    def test_Dart条件跳过保持条件通过(self):
        before = "test('连接成功', () {\n  expect(isReady, isTrue);\n}, skip: !Platform.isWindows);\n"
        self.commit('登记条件跳过', {DART_TEST: before})
        self.base = self.git('rev-parse', 'HEAD').strip()
        self.commit('保留条件跳过', {DART_TEST: before.replace('isReady', 'ready')})
        self.check()

    def test_Dart无条件跳过保持无条件通过(self):
        before = "test('连接成功', () {\n  expect(isReady, isTrue);\n}, skip: true);\n"
        self.commit('登记无条件跳过', {DART_TEST: before})
        self.base = self.git('rev-parse', 'HEAD').strip()
        self.commit('保留无条件跳过', {DART_TEST: before.replace('isReady', 'ready')})
        self.check()

    def test_Dart启用用例新增条件跳过仍阻断(self):
        self.commit('新增条件跳过', {
            DART_TEST: "test('连接成功', () {\n  expect(isReady, isTrue);\n}, skip: !Platform.isWindows);\n",
        })
        self.assertIn('新增跳过', self.check(succeeds=False))

    def test_Dart条件跳过组扩大为无条件跳过仍阻断(self):
        before = """group('网络', () {
  test('连接成功', () {
    expect(isReady, isTrue);
  });
}, skip: !Platform.isWindows);
"""
        self.commit('登记条件跳过组', {DART_TEST: before})
        self.base = self.git('rev-parse', 'HEAD').strip()
        self.commit('保留条件跳过组', {DART_TEST: before.replace('isReady', 'ready')})
        self.check()
        self.commit('无条件跳过组', {
            DART_TEST: before.replace('isReady', 'ready').replace('!Platform.isWindows', 'true'),
        })
        self.assertIn('新增跳过', self.check(succeeds=False))

    def test_只在合并提交反转的断言也需要说明(self):
        branch = self.git('branch', '--show-current').strip()
        self.git('switch', '-qc', 'side')
        self.commit('侧分支说明', {'side.md': '补充'})
        self.git('switch', '-q', branch)
        self.commit('主分支说明', {'base.md': '补充'})
        self.git('merge', '--no-ff', '--no-commit', 'side')
        self.commit('合并时反转断言', {
            DART_TEST: "test('连接成功', () {\n  expect(isReady, isFalse);\n});\n",
        })
        self.assertIn('断言反转', self.check(succeeds=False))

    def test_同一用例的两处反转不会抵销(self):
        before = """test('换日期', () {
  expect(next, findsOneWidget);
  changeDate();
  expect(next, findsNothing);
});
"""
        self.commit('登记换日前后断言', {DART_TEST: before})
        self.base = self.git('rev-parse', 'HEAD').strip()
        after = before.replace('findsOneWidget', '待替换').replace(
            'findsNothing', 'findsOneWidget').replace('待替换', 'findsNothing')
        self.commit('互换前后断言', {DART_TEST: after})
        self.assertIn('断言反转', self.check(succeeds=False))

    def test_等价断言和另一个用例新增空结果不会配成反转(self):
        before = """test('换日期之后', () {
  expect(next, findsOneWidget);
});
test('初始状态', () {
  openForm();
});
"""
        self.commit('登记两个用例', {DART_TEST: before})
        self.base = self.git('rev-parse', 'HEAD').strip()
        self.commit('等价改写并补充空结果验证', {DART_TEST: before.replace(
            'next, findsOneWidget', 'next.evaluate().length, 1').replace(
            '  openForm();', '  openForm();\n  expect(next, findsNothing);')})
        self.check()

    def test_删掉Dart断言且留下用例仍阻断(self):
        self.commit('删掉就绪断言', {
            DART_TEST: "test('连接成功', () {\n  // expect(isReady, isTrue);\n  openForm();\n});\n",
        })
        self.assertIn(f'{DART_TEST}（断言净减少）', self.check(succeeds=False))

    def test_异步断言与其他语言实际断言被删除时各自阻断(self):
        cases = {
            DART_TEST: ("test('异步通知', () async {\n  await expectLater(event, emitsDone);\n});\n",
                        '  await expectLater(event, emitsDone);\n'),
            'scripts/tests/sample_test.py': ('def test_fixture(self):\n    self.assertEqual(count, 1)\n    pass\n',
                                             '    self.assertEqual(count, 1)\n'),
            'scripts/tests/sample_test.mjs': ('test("信号", () => {\n  assert.equal(count, 1);\n});\n',
                                              '  assert.equal(count, 1);\n'),
            'apps/sample/RunnerTests/SampleTests.swift': ('func testSignal() {\n    XCTAssertEqual(count, 1)\n}\n',
                                                          '    XCTAssertEqual(count, 1)\n'),
        }
        self.commit('登记各语言断言', {path: source for path, (source, _) in cases.items()})
        self.base = self.git('rev-parse', 'HEAD').strip()
        self.commit('删除断言，同时在其他文件添加断言', {
            **{path: source.replace(line, '') for path, (source, line) in cases.items()},
            'apps/sample/test/independent_test.dart': "test('独立功能', () { expect(value, isTrue); });\n",
        })
        error = self.check(succeeds=False)
        for path in cases:
            self.assertIn(f'{path}（断言净减少）', error)

    def test_删除包含共享断言的整文件时保留审计(self):
        path = 'packages/sample/test/matchers.dart'
        self.commit('登记共享断言', {path: 'void requireReady(bool ready) { expect(ready, isTrue); }\n'})
        self.base = self.git('rev-parse', 'HEAD').strip()
        self.commit('删除共享断言文件', {path: None})
        self.assertIn(f'{path}（断言净减少）', self.check(succeeds=False))

    def test_删掉Rust断言宏且留下用例仍阻断(self):
        before = '#[test]\nfn available() {\n    assert!(is_ready);\n    assert_eq!(count, 1);\n    assert_ne!(count, 0);\n}\n'
        self.commit('登记三种断言宏', {RUST_TEST: before})
        self.base = self.git('rev-parse', 'HEAD').strip()
        for line in before.splitlines(keepends=True)[2:5]:
            with self.subTest(line=line):
                self.commit('删掉断言宏', {RUST_TEST: before.replace(line, '')})
                self.assertIn(f'{RUST_TEST}（断言净减少）', self.check(succeeds=False))
                self.commit('恢复断言宏', {RUST_TEST: before})
                self.check()

    def test_等效改写和提取同文件辅助函数通过(self):
        self.commit('提取复用断言', {
            DART_TEST: "test('连接成功', () {\n  checkReady(isReady);\n});\n"
                       "void checkReady(bool ready) {\n  expect(\n    ready,\n    equals(true),\n  );\n}\n",
        })
        self.check()

    def test_移动完整用例且原文件保留其他用例通过(self):
        original = "test('连接成功', () {\n  expect(isReady, isTrue);\n});\n"
        moved = "test('打开表单', () {\n  expect(form, findsOneWidget);\n});\n"
        other = 'packages/sample/test/other_test.dart'
        self.commit('登记两个用例', {DART_TEST: original + moved})
        self.base = self.git('rev-parse', 'HEAD').strip()
        self.commit('移动表单用例', {DART_TEST: original, other: moved})
        self.check()

    def test_删除断言有对应提交的覆盖说明时通过(self):
        self.commit('合并就绪检查\n\n覆盖由哪里保留：连接结果测试仍检查就绪标记。', {
            DART_TEST: "test('连接成功', () {\n  openForm();\n});\n",
        })
        self.check()

    def test_测试体改名和跨文件移动保留覆盖但真正删除仍阻断(self):
        body = """test('连接成功', () {
  expect(isReady, isTrue);
});
"""
        other = 'packages/sample/test/other_test.dart'
        existing = "test('另一项检查', () { expect(items, isEmpty); });\n"
        self.commit('登记目标文件', {other: existing})
        self.base = self.git('rev-parse', 'HEAD').strip()
        self.commit('只改测试名', {DART_TEST: body.replace('连接成功', '连接已就绪')})
        self.check()
        self.commit('移到现有测试文件', {
            DART_TEST: None, other: existing + body.replace('连接成功', '连接已就绪'),
        })
        self.check()
        self.commit('删掉移入的测试', {other: existing})
        self.assertIn(f'{DART_TEST}（整例删除）', self.check(succeeds=False))

    def test_修改跳过理由不阻断(self):
        before = '#[test]\n#[ignore = "旧理由"]\nfn available() { assert!(is_ready); }\n'
        self.commit('登记已跳过的测试', {RUST_TEST: before})
        self.base = self.git('rev-parse', 'HEAD').strip()
        self.commit('解释跳过原因', {RUST_TEST: before.replace('旧理由', '新理由')})
        self.check()

    def test_Rust新增条件跳过仍阻断(self):
        self.commit('测试编译时跳过', {
            RUST_TEST: '#[test]\n#[cfg_attr(test, ignore)]\nfn available() {\n    assert!(is_ready);\n}\n',
        })
        self.assertIn(f'{RUST_TEST}（新增跳过）', self.check(succeeds=False))

    def test_Rust任意条件的忽略属性纳入审计(self):
        self.commit('按目标平台跳过测试', {
            RUST_TEST: '#[test]\n#[cfg_attr(all(unix, feature = "fixture"), allow(dead_code), ignore)]\n'
                       'fn available() {\n    assert!(is_ready);\n}\n',
        })
        self.assertIn(f'{RUST_TEST}（新增跳过）', self.check(succeeds=False))

    def test_已恢复的反转不报只追溯最后保留的反转(self):
        before = "test('连接成功', () {\n  expect(isReady, isTrue);\n});\n"
        after = before.replace('isTrue', 'isFalse')
        self.commit('暂时反转断言', {DART_TEST: after})
        temporary = self.git('rev-parse', '--short=10', 'HEAD').strip()
        self.commit('恢复断言', {DART_TEST: before})
        self.check()
        self.commit('推送保留的反转', {DART_TEST: after})
        retained = self.git('rev-parse', '--short=10', 'HEAD').strip()
        self.commit('继续修改说明', {'notes.md': '补充'})
        error = self.check(succeeds=False)
        self.assertIn(retained, error)
        self.assertNotIn(temporary, error)


if __name__ == '__main__':
    unittest.main()
