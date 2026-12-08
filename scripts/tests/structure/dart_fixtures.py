"""通过独立 Git 夹具验证 Dart 棘轮的首批额度、增长及存量验收。"""
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

REPO = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(REPO))
from scripts.tests.git_fixture import init_git_fixture
sys.path[:0] = [str(REPO / 'scripts/check/structure'), str(REPO / 'scripts/check')]

import dart_guard as gate


class DartFixtureTest(unittest.TestCase):
    source = 'packages/sample/lib/sample.dart'

    def setUp(self):
        self.root = Path(self.enterContext(tempfile.TemporaryDirectory())).resolve()
        init_git_fixture(self.root)
        self.write('packages/sample/pubspec.yaml', 'name: sample\nenvironment: {sdk: ^3.14.0}\n')

    def git(self, *args):
        subprocess.run(['git', '-C', str(self.root), *args], check=True)

    def write(self, relative, contents):
        path = self.root / relative
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(contents)

    def commit(self, *paths):
        self.git('add', '--', *paths)
        self.git('commit', '-qm', '比较提交')

    def check(self, reference=None):
        with patch.object(gate, 'ROOT', self.root):
            gate.main(reference)

    def prepare_parameter_baseline(self, source):
        self.write(self.source, source)
        self.commit('packages/sample/pubspec.yaml', self.source)
        measured = gate.measure(self.root, gate.dart_snapshot(self.root))
        path = 'scripts/check/structure/baseline/B2-params.json'
        self.write(path, json.dumps(measured['B2-params']))
        self.commit(path)

    def test_主壳只由测试装配直接构造(self):
        self.assert_test_harness(
            'ubaa_ui', 'src/app/shell.dart', 'UbaaMainShell', 'home_shell_harness.dart',
        )

    def test_宿主只由测试装配直接构造(self):
        self.assert_test_harness(
            'ubaa_host', 'src/ubaa_app_host.dart', 'UbaaAppHost', 'host_harness.dart',
        )

    def test_应用集成测试也必须通过宿主装配构造(self):
        manifest, source = self.write_widget(
            'ubaa_host', 'src/ubaa_app_host.dart', 'UbaaAppHost',
        )
        self.commit(manifest, source)
        case = 'apps/ubaa_flutter/integration_test/example_test.dart'
        self.write(case, """
import 'package:ubaa_host/src/ubaa_app_host.dart';
Object app() => const UbaaAppHost();
""".lstrip())
        with self.assertRaisesRegex(ValueError, rf'{case}:2.*UbaaAppHost'):
            self.check()

    def write_widget(self, package, library, widget):
        root = f'packages/{package}'
        manifest = f'{root}/pubspec.yaml'
        source = f'{root}/lib/{library}'
        self.write(manifest, f'name: {package}\nenvironment: {{sdk: ^3.14.0}}\n')
        self.write(source, f'class {widget} {{ const {widget}(); }}')
        return manifest, source

    def assert_test_harness(self, package, library, widget, harness):
        manifest, source = self.write_widget(package, library, widget)
        support = f'packages/{package}/test/support/{harness}'
        scenario = f'packages/{package}/test/shell_test.dart'
        import_line = f"import 'package:{package}/{library}'"
        self.write(support, f'{import_line};\nObject fixture() => {widget}();')
        self.write(scenario, f'''
{import_line} as ui;
Type widgetType() => ui.{widget};
String example() => '{widget}()';
''')
        self.commit(manifest, source, support, scenario)
        self.check()
        self.write(scenario, f'{import_line} as ui;\nObject widget() => const ui.{widget}();')
        with self.assertRaisesRegex(ValueError, rf'{scenario}:2.*{widget}'):
            self.check()

    def test_无关库的同名构造通过(self):
        self.write_widget('ubaa_ui', 'src/app/shell.dart', 'UbaaMainShell')
        self.write_widget('ubaa_host', 'src/ubaa_app_host.dart', 'UbaaAppHost')
        self.write('packages/ubaa_host/lib/other.dart', 'class UbaaAppHost {}')
        self.write('packages/ubaa_ui/test/local_shell_test.dart', '''\
class UbaaMainShell {}
Object create() => UbaaMainShell();
Object Function() factory() => UbaaMainShell.new;
''')
        self.write('packages/ubaa_host/test/other_host_test.dart', '''\
import 'package:ubaa_host/other.dart';
Object create() => UbaaAppHost();
Object Function() factory() => UbaaAppHost.new;
''')
        self.check()

    def test_跨文件类型别名构造失败(self):
        self.write_widget('ubaa_host', 'src/ubaa_app_host.dart', 'UbaaAppHost')
        self.write('packages/ubaa_host/test/support/alias.dart', '''\
import 'package:ubaa_host/src/ubaa_app_host.dart';
typedef Host = UbaaAppHost;
''')
        scenario = 'packages/ubaa_host/test/alias_test.dart'
        self.write(scenario, "import 'support/alias.dart';\nObject create() => Host();")
        with self.assertRaisesRegex(ValueError, rf'{scenario}:2.*UbaaAppHost'):
            self.check()

    def test_生产构造器引用失败(self):
        self.write_widget('ubaa_host', 'src/ubaa_app_host.dart', 'UbaaAppHost')
        scenario = 'packages/ubaa_host/test/factory_test.dart'
        self.write(scenario, '''\
import 'package:ubaa_host/src/ubaa_app_host.dart';
Object create() => (UbaaAppHost.new)();
Object useFactory(Object Function() factory) => factory();
Object createViaFactory() => useFactory(UbaaAppHost.new);
''')
        with self.assertRaises(ValueError) as failure:
            self.check()
        self.assertEqual(str(failure.exception).splitlines(), [
            f'{scenario}:{line}：请通过测试装配构造 UbaaAppHost' for line in (2, 4)
        ])

    def test_暂存区恢复旧基线构造失败(self):
        manifest, source = self.write_widget('ubaa_host', 'src/ubaa_app_host.dart', 'UbaaAppHost')
        scenario = 'packages/ubaa_host/test/host_test.dart'
        support = 'packages/ubaa_host/test/support/host_harness.dart'
        direct = "import 'package:ubaa_host/src/ubaa_app_host.dart';\nObject create() => UbaaAppHost();"
        self.write(support, direct)
        self.write(scenario, direct)
        self.commit(manifest, source, scenario, support)

        self.write(scenario, "import 'support/host_harness.dart' as harness;\nObject create() => harness.create();")
        self.check()
        self.commit(scenario)
        self.git('restore', '--staged', '--source=HEAD^', '--', scenario)
        with self.assertRaisesRegex(ValueError, rf'index {scenario}:2.*UbaaAppHost'):
            self.check('HEAD^')

    def test_插入分派调整顺序和重命名无关变量均通过(self):
        first = 'switch (left) { Stage.first => 1, _ => 2 }'
        second = 'switch (right) { Stage.first => 1, Stage.second => 2 }'
        contents = f"""
enum Stage {{ first, second }}
int read(Stage left, Stage right) {{
  const offset = 1;
  return ({first}) + ({second}) + offset;
}}
"""
        self.write(self.source, contents)
        self.commit('packages/sample/pubspec.yaml', self.source)
        self.check()
        for updated in (
            contents.replace('  return (', '  return (switch (true) { true => 0, false => 0 }) + ('),
            contents.replace(f'({first}) + ({second})', f'({second}) + ({first})'),
            contents.replace('offset', 'other'),
        ):
            with self.subTest(updated=updated):
                self.write(self.source, updated)
                self.check()

    def test_新增默认与通配分支只报净增(self):
        contents = """
enum Stage { first, second }
sealed class State {}
final class Ready extends State {}
final class Waiting extends State {}
int existing(Stage stage) => switch (stage) { Stage.first => 1, _ => 2 };
int visit(Stage stage) => switch (stage) { Stage.first => 1, Stage.second => 2 };
int read(State state) {
  switch (state) {
    case Ready(): return 1;
    case Waiting(): return 2;
  }
}
"""
        self.write(self.source, contents)
        self.commit('packages/sample/pubspec.yaml', self.source)
        for old, new, declaration in (
            ('Stage.second => 2', '_ => 2', 'visit'),
            ('case Waiting():', 'default:', 'read'),
        ):
            with self.subTest(declaration=declaration):
                self.write(self.source, contents.replace(old, new))
                with self.assertRaisesRegex(ValueError, rf'C1-Dart.*{declaration}.*1 > 0') as failure:
                    self.check()
                self.assertNotIn(':existing:', str(failure.exception))

    def test_不同被分派表达式及重复分派的兜底不能抵销(self):
        first = 'switch (left) { Stage.first => 1, _ => 2 }'
        contents = f"""
enum Stage {{ first, second }}
int read(Stage left, Stage right) {{
  return ({first}) +
      (switch (left) {{ Stage.first => 3, Stage.second => 4 }}) +
      (switch (right) {{ Stage.first => 1, Stage.second => 2 }});
}}
"""
        self.write(self.source, contents)
        self.commit('packages/sample/pubspec.yaml', self.source)
        for complete in ('Stage.second => 4', 'Stage.second => 2'):
            with self.subTest(complete=complete):
                updated = contents.replace(complete, complete.replace('Stage.second', '_'))
                self.write(self.source, updated.replace(first, first.replace('_', 'Stage.second')))
                with self.assertRaisesRegex(ValueError, r'C1-Dart.*read.*1 > 0'):
                    self.check()

    def test_局部变量重命名不改变分派归属(self):
        contents = """
enum Stage { first, second, third }
String read(Stage stage) {
  final label = switch (stage) {
    Stage.first => '第一项',
    Stage.second => '第二项',
    _ => '其他项',
  };
  return label;
}
"""
        self.write(self.source, contents)
        self.commit('packages/sample/pubspec.yaml', self.source)
        self.write(self.source, contents.replace('final label', 'final examLabel')
                   .replace('return label', 'return examLabel'))
        self.check()

    def test_重复分派新增显式分支保留原有兜底额度(self):
        contents = """
enum Stage { first, second, third }
int read(Stage stage) {
  return (switch (stage) {
    Stage.first => 1,
    _ => 2,
  }) + (switch (stage) {
    Stage.first => 3,
    Stage.second => 4,
    Stage.third => 5,
  });
}
"""
        self.write(self.source, contents)
        self.commit('packages/sample/pubspec.yaml', self.source)
        updated = contents.replace('    _ => 2,', '    Stage.second => 2,\n    _ => 2,')
        self.write(self.source, updated)
        self.check()
        self.write(self.source, updated.replace('Stage.third => 5', '_ => 5'))
        with self.assertRaisesRegex(ValueError, r'C1-Dart.*read.*1 > 0'):
            self.check()

    def test_可空枚举显式处理空值后的兜底仍阻断(self):
        for pattern in ('_?', 'Stage _'):
            with self.subTest(pattern=pattern):
                self.write(self.source, f"""
enum Stage {{ first, second }}
int read(Stage? stage) => switch (stage) {{
  null => 0,
  Stage.first => 1,
  {pattern} => 2,
}};
""")
                with self.assertRaisesRegex(ValueError, r'C1-Dart.*read'):
                    self.check()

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
        with self.assertRaises(ValueError) as failure:
            self.check()
        message = str(failure.exception)
        for rule, symbol in [('A3', 'long'), ('B1', 'many'), ('B2', 'Wide'),
                             ('B2-params', 'AgendaView')]:
            self.assertRegex(message, rf'{rule} .*{symbol}')
        for symbol in ('onStage', 'onState', 'missingReason'):
            self.assertRegex(message, rf'C1-Dart.*{symbol}')
        self.assertNotRegex(message, r'C1-Dart.*(:allowed|:external)')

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
        self.check()

    def test_B2参数同一构造器等量改名通过(self):
        original = '''
class UbaaMainShell {
  UbaaMainShell({int oldName = 0});
}
'''
        self.prepare_parameter_baseline(original)
        updated = original.replace('oldName', 'newName')
        self.write(self.source, updated)
        baseline = json.loads((self.root / 'scripts/check/structure/baseline/B2-params.json').read_text())
        self.write('scripts/check/structure/baseline/B2-params.json',
                   json.dumps({key.replace(':oldName', ':newName'): value for key, value in baseline.items()}))
        self.check()

    def test_B2参数只增加失败(self):
        original = '''
class UbaaMainShell {
  UbaaMainShell({int kept = 0});
}
'''
        self.prepare_parameter_baseline(original)
        self.write(self.source, original.replace('kept = 0', 'kept = 0, int added = 0'))
        with self.assertRaisesRegex(ValueError, r'B2-params .*UbaaMainShell:added.*1 > 0'):
            self.check()

    def test_B2参数同一构造器删一加二失败(self):
        original = '''
class UbaaMainShell {
  UbaaMainShell({int oldA = 0, int oldB = 0});
}
'''
        self.prepare_parameter_baseline(original)
        updated = original.replace('oldA = 0, int oldB = 0',
                                    'newA = 0, int newB = 0, int newC = 0')
        self.write(self.source, updated)
        baseline = json.loads((self.root / 'scripts/check/structure/baseline/B2-params.json').read_text())
        renamed = {}
        for key, value in baseline.items():
            if key.endswith(':oldA'):
                renamed[key.replace(':oldA', ':newA')] = value
                renamed[key.replace(':oldA', ':newC')] = value
            else:
                renamed[key.replace(':oldB', ':newB')] = value
        self.write('scripts/check/structure/baseline/B2-params.json', json.dumps(renamed))
        with self.assertRaisesRegex(ValueError, r'B2-params .*UbaaMainShell:newC.*额度 1 > 0'):
            self.check()

    def test_B2参数跨构造器删一加一失败(self):
        original = '''
class FeatureDetailView {
  FeatureDetailView({int oldName = 0});
}
class FeatureDetailList {
  FeatureDetailList();
}
'''
        self.prepare_parameter_baseline(original)
        updated = original.replace('FeatureDetailView({int oldName = 0})', 'FeatureDetailView()')
        updated = updated.replace('FeatureDetailList();', 'FeatureDetailList({int newName = 0});')
        self.write(self.source, updated)
        baseline = json.loads((self.root / 'scripts/check/structure/baseline/B2-params.json').read_text())
        self.write('scripts/check/structure/baseline/B2-params.json', json.dumps({
            key.replace('FeatureDetailView:oldName', 'FeatureDetailList:newName'): value
            for key, value in baseline.items()
        }))
        with self.assertRaisesRegex(ValueError, r'B2-params .*FeatureDetailList:newName.*额度 1 > 0'):
            self.check()


if __name__ == '__main__':
    unittest.main()
