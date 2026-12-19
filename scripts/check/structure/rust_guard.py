"""运行 Clippy 枚举通配专项并检查 Rust lint 抑制理由。"""
import argparse
from collections import Counter, defaultdict
import json
import os
from pathlib import Path
import subprocess
import sys
import tarfile
import tempfile

sys.dont_write_bytecode = True
sys.path[:0] = [str(Path(__file__).resolve().parents[2] / 'lib')]
from ratchet import compare_snapshots, comparison_ref
from repo import ROOT
from rust_source import Source
import rust_workspace
from source_files import classify, git, worktree_paths

RULES = ('C1-Rust', 'F1')
PEDANTIC_WILDCARD = 'clippy::match_wildcard_for_single_variants'
CLIPPY_LINTS = ('clippy::wildcard_enum_match_arm', PEDANTIC_WILDCARD)
INPUTS = ('*.rs', 'Cargo.toml', 'Cargo.lock', 'rust-toolchain.toml', '.cargo/')


def crate_name(name):
    return name.replace('-', '_')


def clippy(root, target_dir, *, strict=False):
    command = ['cargo', 'clippy', '--offline', '--locked', '--workspace', '--all-targets',
               '--all-features', '--message-format=json']
    if target_dir is not None:
        command.extend(['--target-dir', str(target_dir)])
    if strict:
        command.append('--keep-going')
    command.append('--')
    if strict:
        command.extend(['-D', 'warnings'])
    command.extend(f'--force-warn={lint}' for lint in CLIPPY_LINTS)
    pedantic_failed = False
    with subprocess.Popen(command, cwd=root, stdout=subprocess.PIPE, text=True) as process:
        for line in process.stdout:
            event = json.loads(line)
            if event['reason'] == 'compiler-message':
                message = event['message']
                code = (message.get('code') or {}).get('code')
                if strict and code == PEDANTIC_WILDCARD:
                    pedantic_failed = True
                if message['level'] in {'error', 'failure-note'} or (strict and code == PEDANTIC_WILDCARD):
                    print(message['rendered'], file=sys.stderr, end='')
                if code in CLIPPY_LINTS:
                    yield event
        if process.wait():
            raise ValueError(f'Clippy 检查失败，退出码 {process.returncode}')
        if pedantic_failed:
            raise ValueError(f'Clippy 检查失败：{PEDANTIC_WILDCARD} 属于工作区 pedantic 规则')


def facade_runtime_bypasses(path, source):
    if not path.startswith(('crates/ubaa_core/src/facade/read/',
                            'crates/ubaa_core/src/facade/write/')):
        return []
    tokens = source.tokens
    read_arguments = []
    for index, word in enumerate(tokens):
        if word == 'read_with_fallback' and tokens[index + 1:index + 2] == ['!']:
            start = index + 2
            arguments = list(source.parts(start + 1, source.pairs[start]))
            if len(arguments) in (3, 4):
                route_start, route_end = arguments[1]
                first, last = arguments[-1]
                if route_end == route_start + 1:
                    read_arguments.append((first, last, tokens[route_start]))
    return [
        (source.text.count('\n', 0, source.offsets[index]) + 1, tokens[index + 2])
        for index in range(len(tokens) - 3)
        if tokens[index:index + 2] == ['self', '.']
        and tokens[index + 2].removeprefix('r#') in {'runtime_for', 'open_call'}
        and tokens[index + 3] == '('
        and not (tokens[index + 2] == 'runtime_for' and any(
            start <= index < end and tokens[index + 4:index + 8] == [route, '.', 'mode', ')']
            for start, end, route in read_arguments
        ))
    ]


def check_facade_runtime(root, paths):
    violations = []
    for path in paths:
        if (path.startswith(('crates/ubaa_core/src/facade/read/',
                             'crates/ubaa_core/src/facade/write/'))
                and path.endswith('.rs') and (root / path).is_file()):
            source = Source((root / path).read_bytes())
            violations.extend(f'{path}:{line} 直接调用 self.{method}，请走 facade 执行管道'
                              for line, method in facade_runtime_bypasses(path, source))
    if violations:
        raise ValueError('\n'.join(violations))


def measure(root, paths, target_dir=None, *, strict=False):
    contents, scopes, owned = {}, {}, defaultdict(list)
    visible = {}
    packages = rust_workspace.members(root)
    owners = {}
    for name, package in packages.items():
        package_dir = Path(package['manifest_path']).parent.relative_to(root)
        owners[package_dir] = name
        local = {crate_name(target['name']) for target in package['targets']}
        foreign = {'std', 'core', 'alloc'}
        for dep in package['dependencies']:
            crate_names = {crate_name(dep['name']), crate_name(dep['rename'] or dep['name'])}
            (local if dep['name'] in packages else foreign).update(crate_names)
        visible[name] = (local, foreign)
    ordered = sorted(owners, key=lambda directory: len(directory.parts), reverse=True)
    workspace_ids = {package['id'] for package in packages.values()}
    for path in paths:
        if not path.endswith('.rs') or not (root / path).is_file():
            continue
        relative = Path(path)
        folder = next((item for item in ordered if relative.is_relative_to(item)), None)
        if folder is None:
            continue
        crate = owners[folder]
        # 已登记 crate 下的独立编译夹具不参与 workspace 枚举归属。
        nested = any((root / parent / 'Cargo.toml').is_file() for parent in relative.parents
                     if parent != folder and parent.is_relative_to(folder))
        if nested and relative.parts[0] not in {'crates', 'tools'}:
            continue
        content = (root / path).read_bytes()
        source = Source(content)
        if not nested:
            for name, variants in source.enums.items():
                owned[name].extend(variants)
        if classify(path, lambda: content) == 'handwritten':
            contents[path] = source
            scopes[path] = crate

    unexplained = Counter(f'{scopes[path]}:{path}:{label}:{lint}'
                          for path, source in contents.items()
                          for label, lint in source.suppressions())
    wildcard, seen = Counter(), set()
    for event in clippy(root, target_dir, strict=strict):
        if event['package_id'] not in workspace_ids:
            continue
        message = event['message']
        span = next((item for item in message['spans'] if item['is_primary']), None)
        if not span:
            continue
        file = Path(span['file_name'])
        path = file.relative_to(root).as_posix() if file.is_absolute() else file.as_posix()
        source = contents.get(path)
        if not source or span.get('expansion') is not None:
            continue
        replacement = next((item['suggested_replacement'] for child in message['children']
                            for item in child['spans'] if item.get('suggested_replacement')), '')
        index = source.match_index(span['byte_start'])
        enum = source.enum_match(replacement, index, owned, *visible[scopes[path]])
        hit = (event['package_id'], path, span['byte_start'], enum)
        if enum and hit not in seen:
            seen.add(hit)
            label = source.label(index) or '<文件>'
            wildcard[f'{scopes[path]}:{path}:{label}:{enum}'] += 1
    return {'C1-Rust': wildcard, 'F1': unexplained}


def snapshot_measure(root, tree):
    with tempfile.TemporaryDirectory(prefix='ubaa-rust-structure-') as directory:
        snapshot = Path(directory).resolve()
        with tempfile.TemporaryFile() as archive:
            subprocess.run(['git', 'archive', tree], cwd=root, stdout=archive, check=True)
            archive.seek(0)
            with tarfile.open(fileobj=archive) as tar:
                tar.extractall(snapshot, filter='data')
        if not (snapshot / 'Cargo.toml').is_file():
            return {name: {} for name in RULES}
        paths = [path.relative_to(snapshot).as_posix() for path in snapshot.rglob('*.rs')]
        target_dir = root / os.environ.get('CARGO_TARGET_DIR', 'target')
        return measure(snapshot, paths, target_dir)


def main(reference=None, *, strict=False):
    root = ROOT.resolve()
    reference = comparison_ref(root, reference)
    paths = worktree_paths(root)
    check_facade_runtime(root, paths)
    worktree = measure(root, paths, strict=strict)
    untracked = git(root, 'ls-files', '--others', '--exclude-standard', '-z', '--', *INPUTS)
    changed = untracked or git(root, 'diff', '--name-only', '-z', '--', *INPUTS)
    index = snapshot_measure(root, git(root, 'write-tree').decode().strip()) if changed else worktree
    prior = None

    def seed(rule):
        nonlocal prior
        if prior is None:
            if reference is None:
                prior = {name: {} for name in RULES}
            elif untracked or git(root, 'diff', '--name-only', '-z', reference, '--', *INPUTS):
                prior = snapshot_measure(root, reference)
            else:
                prior = worktree
        return prior[rule]

    errors = []
    for rule in RULES:
        errors.extend(compare_snapshots(root, rule, reference, index[rule], worktree[rule],
                                       lambda _: 0, lambda key, value: f'{key}：{value} 处',
                                       lambda: seed(rule)))
    if errors:
        raise ValueError('\n'.join(errors))
    print('Rust C1、F1 检查通过')


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--clippy', action='store_true', help='同时按 -D warnings 检查工作区')
    try:
        main(os.environ.get('UBAA_STRUCTURE_BASE'), strict=parser.parse_args().clippy)
    except (OSError, ValueError, subprocess.CalledProcessError) as error:
        raise SystemExit(str(error)) from error
