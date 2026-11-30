#!/usr/bin/env python3
"""使用纯 Dart 编译器检查 CLI 入口，覆盖传递导入和生成的绑定。"""
from pathlib import Path
import subprocess
import sys
import tempfile

sys.dont_write_bytecode = True
sys.path.insert(0, str(Path(__file__).resolve().parents[2] / 'lib'))
from repo import ROOT

ENTRY = ROOT / 'apps/ubaa_flutter/bin/ubaa.dart'
PACKAGE_CONFIG = ROOT / '.dart_tool/package_config.json'


def compile_kernel(entry=ENTRY, *, capture_output=False):
    with tempfile.TemporaryDirectory(prefix='ubaa-cli-kernel-') as directory:
        return subprocess.run(
            ['just', 'dart', 'compile', 'kernel', f'--packages={PACKAGE_CONFIG}',
             '-DUBAA_COMMAND_RELEASE=false', str(entry), '-o', str(Path(directory) / 'ubaa.dill')],
            cwd=ROOT, check=False, capture_output=capture_output, text=True,
        )


if __name__ == '__main__':
    if not ENTRY.is_file():
        raise SystemExit(f'缺少 CLI 入口：{ENTRY.relative_to(ROOT)}')
    raise SystemExit(compile_kernel().returncode)
