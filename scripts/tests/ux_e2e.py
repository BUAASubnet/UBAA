#!/usr/bin/env python3
"""分别构建回环 Bridge 与测试命令，再运行完整体验和视觉测试。"""
import json
import os
from pathlib import Path
import subprocess

ROOT = Path(__file__).resolve().parents[2]
WORKER = 'account_command_worker'


def build_command(env, *, production=False):
    name, kind = ('ubaa-cli', 'bin') if production else (WORKER, 'example')
    target = ['--bin', name] if production else ['--example', name, '--features', 'ux-sim']
    build = subprocess.run(['cargo', 'build', '--locked', '-p', 'ubaa-cli', *target, '--message-format=json-render-diagnostics'],
                           env=env, cwd=ROOT, check=True, stdout=subprocess.PIPE, encoding='utf-8')
    # 只使用本次 Cargo 返回的程序，不能回退到 PATH 或桌面生产入口。
    workers = [Path(event['executable']) for line in build.stdout.splitlines()
               if (event := json.loads(line))['reason'] == 'compiler-artifact'
               and event['target']['name'] == name and event['target']['kind'] == [kind]
               and event.get('executable')]
    if len(workers) != 1 or not workers[0].is_absolute() or not workers[0].is_file():
        raise SystemExit('未找到本次构建的 Rust 回环命令' if kind == 'example' else '未找到本次构建的正式命令')
    return str(workers[0])


def main():
    env = os.environ.copy()
    env.pop('UBAA_UX_COMMAND_WORKER', None)
    env['CARGO_TARGET_DIR'] = str((ROOT / (env.get('CARGO_TARGET_DIR') or 'target')).resolve())
    subprocess.run(['cargo', 'build', '--locked', '-p', 'ubaa_flutter_bridge', '--features', 'ux-sim'],
                   env=env, cwd=ROOT, check=True)
    env.pop('UBAA_APP_SERVICE_URL', None)
    env['UBAA_UX_COMMAND_WORKER'] = build_command(env)
    env.pop('CI', None)
    env.pop('UBAA_TELEMETRY', None)
    subprocess.run(['just', 'flutter', 'test', '--no-pub', 'test_ux/', 'test/ux/all_screens_ux_invariants_test.dart'],
                   env=env, cwd=ROOT / 'apps/ubaa_flutter', check=True)


if __name__ == '__main__':
    main()
