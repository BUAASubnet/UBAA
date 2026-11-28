#!/usr/bin/env python3
"""检查自有 Dart library 的聚合规模、part 归属和依赖方向。"""

import os

from pathlib import Path
import sys

sys.dont_write_bytecode = True
CHECK_DIR = Path(__file__).resolve().parent
sys.path[:0] = [str(CHECK_DIR), str(CHECK_DIR.parent / 'lib'), str(CHECK_DIR / 'structure')]
from dart_sources import SourceClosure, package_manifest, workspace_for
from dart_layers import layer_violations
from ratchet import compare_snapshots, comparison_ref
from repo import ROOT
from source_files import git_blobs, git_entries, third_party, worktree_paths


def libraries(closure):
    sources, directives, resolve = closure.sources, closure.directives, closure.resolve

    def label(path):
        return path.relative_to(closure.workspace).as_posix()

    owners = {}
    for p, items in directives.items():
        declared = [resolve(p, uri) for kind, uri in items if kind == "part of"]
        if len(declared) > 1:
            raise ValueError(f"part 归属不唯一：{label(p)}")
        if declared:
            owners[p] = declared[0]
    members = {}
    for p, items in directives.items():
        if p in owners:
            continue
        members[p] = [p]
        for kind, uri in items:
            if kind != "part":
                continue
            child = resolve(p, uri)
            if child not in sources or owners.get(child) != p:
                raise ValueError(f"part 归属不符：{label(p)} → {uri}")
            if child in members[p]:
                raise ValueError(f"part 重复归属：{uri}")
            members[p].append(child)
    for child, owner in owners.items():
        if child not in members.get(owner, []):
            raise ValueError(f"part 没有有效归属：{label(child)}")

    return members, owners


def library_sizes(closure, members):
    return {path: sum(len(closure.sources[child].splitlines()) for child in children)
            for path, children in members.items()}


def library_graph(closure, members, owners):
    directives, resolve = closure.directives, closure.resolve
    graph = {p: set() for p in members}
    for p, children in members.items():
        for child in children:
            for kind, uri in directives[child]:
                if kind not in {"import", "export"}:
                    continue
                target = resolve(child, uri)
                if target in owners:
                    raise ValueError(f"不能导入 part，必须使用所属 library：{uri}")
                if target in graph:
                    graph[p].add(target)

    return graph


def check_cycles(graph, seeds, workspace):
    complete, active = set(), []

    def visit(p):
        if p in active:
            cycle = active[active.index(p):] + [p]
            raise ValueError("library 循环依赖：" + " → ".join(
                item.relative_to(workspace).as_posix() for item in cycle))
        if p in complete:
            return
        active.append(p)
        for dependency in sorted(graph[p]):
            visit(dependency)
        active.pop()
        complete.add(p)

    for p in sorted(seeds):
        visit(p)


def inspect(root, limit, package_name=None, package_lib=None):
    root = root.resolve()
    scan_root = (package_lib or root).resolve()
    closure = SourceClosure(workspace_for(scan_root),
                            {package_name: scan_root} if package_name else None)
    for path in sorted(scan_root.rglob('*.dart')):
        closure.add(path)
    members, owners = libraries(closure)
    sizes = library_sizes(closure, members)
    for path, lines in sizes.items():
        if path.is_relative_to(root) and lines > limit:
            raise ValueError(f'library 规模超限：{path.relative_to(root)} {lines} > {limit}')
    graph = library_graph(closure, members, owners)
    check_cycles(graph, graph, closure.workspace)
    local_sizes = {p: size for p, size in sizes.items() if p.is_relative_to(root)}
    largest = max(local_sizes, key=local_sizes.get) if local_sizes else None
    return {"libraries": len(local_sizes), "maximum_lines": sizes.get(largest, 0),
            "largest": str(largest.relative_to(root)) if largest else ""}


def size_limit(path):
    return 2000 if path.startswith('packages/ubaa_ui/') else 1000


def dart_input(path):
    return (path.startswith(('apps/', 'packages/')) and not third_party(path)
            and (path.endswith('.dart') or package_manifest(path)))


def dart_snapshot(root, *, index=False, reference=None):
    if index or reference:
        return git_blobs(root, [(path, oid) for path, oid, mode in git_entries(root, reference)
                                if dart_input(path) and mode in {'100644', '100755'}])
    return {path: (root / path).read_bytes() for path in worktree_paths(root)
            if dart_input(path) and (root / path).is_file()}


def measure(root, contents):
    closure = SourceClosure(root, contents=contents)
    for path in contents:
        if path.endswith('.dart'):
            closure.add(root / path)
    members, owners = libraries(closure)
    sizes = {path.relative_to(root).as_posix(): lines
             for path, lines in library_sizes(closure, members).items()}
    return closure, members, owners, sizes, layer_violations(closure)


def main(reference=None):
    root = ROOT.resolve()
    reference = comparison_ref(root, reference)
    index_contents = dart_snapshot(root, index=True)
    worktree_contents = dart_snapshot(root)
    worktree = measure(root, worktree_contents)
    index = worktree if index_contents == worktree_contents else measure(root, index_contents)
    prior = None

    def prior_metric(position):
        nonlocal prior
        if prior is None:
            prior = measure(root, dart_snapshot(root, reference=reference) if reference else {})
        return prior[position]

    errors = compare_snapshots(root, 'A2', reference, index[3], worktree[3], size_limit,
                               lambda path, lines: f'{path}：{lines} 行', lambda: prior_metric(3))
    errors.extend(compare_snapshots(root, 'D1', reference, index[4], worktree[4], lambda _: 0,
                                    lambda key, count: f'{key}：{count} 处', lambda: prior_metric(4)))
    if errors:
        raise ValueError('\n'.join(errors))

    for closure, members, owners, sizes, _ in (index, worktree) if index is not worktree else (worktree,):
        graph = library_graph(closure, members, owners)
        cycle_roots = [root / path for path in sizes
                       if path.startswith(('packages/ubaa_app/lib/', 'packages/ubaa_ui/lib/'))]
        check_cycles(graph, cycle_roots, root)
    print(f'A2、D1 检查通过：{len(worktree[0].sources)} 个源码文件，{len(worktree[1])} 个 library')
    print('ubaa_app 和 ubaa_ui 生产库的自有依赖闭包无环')


if __name__ == "__main__":
    try:
        main(os.environ.get('UBAA_STRUCTURE_BASE'))
    except (OSError, ValueError) as error:
        raise SystemExit(str(error)) from error
