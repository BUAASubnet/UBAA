"""用假 SDK 验证已锁定 Flutter 工具链的实际入口。"""

import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch


ROOT = Path(__file__).resolve().parents[3]
if __name__ == '__main__':
    sys.path.insert(0, str(ROOT))
from scripts.tests.git_fixture import init_git_fixture

CHECKER = ROOT / 'scripts/check/flutter-toolchains.sh'
VERSIONS = dict(line.split('=', 1) for line in (ROOT / 'scripts/tools/versions.env').read_text().splitlines()
                if line.startswith(('FLUTTER_', 'OHOS_FLUTTER_')))


class FlutterToolchainsTest(unittest.TestCase):
    def setUp(self):
        self.root = Path(self.enterContext(tempfile.TemporaryDirectory()))
        (self.root / 'bin').mkdir()
        self.executable('git', r'''#!/bin/bash
if [[ "$*" == 'rev-parse --local-env-vars' ]]; then exit 0; fi
[[ "$#" == 4 && "$1" == -C && "$2" == "$FAKE_SDK" && "$3 $4" == 'rev-parse HEAD' ]] || exit 97
printf '%s\n' "$FAKE_COMMIT"
''')
        self.executable('bin/flutter', '#!/bin/bash\ntouch "$FAKE_SDK/started"\nexit 98\n')

    def executable(self, relative, text):
        target = self.root / relative
        target.write_text(text)
        target.chmod(0o700)

    def run_checker(self, mode='official', *, commit=None, configured=True, extra_env=None):
        prefix = 'OHOS_FLUTTER' if mode == 'ohos' else 'FLUTTER'
        locked = VERSIONS[f'{prefix}_COMMIT']
        sdk = str(self.root) if configured else ''
        env = {'PATH': f'{self.root}{os.pathsep}{os.environ["PATH"]}',
               'UBAA_FLUTTER_HOME': sdk, 'UBAA_OHOS_FLUTTER_HOME': sdk,
               'FAKE_SDK': str(self.root), 'FAKE_COMMIT': commit or locked}
        if extra_env:
            env.update(extra_env)
        return subprocess.run(['bash', str(CHECKER), mode], cwd=ROOT, text=True, capture_output=True,
                              env=env)

    def test_missing_sdk_reports_each_configuration_key(self):
        for mode, key in (('official', 'UBAA_FLUTTER_HOME'), ('ohos', 'UBAA_OHOS_FLUTTER_HOME')):
            with self.subTest(mode=mode):
                result = self.run_checker(mode, configured=False)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn(key, result.stderr)

    def test_提交匹配时不启动Flutter(self):
        for mode in ('official', 'ohos'):
            with self.subTest(mode=mode):
                result = self.run_checker(mode)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertFalse((self.root / 'started').exists())

    def test_wrong_commit_never_starts_flutter(self):
        result = self.run_checker(commit='0' * 40)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('commit 不匹配', result.stderr)
        self.assertFalse((self.root / 'started').exists())

    def test_本地官方Flutter主次版本兼容可放行而CI和OHOS仍严格锁提交(self):
        minor = '.'.join(VERSIONS['FLUTTER_VERSION'].split('.')[:2])
        (self.root / 'version').write_text(f'{minor}.99\n')
        local_ok = self.run_checker('official', commit='0' * 40)
        self.assertEqual(local_ok.returncode, 0, local_ok.stderr)
        self.assertIn('本地兼容', local_ok.stdout)
        self.assertFalse((self.root / 'started').exists())

        ci_fail = self.run_checker('official', commit='0' * 40, extra_env={'CI': 'true'})
        self.assertNotEqual(ci_fail.returncode, 0)
        self.assertIn('commit 不匹配', ci_fail.stderr)

        ohos_fail = self.run_checker('ohos', commit='0' * 40)
        self.assertNotEqual(ohos_fail.returncode, 0)
        self.assertIn('commit 不匹配', ohos_fail.stderr)


class HookSdkTest(unittest.TestCase):
    def setUp(self):
        root = Path(self.enterContext(tempfile.TemporaryDirectory())).resolve()
        self.enterContext(patch.dict(os.environ, {'PATH': os.environ['PATH'], 'HOME': str(root),
                                                 'GIT_CONFIG_NOSYSTEM': '1', 'GIT_TERMINAL_PROMPT': '0'}, clear=True))
        source, sdk = root / 'project', root / 'SDK with spaces'
        self.work = root / 'linked'
        for repo in (source, sdk):
            repo.mkdir()
            init_git_fixture(repo)
            self.git(repo, 'commit', '--allow-empty', '-qm', repo.name)
        self.git(source, 'worktree', 'add', '-q', '--detach', str(self.work))
        self.sdk_head = self.git(sdk, 'rev-parse', 'HEAD')
        self.assertNotEqual(self.git(self.work, 'rev-parse', 'HEAD'), self.sdk_head)
        for name in ('check/flutter-toolchains.sh', 'check/flutter-workspace.sh', 'bootstrap/doctor.py',
                     'lib/versions.sh', 'lib/toolchain.sh', 'lib/toolchain.py', 'lib/environment.py',
                     'lib/repo.sh', 'lib/repo.py', 'lib/packages.py'):
            path = self.work / 'scripts' / name
            path.parent.mkdir(exist_ok=True, parents=True)
            shutil.copy(ROOT / 'scripts' / name, path)
        tools = self.work / 'scripts/tools'
        tools.mkdir()
        (tools / 'versions.env').write_text(''.join(
            f'{key}={self.sdk_head if key.endswith("_COMMIT") else value}\n' for key, value in VERSIONS.items()))
        (tools / 'flutter-packages.json').write_text('{}')
        (self.work / 'pubspec.yaml').write_text('workspace:\n  - example\n')
        (self.work / 'example/lib').mkdir(parents=True)
        (self.work / 'example/pubspec.yaml').write_text('name: example\n')
        (sdk / 'bin').mkdir()
        for tool in ('flutter', 'dart'):
            program = sdk / 'bin' / tool
            program.write_text('''#!/bin/bash
set -eu
[[ $(git -C "$(dirname "$0")/.." rev-parse HEAD) == "$SDK_HEAD" ]] || exit 81
[[ -z ${GIT_DIR+x}${GIT_COMMON_DIR+x}${GIT_WORK_TREE+x}${GIT_INDEX_FILE+x} ]] || exit 82
[[ $GIT_TERMINAL_PROMPT == 0 ]] || exit 83
printf 'Flutter %s\n' "$SDK_VERSION"
''')
            program.chmod(0o700)
        self.env = dict(os.environ, UBAA_FLUTTER_HOME=str(sdk), UBAA_OHOS_FLUTTER_HOME=str(sdk),
                        GIT_DIR=self.git(self.work, 'rev-parse', '--absolute-git-dir'), SDK_HEAD=self.sdk_head,
                        SDK_VERSION=VERSIONS['FLUTTER_VERSION'])

    @staticmethod
    def git(root, *args):
        return subprocess.check_output(['git', '-C', str(root), *args], text=True).strip()

    def test_hook_uses_sdk_checkout_for_version_and_analysis(self):
        for mode in ('official', 'ohos', 'analyze'):
            with self.subTest(mode=mode):
                command = 'flutter-workspace.sh' if mode == 'analyze' else 'flutter-toolchains.sh'
                env = self.env.copy()
                if mode == 'ohos':
                    env['SDK_VERSION'] = VERSIONS['OHOS_FLUTTER_VERSION']
                result = subprocess.run(['bash', f'scripts/check/{command}', mode], cwd=self.work,
                                        env=env, text=True, capture_output=True)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertIn(self.sdk_head, result.stdout)

    def test_sdk_commands_do_not_inherit_the_project_index(self):
        env = dict(self.env, GIT_WORK_TREE=str(self.work), GIT_COMMON_DIR=str(self.work.parent / 'project/.git'),
                   GIT_INDEX_FILE=str(self.work / 'alternate-index'))
        for command in ('dart', 'flutter', 'flutter-ohos'):
            with self.subTest(command=command):
                result = subprocess.run([sys.executable, 'scripts/lib/toolchain.py', command, '--version'],
                                        cwd=self.work, env=env, text=True, capture_output=True)
                self.assertEqual(result.returncode, 0, result.stderr)

    def test_doctor_checks_the_sdk_head(self):
        result = subprocess.check_output([sys.executable, '-c',
            'from scripts.bootstrap.doctor import git_head; import os; print(git_head(os.environ["UBAA_FLUTTER_HOME"]))'],
            env=self.env, cwd=self.work, text=True)
        self.assertEqual(result.strip(), self.sdk_head)
