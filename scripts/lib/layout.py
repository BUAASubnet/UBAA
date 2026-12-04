#!/usr/bin/env python3
"""分别检查 Git index 与工作树的手写源码规模。"""
import os
from collections import Counter
from pathlib import Path, PurePosixPath
import sys

sys.dont_write_bytecode = True
sys.path.insert(0, str(Path(__file__).resolve().parent))
from source_files import classify, git_blobs, git_entries, source_candidate, third_party, worktree_paths
sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'check/structure'))
from ratchet import compare_snapshots, comparison_ref

FILE_LIMIT = 1000
DIRECTORY_LIMIT = 16


def supported(path, errors):
    if '\n' in path or '\t' in path:
        errors.append(f'源码路径包含不支持的换行或制表符：{path}')
        return False
    return source_candidate(path) and not third_party(path)


def record(path, content, directories, measured):
    if classify(path, lambda: content) != 'handwritten':
        return
    directories[str(PurePosixPath(path).parent)] += 1
    # 与 awk 的 NR 一致：最后一行没有换行符时也计一行，空文件计零行。
    lines = content.count(b'\n') + int(bool(content) and not content.endswith(b'\n'))
    measured[f'file:{path}'] = lines


def git_measurement(root, errors, reference=None):
    entries = []
    for path, oid, mode in git_entries(root, reference):
        if not supported(path, errors):
            continue
        if mode == '120000':
            errors.append(f'源码符号链接不允许：{path}')
        elif mode not in {'100644', '100755'}:
            errors.append(f'源码 Git mode 不受支持（{mode}）：{path}')
        else:
            entries.append((path, oid))
    return measure(git_blobs(root, entries).items())


def worktree_content(root, errors):
    for path in worktree_paths(root):
        if not supported(path, errors):
            continue
        absolute = root / path
        if absolute.is_symlink():
            errors.append(f'源码符号链接不允许：{path}')
        elif absolute.is_file():
            yield path, absolute.read_bytes()


def measure(contents):
    measured, directories = {}, Counter()
    for path, content in contents:
        record(path, content, directories, measured)
    measured.update({f'dir:{path}': count for path, count in directories.items()})
    return measured


def limit(key):
    return FILE_LIMIT if key.startswith('file:') else DIRECTORY_LIMIT


def description(key, actual):
    kind, path = key.split(':', 1)
    unit = '行' if kind == 'file' else '个文件'
    return f'{path}：{actual} {unit}'


def main(root, reference=None):
    errors = []
    reference = comparison_ref(root, reference)
    index = git_measurement(root, errors)
    worktree = measure(worktree_content(root, errors))
    errors.extend(compare_snapshots(
        root, 'A1', reference, index, worktree, limit, description,
        lambda: git_measurement(root, errors, reference) if reference else {},
    ))
    for error in errors:
        print(f'layout check: {error}', file=sys.stderr)
    if errors:
        raise ValueError(f'layout check failed: {len(errors)} 个问题')
    print('layout check passed')


if __name__ == '__main__':
    try:
        main(Path(sys.argv[1]), os.environ.get('UBAA_STRUCTURE_BASE'))
    except (OSError, ValueError) as error:
        raise SystemExit(f'layout check: {error}') from error
