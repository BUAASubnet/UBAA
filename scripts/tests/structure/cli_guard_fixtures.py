"""独立命令和图形 Bridge 的生产依赖边界。"""
from pathlib import Path
import sys
import unittest

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / 'scripts/check/structure'))
import cli_guard


class CliGuardTest(unittest.TestCase):
    def setUp(self):
        self.packages = {
            'ubaa-cli': {'targets': [{'kind': ['bin'], 'name': 'ubaa-cli'}],
                         'dependencies': [{'name': 'ubaa-command'}]},
            'ubaa-command': {'dependencies': [{'name': 'ubaa-core'}]},
            'ubaa-core': {'dependencies': []},
            'ubaa_flutter_bridge': {'dependencies': [{'name': 'ubaa-core'}]},
        }

    def test_共用核心且不交叉依赖(self):
        cli_guard.check(self.packages)

    def test_命令经公共层引入FRB时失败(self):
        self.packages['ubaa-command']['dependencies'].append({'name': 'flutter_rust_bridge'})
        with self.assertRaisesRegex(ValueError, 'flutter_rust_bridge'):
            cli_guard.check(self.packages)

    def test_共享查询不能把助手或Rig带回命令入口(self):
        self.packages['ubaa-cli']['dependencies'].append({'name': 'ubaa-tools'})
        for name in ('ubaa-ai', 'rig-core', 'rig-agent'):
            with self.subTest(name=name):
                self.packages['ubaa-tools'] = {'dependencies': [{'name': name}]}
                with self.assertRaisesRegex(ValueError, name):
                    cli_guard.check(self.packages)

    def test_Bridge重新引入命令时失败(self):
        self.packages['ubaa_flutter_bridge']['dependencies'].append({'name': 'ubaa-command'})
        with self.assertRaisesRegex(ValueError, 'ubaa-command'):
            cli_guard.check(self.packages)

    def test_仅有回环示例不能替代生产入口(self):
        self.packages['ubaa-cli']['targets'] = [{'name': 'account_command_worker', 'kind': ['example']}]
        with self.assertRaisesRegex(ValueError, 'ubaa-cli'):
            cli_guard.check(self.packages)


if __name__ == '__main__':
    unittest.main()
