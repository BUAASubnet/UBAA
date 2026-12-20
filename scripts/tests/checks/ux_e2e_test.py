"""真实 FFI 测试必须同时使用本轮构建的回环 Bridge 和独立命令。"""
import json
import os
from pathlib import Path
import runpy
import subprocess
import tempfile
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[3]


class UxCommandTest(unittest.TestCase):
    def setUp(self):
        self.calls = []
        folder = self.enterContext(tempfile.TemporaryDirectory())
        self.worker = Path(folder).resolve() / 'Rust worker'
        self.worker.touch()
        self.enterContext(patch.dict(os.environ, {'CI': 'true', 'UBAA_TELEMETRY': '0',
                                                 'UBAA_AI_API_KEY': 'synthetic',
                                                 'UBAA_UX_COMMAND_WORKER': 'ubaa-cli',
                                                 'CARGO_TARGET_DIR': 'target/ux sample'}, clear=True))
        self.enterContext(patch.object(subprocess, 'run', side_effect=self.run_step))

    def run_step(self, args, *, cwd, env, check, **kwargs):
        self.assertTrue(check)
        self.calls.append((args, cwd, env.copy()))
        message = {'reason': 'compiler-artifact', 'target': {'name': 'account_command_worker', 'kind': ['example']},
                   'executable': str(self.worker)}
        return subprocess.CompletedProcess(args, 0, json.dumps(message), '')

    def test_本轮示例程序只传给体验测试(self):
        recipe = (ROOT / 'justfile').read_text().split('\nux-e2e:\n')[1].split('\n\n')[0]
        self.assertIn('python3 scripts/tests/ux_e2e.py', recipe)
        runpy.run_path(str(ROOT / 'scripts/tests/ux_e2e.py'), run_name='__main__')
        bridge, worker, flutter, scenarios = self.calls
        self.assertEqual(scenarios[0][1:], ['apps/ubaa_flutter/test_ux/assistant/run.py', '--offline-ux'])
        self.assertEqual(scenarios[1], ROOT)
        self.assertEqual(scenarios[2]['CI'], 'true')
        for _, _, env in self.calls:
            self.assertNotIn('UBAA_AI_API_KEY', env)
        self.assertEqual(bridge[0], ['cargo', 'build', '--locked', '-p', 'ubaa_flutter_bridge', '--features', 'ux-sim'])
        self.assertEqual(worker[0][:5], ['cargo', 'build', '--locked', '-p', 'ubaa-cli'])
        self.assertEqual(worker[0][worker[0].index('--example') + 1], 'account_command_worker')
        self.assertEqual(worker[0][worker[0].index('--features') + 1], 'ux-sim')
        self.assertIn('--message-format=json-render-diagnostics', worker[0])
        self.assertEqual(flutter[0], ['just', 'flutter', 'test', '--no-pub', 'test_ux/',
                                      'test/ux/all_screens_ux_invariants_test.dart'])
        self.assertEqual(flutter[1], ROOT / 'apps/ubaa_flutter')
        self.assertEqual(flutter[2]['UBAA_UX_COMMAND_WORKER'], str(self.worker))
        self.assertEqual(flutter[2]['CARGO_TARGET_DIR'], str(ROOT / 'target/ux sample'))
        for key in ('CI', 'UBAA_TELEMETRY'):
            self.assertNotIn(key, flutter[2])
        for step in (bridge, worker):
            self.assertNotIn('UBAA_UX_COMMAND_WORKER', step[2])

    def test_示例缺失不回退生产命令(self):
        self.worker.unlink()
        with self.assertRaisesRegex(SystemExit, '回环命令'):
            runpy.run_path(str(ROOT / 'scripts/tests/ux_e2e.py'), run_name='__main__')
        self.assertEqual(len(self.calls), 2)

    def test_既有体验测试失败后仍执行离线场景(self):
        def fail_flutter(args, **kwargs):
            result = self.run_step(args, **kwargs)
            if args[0] == 'just':
                raise subprocess.CalledProcessError(1, args)
            return result

        subprocess.run.side_effect = fail_flutter
        with self.assertRaises(subprocess.CalledProcessError):
            runpy.run_path(str(ROOT / 'scripts/tests/ux_e2e.py'), run_name='__main__')
        self.assertEqual(self.calls[-1][0][-1], '--offline-ux')

    def test_离线场景不读模型配置且CI拒绝真实模式(self):
        entry = runpy.run_path(str(ROOT / 'apps/ubaa_flutter/test_ux/assistant/run.py'))
        with patch.object(Path, 'read_text', side_effect=AssertionError('禁止读取配置')):
            self.assertIsNone(entry['live_config'](False))
            with self.assertRaisesRegex(SystemExit, 'CI 禁止真实模型'):
                entry['live_config'](True)

    def test_模型只使用本轮声明的工具并根据上下文读取作业详情(self):
        choose = runpy.run_path(str(ROOT / 'apps/ubaa_flutter/test_ux/assistant/model.py'))['choose']
        request = {'role': 'user', 'content': '查实验作业 2026-12-15 到 2026-12-20'}
        names = {'get_schedule', 'get_item_detail'}
        self.assertIsNone(choose([request], set()))
        self.assertEqual(choose([request], names)[0], 'get_schedule')
        result = {
            'role': 'tool',
            'content': '{"data":{"items":[{"ref":"assignment_7","source":"spoc","title":"矩阵练习"}]}}',
        }
        self.assertEqual(choose([request, result], names), ('get_item_detail', {'target_ref': 'assignment_7'}))
