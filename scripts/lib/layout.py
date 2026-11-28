#!/usr/bin/env python3
"""分别检查 Git index 与工作树的手写源码规模。"""
import os
from collections import Counter
from pathlib import Path, PurePosixPath
import sys

sys.dont_write_bytecode = True
sys.path.insert(0, str(Path(__file__).resolve().parent))
from source_files import classify, git, source_candidate, third_party, worktree_paths
sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'check/structure'))
from ratchet import compare, load, previous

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


def index_entries(root, errors):
    entries = []
    for entry in git(root, 'ls-files', '--stage', '-z', '--cached').split(b'\0'):
        if not entry:
            continue
        metadata, path_bytes = entry.split(b'\t', 1)
        mode, oid, stage = metadata.decode('ascii').split()
        if stage != '0':
            raise ValueError('仓库存在未解决的 index 冲突，无法建立结构快照')
        path = path_bytes.decode('utf-8', errors='surrogateescape')
        if not supported(path, errors):
            continue
        if mode == '120000':
            errors.append(f'源码符号链接不允许：{path}')
        elif mode not in {'100644', '100755'}:
            errors.append(f'源码 index mode 不受支持（{mode}）：{path}')
        else:
            entries.append((path, oid))
    return entries


def index_blobs(root, entries):
    # 按对象读取，避免每个文件分别执行 ls-files/show；路径不进入行分隔协议。
    oids = list(dict.fromkeys(oid for _, oid in entries))
    if not oids:
        return {}
    output = git(root, 'cat-file', '--batch', payload=('\n'.join(oids) + '\n').encode('ascii'))
    cursor, blobs = 0, {}
    for oid in oids:
        end = output.find(b'\n', cursor)
        header = output[cursor:end].split()
        if (end < 0 or len(header) != 3 or header[0] != oid.encode('ascii')
                or header[1] != b'blob' or not header[2].isdigit()):
            raise ValueError('Git cat-file 未返回完整的 index blob')
        size = int(header[2])
        start, cursor = end + 1, end + 2 + size
        if cursor > len(output) or output[cursor - 1:cursor] != b'\n':
            raise ValueError('Git cat-file 返回的 index blob 被截断')
        blobs[oid] = output[start:cursor - 1]
    if cursor != len(output):
        raise ValueError('Git cat-file 返回了多余的 index blob 数据')
    return blobs


def snapshots(root, errors):
    index, worktree = {}, {}
    index_directories, worktree_directories = Counter(), Counter()
    entries = index_entries(root, errors)
    blobs = index_blobs(root, entries)
    for path, oid in entries:
        record(path, blobs[oid], index_directories, index)
    for path in worktree_paths(root):
        if not supported(path, errors):
            continue
        absolute = root / path
        if absolute.is_symlink():
            errors.append(f'源码符号链接不允许：{path}')
        elif absolute.is_file():
            record(path, absolute.read_bytes(), worktree_directories, worktree)
    index.update({f'dir:{path}': count for path, count in index_directories.items()})
    worktree.update({f'dir:{path}': count for path, count in worktree_directories.items()})
    return index, worktree


def limit(key):
    return FILE_LIMIT if key.startswith('file:') else DIRECTORY_LIMIT


def description(key, actual):
    kind, path = key.split(':', 1)
    unit = '行' if kind == 'file' else '个文件'
    return f'{path}：{actual} {unit}'


def main(root, reference=None):
    errors = []
    index, worktree = snapshots(root, errors)
    prior = previous(root, 'A1', reference)
    candidate = load(root, 'A1') or {}
    staged = load(root, 'A1', index=True)
    # 首次建立 baseline 时，未暂存的额度也要覆盖已有 index 源码。
    if staged is None:
        staged = candidate if prior is None else {}
    for name, measured, allowances in (('index', index, staged), ('worktree', worktree, candidate)):
        if name == 'index' and index == worktree and staged == candidate:
            continue
        errors.extend(compare(f'A1 {name}', measured, allowances, prior, limit, description,
                              report_reductions=name == 'worktree'))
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
