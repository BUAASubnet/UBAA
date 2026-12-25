#!/usr/bin/env python3
"""从 Pub 工作区清单读取包名、目录和本地依赖。"""
from pathlib import Path
import re
import sys
sys.dont_write_bytecode = True
from repo import ROOT, closure, manifest_string, workspace_members

DART_MANIFESTS = {'pubspec.yaml', 'pubspec.lock', 'analysis_options.yaml'}


def workspace_packages(root=ROOT):
    packages = {}
    for directory in workspace_members(root / 'pubspec.yaml'):
        if Path(directory).is_absolute() or '..' in Path(directory).parts:
            raise ValueError(f'workspace 成员路径无效：{directory}')
        manifest = root / directory / 'pubspec.yaml'
        name = next((manifest_string(line[5:].strip()) for line in manifest.read_text().splitlines()
                     if line.startswith('name:')), None)
        if not name or name in packages:
            raise ValueError(f'工作区包名缺失或重复：{manifest}')
        packages[name] = Path(directory).as_posix()
    return packages


def local_paths(directory, include_dev):
    section = ''
    for line in (directory / 'pubspec.yaml').read_text().splitlines():
        if not line.strip() or line.lstrip().startswith('#'):
            continue
        if not line[0].isspace():
            section = line.partition(':')[0]
        if section not in {'dependencies', 'dependency_overrides'} and not (include_dev and section == 'dev_dependencies'):
            continue
        if re.match(r'^  path:', line):
            continue
        match = re.fullmatch(r'    path:\s*(.+)', line) or re.fullmatch(r'  \w+:\s*\{\s*path:\s*([^}]+)\}\s*(?:#.*)?', line)
        if match:
            yield (directory / manifest_string(match[1])).resolve()
        elif re.search(r'\bpath\s*:', line):
            raise ValueError(f'无法解析本地依赖：{directory}')


def related_packages(root, members, seeds, *, consumers=True):
    owners = {(root / folder).resolve(): name for name, folder in members.items()}
    try:
        graph = {name: {owners[target] for target in local_paths(directory, consumers)} for directory, name in owners.items()}
    except (OSError, ValueError, KeyError):
        return set(members)
    return closure(graph, seeds, reverse=consumers)


if __name__ == '__main__':
    packages = workspace_packages()
    try:
        for name in sys.argv[1:] or packages:
            print(packages[name])
    except KeyError:
        raise SystemExit('未登记的官方 Flutter 包') from None
