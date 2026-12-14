"""离线：python3 apps/ubaa_flutter/test_ux/assistant/run.py；真实模型仅在本机显式传 --live。"""
import argparse
import json
import os
import secrets
from pathlib import Path
from contextlib import contextmanager
import subprocess
import sys
import tempfile

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[3]
LOCAL = ROOT / '.ubaa_local' / 'scenarios'


def live_config(enabled):
    if not enabled:
        return None
    if os.environ.get('CI') or os.environ.get('GITHUB_ACTIONS'):
        raise SystemExit('CI 禁止真实模型')
    if configured := os.environ.get('UBAA_SCENARIO_ROOT'):
        root = Path(configured).resolve(strict=True)
    else:
        common = subprocess.check_output(['git', 'rev-parse', '--path-format=absolute', '--git-common-dir'],
                                         cwd=ROOT, text=True).strip()
        root = Path(common).parent
    sys.path.insert(0, str(root))
    sys.dont_write_bytecode = True
    from scripts.lib.environment import read_values
    keys = {'UBAA_AI_API_URL', 'UBAA_AI_API_MODEL', 'UBAA_AI_API_KEY'}
    path = root / '.env'
    if path.stat().st_mode & 0o777 != 0o600:
        raise SystemExit('模型配置文件须为 0600')
    values = read_values(path, keys=keys)
    if not all(values.get(k) for k in keys):
        raise SystemExit('模型配置不完整')
    return values


@contextmanager
def model_relay(live=False, *, folder=None, port=0, on_recipient=None):
    """调试应用与场景共用；外部 HTTPS 连接和真实配置只交给隔离子进程。"""
    LOCAL.mkdir(parents=True, mode=0o700, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=LOCAL) as temp:
        path = folder or Path(temp)
        token = secrets.token_hex(24)
        config = live_config(live)
        if config and on_recipient is not None:
            selected = on_recipient(config['UBAA_AI_API_URL'], config['UBAA_AI_API_MODEL'])
            if selected is not None:
                port = selected
        with subprocess.Popen([sys.executable, '-B', str(HERE / 'model.py'), str(path), str(port)],
                              env={k: v for k, v in os.environ.items() if not k.startswith('UBAA_')},
                              stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                              text=True) as probe:
            try:
                probe.stdin.write(json.dumps([config, token]) + '\n')
                probe.stdin.close()
                port = int(probe.stdout.readline())
                yield dict(baseUrl=f'http://127.0.0.1:{port}', model='demo', apiKey=token)
            finally:
                probe.terminate()


def run(env, live, folder):
    entries = ['holdout'] if live else ['scenarios']
    env['UBAA_SCENARIO_METRICS'] = str(folder)
    sdk = os.environ.get('UBAA_FLUTTER_HOME')
    flutter = str(Path(sdk) / 'bin/flutter') if sdk else 'flutter'
    cmd = [flutter, 'test', '--no-pub', '--dart-define=UBAA_UX_SIM=true', '-r', 'expanded', '--concurrency=1']
    if sys.platform == 'darwin':
        cmd = ['sandbox-exec', '-p', '(version 1)(allow default)(deny network-outbound (remote ip "*:*"))'
               '(allow network-outbound (remote ip "localhost:*"))', *cmd]
    result = 0
    with model_relay(live, folder=folder) as profile:
        env.update(UBAA_SCENARIO_TOKEN=profile['apiKey'], UBAA_SCENARIO_PORT=profile['baseUrl'].split(':')[-1],
                   TMPDIR=str(folder), NO_PROXY='127.0.0.1,localhost')
        # 真实组独立启动 Flutter，避免跨组共享测试进程；中继保留连续轮号，不自动重试。
        for batch in ([[name] for name in entries] if live else [entries]):
            tests = [f'test_ux/assistant/{name}.dart' for name in batch]
            with subprocess.Popen([*cmd, *tests], cwd=HERE.parents[1], env=env, stdout=subprocess.PIPE,
                                  stderr=subprocess.STDOUT, text=True) as test:
                for line in test.stdout:
                    if not live or line.startswith('验收：'):
                        print(line, end='', flush=True)
                    elif '本轮生成未结束' in line:
                        print('验收：本轮生成未结束', flush=True)
            if live:
                print(f'验收：{batch[0]} 退出码={test.returncode}', flush=True)
            result = result or test.returncode
            if (folder / 'failed').exists():
                break
    observed = False
    if live and (folder / 'counts').is_file():
        for line in (folder / 'counts').read_text().splitlines():
            print('计量：' + line)
            observed |= json.loads(line)['live']
    if (folder / 'failed').exists():
        raise SystemExit('探针未能按契约响应，不能判定为业务失败')
    if result:
        raise SystemExit(result)
    if live and not observed:
        raise SystemExit('未观测到真实目标请求，不能作为真实验收')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument('--live', action='store_true')
    mode.add_argument('--offline-ux', action='store_true')
    args = parser.parse_args()
    if args.live and (os.environ.get('CI') or os.environ.get('GITHUB_ACTIONS')):
        parser.error('CI 禁止真实模型')
    os.umask(0o077)
    LOCAL.mkdir(parents=True, exist_ok=True)
    env = {k: v for k, v in os.environ.items() if not k.startswith('UBAA_')}
    env['CARGO_TARGET_DIR'] = str((ROOT / (env.get('CARGO_TARGET_DIR') or 'target')).resolve())
    if not args.offline_ux:
        subprocess.run(['cargo', 'build', '--locked', '--offline', '-p', 'ubaa_flutter_bridge', '--features', 'ux-sim'],
                       cwd=ROOT, env=env, check=True)
    with tempfile.TemporaryDirectory(dir=LOCAL) as tmp:
        run(env, args.live, Path(tmp))


if __name__ == '__main__':
    main()
