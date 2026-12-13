"""逐案启动正式 Flutter 测试宿主和离线脚本中继。禁止公网和自动构建。"""
import argparse
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile

from run import HERE, LOCAL, ROOT, model_relay

CASES = ('renew', 'renew-cancel', 'renew-revoke', 'renew-vpn',
         'book', 'book-no-id', 'book-pending', 'book-cancel', 'read',
         'c1', 'c2', 'c3', 'c4', 'c5',
         'renew-reauth', 'renew-switch', 'read-stop', 'book-stop', 'file', 'renew-ui',
         'read-once-ui', 'read-always-ui', 'calendar-reauth-ui', 'renew-reauth-ui',
         'book-no-id-ui', 'book-ui', 'boya-ui', 'boya-decline-ui', 'schedule-ui', 'study-ui', 'study-pick-ui', 'notice-ui',
         'ordered-course-ui', 'ordered-unknown-ui',
         'branch-present-ui', 'branch-empty-ui', 'evaluation-ui', 'memory-ui', 'guide-ui', 'periods-ui')
NETWORK = ('(version 1)(allow default)(deny network-outbound (remote ip "*:*"))'
           '(allow network-outbound (remote ip "localhost:*"))')


def locked_flutter():
    versions = dict(line.split('=', 1) for line in (ROOT / 'scripts/tools/versions.env').read_text().splitlines()
                    if line.startswith(('FLUTTER_VERSION=', 'FLUTTER_COMMIT=')))
    home = Path(os.environ['UBAA_FLUTTER_HOME'])
    metadata = json.loads((home / 'bin/cache/flutter.version.json').read_text())
    if (not home.is_absolute() or metadata['frameworkVersion'] != versions['FLUTTER_VERSION']
            or metadata['frameworkRevision'] != versions['FLUTTER_COMMIT']):
        raise SystemExit('Flutter 与项目锁定版本不符')
    return str(home / 'bin/flutter')


def run_case(name, flutter, target, folder):
    # 中继启动时识别脚本指针。首个请求前由 Dart 按同一模拟校园日期填写脚本。
    (folder / 'script').write_text(str(folder / 'steps.json'))
    (folder / 'turn').write_text('1')
    command = ['/usr/bin/sandbox-exec', '-p', NETWORK, flutter, 'test', '--no-pub',
               '--dart-define=UBAA_UX_SIM=true', '--concurrency=1', '-r', 'expanded',
               'test_ux/assistant/task_file.dart' if name == 'file' else 'test_ux/assistant/task_offline.dart']
    env = {key: os.environ[key] for key in ('HOME', 'PATH', 'LANG', 'LC_ALL', 'PUB_CACHE', 'USER') if key in os.environ}
    relay = model_relay(live=False, folder=folder)
    with relay as local:
        env.update(CARGO_TARGET_DIR=str(target), UBAA_TASK_CASE=name, UBAA_TASK_DIR=str(folder),
                   UBAA_SCENARIO_PORT=local['baseUrl'].rsplit(':', 1)[1], UBAA_SCENARIO_TOKEN=local['apiKey'],
                   TMPDIR=str(folder), NO_PROXY='127.0.0.1,localhost', FLUTTER_SUPPRESS_ANALYTICS='true')
        result = subprocess.run(command, cwd=HERE.parents[1], env=env, check=False)
    return (result.returncode == 0 and (folder / 'script_done').is_file()
            and (folder / 'counts').is_file() and not (folder / 'failed').exists())


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--case', choices=CASES)
    args = parser.parse_args()
    if sys.platform != 'darwin' or not Path('/usr/bin/sandbox-exec').is_file():
        raise SystemExit('本机专项需要可用的回环网络沙箱')
    flutter = locked_flutter()
    target = (ROOT / (os.environ.get('CARGO_TARGET_DIR') or 'target')).resolve()
    if not (target / 'debug/libubaa_flutter_bridge.dylib').is_file():
        raise SystemExit('请先构建本轮 ux-sim 动态库')
    os.umask(0o077)
    LOCAL.mkdir(parents=True, exist_ok=True, mode=0o700)
    failures = []
    for name in ([args.case] if args.case else CASES):
        with tempfile.TemporaryDirectory(dir=LOCAL) as tmp:
            if not run_case(name, flutter, target, Path(tmp)):
                failures.append(name)
    if failures:
        raise SystemExit('未通过：' + '、'.join(failures))


if __name__ == '__main__':
    main()
