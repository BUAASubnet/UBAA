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
        self.executable('bin/flutter', r'''#!/bin/bash
set -eu
[[ "$*" == --version ]] || exit 98
printf '%s\n' 'bootstrap 诊断写入 stderr' >&2
if [[ "$FAKE_OUTPUT" == cold ]]; then
  printf '\n%s\n%s\r\n\n' 'Downloading Dart SDK' '下载诊断中的 Flutter 0.0.0'
fi
printf '%s\n' "$FAKE_BANNER"
case "$FAKE_OUTPUT" in
  fail) exit 73 ;;
  long) printf -v chunk '%4096s' x; for ((index=0; index<1024; index++)); do printf '%s\n' "$chunk"; done ;;
  later) printf 'Flutter %s\n' "$FAKE_EXPECTED_VERSION" ;;
esac
printf '后续诊断包含 Flutter %s\n' "$FAKE_EXPECTED_VERSION"
touch "$FAKE_SDK/complete"
''')

    def executable(self, relative, text):
        target = self.root / relative
        target.write_text(text)
        target.chmod(0o700)

    def run_checker(self, mode='official', *, banner=None, commit=None, output='', configured=True):
        prefix = 'OHOS_FLUTTER' if mode == 'ohos' else 'FLUTTER'
        version = VERSIONS[f'{prefix}_VERSION']
        locked = VERSIONS[f'{prefix}_COMMIT']
        sdk = str(self.root) if configured else ''
        (self.root / 'complete').unlink(missing_ok=True)
        return subprocess.run(['bash', str(CHECKER), mode], cwd=ROOT, text=True, capture_output=True,
                              env={'PATH': f'{self.root}{os.pathsep}{os.environ["PATH"]}',
                                   'UBAA_FLUTTER_HOME': sdk, 'UBAA_OHOS_FLUTTER_HOME': sdk,
                                   'FAKE_SDK': str(self.root), 'FAKE_COMMIT': commit or locked,
                                   'FAKE_EXPECTED_VERSION': version, 'FAKE_OUTPUT': output,
                                   'FAKE_BANNER': f'Flutter {version}' if banner is None else banner})

    def test_missing_sdk_reports_each_configuration_key(self):
        for mode, key in (('official', 'UBAA_FLUTTER_HOME'), ('ohos', 'UBAA_OHOS_FLUTTER_HOME')):
            with self.subTest(mode=mode):
                result = self.run_checker(mode, configured=False)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn(key, result.stderr)

    def test_full_output_and_bootstrap_progress(self):
        for mode, output in (('official', 'long'), ('ohos', 'long'), ('official', 'cold')):
            with self.subTest(mode=mode, output=output):
                result = self.run_checker(mode, output=output)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertTrue((self.root / 'complete').is_file())
                self.assertIn('bootstrap 诊断写入 stderr', result.stderr)
                self.assertEqual(len(result.stdout.splitlines()), 1, result.stdout[:200])
                self.assertIn('已锁定', result.stdout)

    def test_first_version_line_must_match_exactly(self):
        for banner, output in (('Flutter 0.0.0', 'later'), ('', ''),
                               (f'Flutter {VERSIONS["FLUTTER_VERSION"]}0', '')):
            with self.subTest(banner=banner, output=output):
                result = self.run_checker(banner=banner, output=output)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn('版本不匹配', result.stderr)

    def test_wrong_commit_never_starts_flutter(self):
        result = self.run_checker(commit='0' * 40)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('commit 不匹配', result.stderr)
        self.assertNotIn('bootstrap 诊断', result.stderr)

    def test_sdk_failure_propagates_after_a_valid_banner(self):
        self.assertEqual(self.run_checker(output='fail').returncode, 73)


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
