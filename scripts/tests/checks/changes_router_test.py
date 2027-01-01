"""工作区发现、本地验收与开发 CI 的共同约定。"""
import contextlib
import io
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / 'scripts/check/ci'))
import changes
import packages
import recipe
import rust_workspace
import source_files


class RouterTest(unittest.TestCase):
    def setUp(self):
        self.root = Path(self.enterContext(tempfile.TemporaryDirectory()))

    def write(self, path, text):
        file = self.root / path
        file.parent.mkdir(parents=True, exist_ok=True)
        file.write_text(text)

    def test_按实际包名传播到间接测试消费者(self):
        self.write('pubspec.yaml', 'workspace:\n  - one\n  - two\n  - three\n  - other\n')
        self.write('one/pubspec.yaml', 'name: base\ndependencies:\n  path: ^1.0.0\n')
        self.write('two/pubspec.yaml', 'name: mid\ndependencies:\n  base:\n    path: "../one" # 本地\n')
        self.write('three/pubspec.yaml', 'name: end\ndev_dependencies:\n  mid:\n    path: ../two\n')
        self.write('other/pubspec.yaml', 'name: other\n')
        members = packages.workspace_packages(self.root)
        self.assertEqual(members['base'], 'one')
        self.assertEqual(packages.related_packages(self.root, members, {'base'}), {'base', 'mid', 'end'})
        self.assertEqual(packages.related_packages(self.root, members, {'end'}, consumers=False), {'end'})

    def test_Cargo从清单识别继承依赖和非标准路径(self):
        self.write('Cargo.toml', '[workspace]\nmembers=["lib", "bin"]\n'
                   '[workspace.dependencies]\nbase={path="lib"}\n')
        self.write('lib/Cargo.toml', '[package]\nname="base"\n')
        self.write('bin/Cargo.toml', '[package]\nname="app"\n[dependencies]\nbase.workspace=true\next={path="../ext"}\n')
        members = rust_workspace.members(self.root)
        self.assertEqual(rust_workspace.affected(members, {'base'}), ['app', 'base'])

    def test_本地选择只覆盖对应平台并保留删除检查(self):
        commands = changes.local_plan(['apps/ubaa_flutter/ios/Runner/AppDelegate.swift'], 'commit', True)['命令']
        self.assertIn(['just', 'docs-link-check'], commands)
        self.assertNotIn(['just', 'check-risk'], commands)
        self.assertEqual([command for command in commands if 'integration-test' in command],
                         [['just', 'integration-test', 'suite=ci', 'platform=ios']])
        self.assertEqual(changes.local_plan(['unknown/file.xyz'], 'commit')['级别'], 'full')

    @patch.object(sys, 'platform', 'darwin')
    def test_账号存储和原生通知授权触发材料检查(self):
        material = ['just', 'integration-test', 'suite=platform/credentials/material_test.dart', 'platform=macos']
        for name in ('secure_storage', 'account_secret_box', 'local_account_store', 'storage_cutover', 'device_preferences'):
            with self.subTest(name=name):
                self.assertIn(material, changes.native_checks([f'packages/ubaa_app/lib/src/platform/{name}.dart']))
        for platform, source in (('android', 'app/src/main/kotlin/notifications/NotificationGrantStore.kt'),
                                 ('ios', 'Runner/NotificationGrantStore.swift')):
            with self.subTest(platform=platform):
                commands = changes.native_checks([f'apps/ubaa_flutter/{platform}/{source}'])
                self.assertIn(material, commands)
                self.assertIn(['just', 'integration-test', 'suite=ci', f'platform={platform}'], commands)
        ohos = 'apps/ubaa_ohos/ohos/entry/src/main/ets/notifications/NotificationGrantStore.ets'
        self.assertEqual(changes.build_targets([ohos]), ['ohos'])
        self.assertEqual(changes.native_checks([ohos]), [])

    def test_测试依赖不进入生产构建(self):
        for path in ('crates/ubaa_test_support/src/lib.rs', 'packages/ubaa_test_support/lib/example.dart'):
            self.assertEqual(changes.build_targets([path]), [])

    def test_基线和工作区保留移动前后路径(self):
        outputs = [b'new file\0', b'abc\n', b'M\0unstaged\0', b'D\0old\0A\0moved\0', b'M\0committed\0']
        with patch.object(source_files, 'git', side_effect=outputs) as git:
            paths, removed = source_files.changed_files(self.root, base='dev')
        self.assertTrue(removed)
        self.assertEqual(paths, ['committed', 'moved', 'new file', 'old', 'unstaged'])
        self.assertIn('--cached', git.call_args_list[-2].args)
        self.assertIn('--no-renames', git.call_args.args)
        self.assertIn('abc...HEAD', git.call_args.args)

    def test_执行失败立即退出(self):
        with patch.object(sys, 'argv', ['changes.py', 'plan', '--run']), \
                patch.object(changes, 'changed_files', return_value=(['README.md'], False)), \
                patch.object(subprocess, 'run', side_effect=subprocess.CalledProcessError(1, 'just')) as run, \
                contextlib.redirect_stdout(io.StringIO()), self.assertRaises(subprocess.CalledProcessError):
            changes.main()
        run.assert_called_once_with(['just', 'check-sensitive'], cwd=ROOT, check=True)

    def test_本地专项与开发CI使用相同输入(self):
        paths = ['docs/contracts/merged.md', 'scripts/live/verify.sh', 'crates/ubaa_flutter_bridge/src/api/new.rs']
        selected = changes.select(paths)
        self.assertTrue(selected['worker'] and selected['codegen'] and selected['rust'])
        commands = changes.local_plan(paths, 'commit')['命令']
        for command in (['just', 'script-check', 'scoped'], ['just', 'app-service-check'], ['just', 'docs-link-check']):
            self.assertIn(command, commands)
        self.assertEqual(sum('flutter-codegen-check' in command for command in commands), 1)

    def test_无基线时开发CI输出完整且可解析(self):
        output = self.root / 'output'
        with patch.dict(os.environ, BASE_SHA='0' * 40, GITHUB_OUTPUT=str(output)), patch.object(sys, 'argv', ['changes.py']):
            changes.main()
        values = {key: json.loads(value) for key, value in (line.split('=', 1) for line in output.read_text().splitlines())}
        self.assertEqual(set(values), {'rust', 'flutter', 'flutter_packages', 'worker', 'build_targets', 'codegen', 'cargokit'})
        self.assertEqual(values, changes.select(None))

    def test_recipe只在执行模式运行命令(self):
        for name in ('check-plan', 'check-changed'):
            with patch.object(sys, 'argv', ['recipe.py', name, 'mode=full', 'base=HEAD']), \
                    patch.object(recipe, 'load_environment', return_value={}), patch.object(recipe, 'hand_off') as handoff:
                recipe.main()
            argv = handoff.call_args.args[0][1:]
            self.assertEqual(argv[:2], ['scripts/check/ci/changes.py', 'plan'])
            output = io.StringIO()
            with patch.object(sys, 'argv', argv), patch.object(changes, 'changed_files', return_value=([], False)) as diff, \
                    patch.object(subprocess, 'run') as run, contextlib.redirect_stdout(output):
                changes.main()
            diff.assert_called_once_with(ROOT, base='HEAD')
            plan = json.loads(output.getvalue())
            self.assertEqual(plan['级别'], 'full')
            self.assertIn(['just', 'check-strict'], plan['命令'])
            self.assertEqual([call.args[0] for call in run.call_args_list], plan['命令'] if name == 'check-changed' else [])
