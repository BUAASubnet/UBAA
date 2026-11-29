"""通过独立 Git 夹具验证 Dart 棘轮的首批额度、增长及存量验收。"""
import json
from contextlib import redirect_stdout
from io import StringIO
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

REPO = Path(__file__).resolve().parents[3]
sys.path[:0] = [str(REPO / 'scripts/check/structure'), str(REPO / 'scripts/check')]

import dart_guard as gate


class DartFixtureTest(unittest.TestCase):
    source = 'packages/sample/lib/sample.dart'

    def setUp(self):
        self.root = Path(self.enterContext(tempfile.TemporaryDirectory())).resolve()
        self.git('init', '-q')
        self.write('packages/sample/pubspec.yaml', 'name: sample\nenvironment: {sdk: ^3.14.0}\n')

    def git(self, *args):
        subprocess.run(['git', '-C', str(self.root), *args], check=True)

    def write(self, relative, contents):
        path = self.root / relative
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(contents)

    def commit(self, *paths):
        self.git('add', '--', *paths)
        self.git('-c', 'user.name=Fixture', '-c', 'user.email=fixture@example.invalid',
                 '-c', 'commit.gpgSign=false', 'commit', '-qm', '比较提交')

    def check(self):
        with patch.object(gate, 'ROOT', self.root):
            gate.main()

    def test_插入分派时旧兜底只报告(self):
        contents = '''
enum Stage { first, second }
int read(Stage stage) {
  return (switch (stage) { Stage.first => 1, _ => 2 }) +
      (switch (stage) { Stage.first => 3, Stage.second => 4 });
}
'''
        self.write(self.source, contents)
        self.commit('packages/sample/pubspec.yaml', self.source)
        stock = gate.measure(self.root, gate.dart_snapshot(self.root))
        path = next(f'scripts/check/structure/baseline/{rule}.json'
                    for rule in stock if rule.startswith('C1-Dart'))
        self.write(path, json.dumps(stock[Path(path).stem]))
        self.commit(path)
        self.write(self.source, contents.replace(
            '  return (switch', '  return (switch (true) { true => 0, false => 0 }) + (switch'))
        output = StringIO()
        with redirect_stdout(output):
            self.check()
        self.assertRegex(output.getvalue(), r'C1-Dart.*read')

    def test_可空枚举显式处理空值后的兜底仍报告(self):
        for pattern in ('_?', 'Stage _'):
            with self.subTest(pattern=pattern):
                self.write(self.source, f'''
enum Stage {{ first, second }}
int read(Stage? stage) => switch (stage) {{
  null => 0,
  Stage.first => 1,
  {pattern} => 2,
}};
''')
                output = StringIO()
                with redirect_stdout(output):
                    self.check()
                self.assertRegex(output.getvalue(), r'C1-Dart.*read')

    def test_新增违例阻断且存量不变通过(self):
        parameters = [f'int p{index}' for index in range(16)]
        contents = '''
enum Stage { first, second }
sealed class State {}
final class Ready extends State {}
final class Waiting extends State {}
class AgendaView {
  AgendaView(this.kept, {int added = 0});
  final int kept;
}
class Wide {
  Wide(%s);
}
void many(%s) {}
int long() {
%s
  return 1;
}
int onStage(Stage stage) => switch (stage) { Stage.first => 0, _ => 1 };
int onState(State state) {
  switch (state) {
    case Ready(): return 0;
    default: return 1;
  }
}
int allowed(Stage stage) => switch (stage) {
  Stage.first => 0,
  // structure: open-set 此入口保留默认分派
  _ => 1,
};
int missingReason(Stage stage) => switch (stage) {
  Stage.first => 0,
  // structure: open-set
  _ => 1,
};
int external(int value) => switch (value) { 0 => 0, _ => 1 };
''' % (', '.join(parameters), ', '.join(parameters[:8]), '  // 填充行\n' * 100)
        self.write(self.source, contents)
        output = StringIO()
        with redirect_stdout(output), self.assertRaises(ValueError) as failure:
            self.check()
        message = str(failure.exception)
        for rule, symbol in [('A3', 'long'), ('B1', 'many'), ('B2', 'Wide'),
                             ('B2-params', 'AgendaView')]:
            self.assertRegex(message, rf'{rule} .*{symbol}')
        self.assertNotIn('C1-Dart', message)
        for symbol in ('onStage', 'onState', 'missingReason'):
            self.assertRegex(output.getvalue(), rf'C1-Dart.*{symbol}')
        self.assertNotRegex(output.getvalue(), r'C1-Dart.*(:allowed|:external)')

        self.commit('packages/sample/pubspec.yaml', self.source)
        stock = gate.measure(self.root, gate.dart_snapshot(self.root))
        baselines = [f'scripts/check/structure/baseline/{rule}.json' for rule in gate.LIMITS]
        for path, rule in zip(baselines, gate.LIMITS, strict=True):
            self.write(path, json.dumps(stock[rule]))
        self.check()
        self.commit(*baselines)

        self.write(self.source, contents.replace('int added = 0', 'int other = 0'))
        path = 'scripts/check/structure/baseline/B2-params.json'
        original = stock['B2-params']
        self.write(path, json.dumps({key.replace(':added', ':other'): value
                                    for key, value in original.items()}))
        with self.assertRaisesRegex(ValueError, r'B2-params .*AgendaView:other.*额度 1 > 0'):
            self.check()


if __name__ == '__main__':
    unittest.main()
