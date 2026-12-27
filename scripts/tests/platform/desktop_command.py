#!/usr/bin/env python3
"""在原生 runner 上验证独立命令、App 分流、标准流与退出码，不打开账号。"""
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile


def check(arguments, *, environment=None, status=0, stdin=None, cwd=None):
    result = subprocess.run(arguments, env=environment, cwd=cwd, capture_output=True,
                            text=True, encoding='utf-8', timeout=60, input=stdin)
    if result.returncode != status:
        raise RuntimeError(f'命令退出码应为 {status}，实际为 {result.returncode}')
    if status == 0 and 'ubaa-cli' not in result.stdout.lower():
        raise RuntimeError('命令帮助未写入标准输出')
    if '--json' in arguments:
        value = json.loads(result.stdout)
        if result.stderr or value['ok'] or value['error']['code'] != 'invalid_input':
            raise RuntimeError('命令输入错误未按 JSON 合同交付')
    return result.stdout


def main():
    platform, directory = sys.argv[1:]
    artifact = Path(directory).resolve()
    folder = artifact / 'Contents/MacOS' if platform == 'macos' else artifact
    suffix = '.exe' if platform == 'windows' else ''
    binary = folder / ('ubaa-cli' + suffix)
    app = folder / ('UBAA' + suffix)
    environment = os.environ.copy()
    if platform == 'linux':
        for key in ('DISPLAY', 'WAYLAND_DISPLAY', 'LD_LIBRARY_PATH'):
            environment.pop(key, None)
    help_text = check([str(binary), '--help'], environment=environment)
    for command in ([str(binary)], [str(app), '--command']):
        if check([*command, '--help'], environment=environment) != help_text:
            raise RuntimeError('App 分流后的命令帮助不一致')
        check([*command, '--ubaa-invalid-option'], environment=environment, status=2)
        # 空用户名在输入准备阶段被拒绝，不打开材料或发出认证请求。
        check([*command, '--json', 'auth', 'login', '--username-stdin', '--password-stdin'],
              environment=environment, status=2, stdin='\n\n')

    # 从独立目录运行，确保 SSH 等终端场景无需同包 GUI、Dart 资源和 Bridge。
    with tempfile.TemporaryDirectory(prefix='ubaa cli ') as tmp:
        isolated = Path(tmp) / binary.name
        shutil.copy2(binary, isolated)
        if check([str(isolated)], environment=environment, cwd=tmp) != help_text:
            raise RuntimeError('独立命令无参数时应显示同一份帮助')
        if platform == 'macos':
            isolated.unlink()
            isolated.symlink_to(app)
            check([str(isolated), '--help'], environment=environment)
    if platform == 'windows':
        environment['PATH'] = str(artifact) + os.pathsep + environment['PATH']
        check(['cmd', '/d', '/c', 'ubaa-cli --help'], environment=environment)
        check(['pwsh', '-NoProfile', '-NonInteractive', '-Command',
               'ubaa-cli --help; exit $LASTEXITCODE'], environment=environment)
    print(f'{platform}：独立命令、App 分流、标准流与退出码通过')


if __name__ == '__main__':
    sys.stdout.reconfigure(encoding='utf-8')
    sys.stderr.reconfigure(encoding='utf-8')
    main()
