"""工作区和暂存区的公开合同分别与基准提交比较。"""
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT))
from scripts.tests.git_fixture import init_git_fixture
CHECK = ROOT / 'scripts/check/structure/contract_shape.py'
sys.path.insert(0, str(CHECK.parent))
import contract_shape


class ContractShapeTest(unittest.TestCase):
    def setUp(self):
        self.root = Path(self.enterContext(tempfile.TemporaryDirectory()))
        init_git_fixture(self.root)

    def git(self, *args):
        subprocess.run(['git', '-C', str(self.root), *args], check=True)

    def write(self, relative, contents):
        path = self.root / relative
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(contents, encoding='utf-8')

    def check(self, contract, *, succeeds=True, base=''):
        result = subprocess.run(
            ['python3', str(CHECK), contract, '--root', str(self.root)],
            text=True, capture_output=True,
            env={**os.environ, 'UBAA_STRUCTURE_BASE': base},
        )
        self.assertEqual(result.returncode, 0 if succeeds else 1, result.stderr)
        return result.stderr

    def commit(self, *paths):
        self.git('add', '--', *paths)
        self.git('commit', '-qm', '登记存量合同')

    def write_cli(self, version, field, description='样例'):
        self.write('crates/ubaa_command/src/io/schema.rs',
                   f'pub const CLI_JSON_SCHEMA_VERSION: u32 = {version};\n')
        self.write('docs/contracts/cli-json.schema.json', json.dumps({
            'description': description,
            'type': 'object',
            'properties': {'value': {'type': field}, 'schemaVersion': {'const': version}},
            'required': ['value', 'schemaVersion'],
        }))

    def exercise(self, contract, write_source, paths):
        write_source(1, 'string')
        self.commit(*paths)
        self.check(contract)
        write_source(1, 'string', '变更说明')
        self.check(contract)
        write_source(1, 'integer')
        self.assertIn('工作区：合同版本必须提升', self.check(contract, succeeds=False))
        self.git('add', '--', *paths)
        write_source(2, 'integer')
        self.assertIn('暂存区：合同版本必须提升', self.check(contract, succeeds=False))
        self.git('add', '--', *paths)
        self.check(contract)

    def test_CLI字段类型变化必须升版(self):
        self.exercise('cli', self.write_cli, (
            'crates/ubaa_command/src/io/schema.rs', 'docs/contracts/cli-json.schema.json',
        ))

        schema = 'docs/contracts/cli-json.schema.json'
        self.write_cli(2, 'boolean')
        self.write(schema, json.dumps({'properties': {'value': {'const': True}}}))
        self.commit('crates/ubaa_command/src/io/schema.rs', schema)
        with self.subTest('指定基准提交允许相对旧版升版'):
            self.write_cli(2, 'integer')
            self.check('cli', base='HEAD~1')
        with self.subTest('形状不变也不能回退版本'):
            self.write_cli(1, 'boolean')
            self.write(schema, json.dumps({'properties': {'value': {'const': True}}}))
            self.assertIn('合同版本必须提升', self.check('cli', succeeds=False))
            self.git('restore', '--', 'crates/ubaa_command/src/io/schema.rs')
        with self.subTest('同版本改写为单成员枚举'):
            self.write(schema, json.dumps({'properties': {'value': {'enum': [True]}}}))
            self.check('cli')
        with self.subTest('同版本替换布尔值为数字'):
            self.write(schema, json.dumps({'properties': {'value': {'const': 1}}}))
            self.assertIn('合同版本必须提升', self.check('cli', succeeds=False))
        with self.subTest('工作区升版不能掩盖待推送的同版变更'):
            self.commit(schema)
            self.write_cli(3, 'integer')
            self.assertIn('暂存区：合同版本必须提升', self.check('cli', base='HEAD~1', succeeds=False))

    def write_bridge(self, version, field, description='样例'):
        self.write('crates/ubaa_flutter_bridge/src/api/client.rs',
                   f'pub const BRIDGE_CONTRACT_VERSION: u32 = {version};\n')
        dart_type = {'string': 'String', 'integer': 'int'}[field]
        self.write('packages/ubaa_bindings/lib/src/rust/api/sample.dart', f'''
/// {description}
enum Choice {{ first, second }}
class Example {{
  final {dart_type}? value;
  const Example({{required this.value}});
}}
Future<Example> query({{required Choice option}}) async => throw UnimplementedError();
''')

    def test_Bridge字段类型变化必须升版(self):
        self.exercise('bridge', self.write_bridge, (
            'crates/ubaa_flutter_bridge/src/api/client.rs',
            'packages/ubaa_bindings/lib/src/rust/api/sample.dart',
        ))
        path = 'packages/ubaa_bindings/lib/src/rust/api/sample.dart'
        api = contract_shape.bridge_shape({path: (self.root / path).read_bytes()})['sample.dart']
        self.assertEqual(api['enum Choice'], ['first', 'second'])
        self.assertIn('final int? value', api['class Example'])
        self.assertIn('Future<Example> query ({required Choice option})', api)


if __name__ == '__main__':
    unittest.main()
