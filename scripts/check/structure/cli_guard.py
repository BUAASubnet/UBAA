#!/usr/bin/env python3
"""检查独立命令入口及其与 Flutter Bridge 之间的工作区生产依赖。"""
from pathlib import Path
import sys

sys.dont_write_bytecode = True
sys.path.insert(0, str(Path(__file__).resolve().parents[2] / 'lib'))
from repo import ROOT
from rust_workspace import members


def check(packages):
    if not any(target['kind'] == ['bin'] and target['name'] == 'ubaa-cli'
               for target in packages['ubaa-cli']['targets']):
        raise ValueError('缺少独立二进制入口 ubaa-cli')
    for host, forbidden in (
        ('ubaa-cli', {'ubaa_flutter_bridge', 'flutter_rust_bridge', 'ubaa-ai'}),
        ('ubaa_flutter_bridge', {'ubaa-command', 'ubaa-cli'}),
    ):
        seen, pending = set(), [host]
        while pending:
            name = pending.pop()
            if name in seen:
                continue
            seen.add(name)
            for dependency in packages[name]['dependencies']:
                if dependency.get('kind') == 'dev':
                    continue
                child = dependency['name']
                if child in forbidden or (host == 'ubaa-cli' and child.startswith('rig-')):
                    raise ValueError(f'{host} 经 {name} 引入了 {child}')
                if child in packages:
                    pending.append(child)


if __name__ == '__main__':
    try:
        check(members(ROOT))
    except (KeyError, ValueError) as error:
        raise SystemExit(str(error)) from error
