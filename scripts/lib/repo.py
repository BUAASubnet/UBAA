"""Python 入口共用的仓库位置、Flutter 包清单与命令交接。"""
import json
import os
from pathlib import Path
import re
ROOT = Path(__file__).resolve().parents[2]


def closure(graph, seeds, *, reverse=False):
    """沿本地依赖查找生产输入，反向查找改动影响的消费者。"""
    selected = set(seeds)
    while True:
        if reverse:
            adjacent = {name for name, dependencies in graph.items() if dependencies & selected}
        else:
            adjacent = {dependency for name in selected for dependency in graph[name]}
        if adjacent <= selected:
            return selected
        selected.update(adjacent)


def hand_off(argv, environment):
    """把当前入口交给目标命令，退出码与目标一致。

    Windows 的 os.exec* 会另起进程并立即以 0 返回，调用方无法等待结果，
    因此在 Windows 上等待子进程结束后按其退出码退出。
    """
    if os.name == 'nt':
        import shutil
        import subprocess
        # CreateProcess 先搜 System32，会把 bash 解析成 WSL；按 PATH 顺序先找到完整路径。
        executable = shutil.which(argv[0], path=environment.get('PATH')) or argv[0]
        raise SystemExit(subprocess.call([executable, *argv[1:]], env=environment))
    os.execvpe(argv[0], argv, environment)


def manifest_string(value):
    """只接受单行字符串；复杂 YAML 写法明确失败，避免静默漏掉包。"""
    match = re.fullmatch(r'''("(?:[^"\\]|\\.)*"|'(?:[^']|'')*'|[^\s#'"][^\s#]*)(?:\s+#.*)?\s*''', value)
    if match is None:
        raise ValueError(f'无法解析 pubspec 字符串：{value!r}')
    literal = match.group(1)
    if literal.startswith('"'):
        return json.loads(literal)
    if literal.startswith("'"):
        return literal[1:-1].replace("''", "'")
    return literal


def workspace_members(manifest):
    """解析当前根 pubspec 的简单 workspace 列表，不依赖外部 YAML 库。"""
    lines = manifest.read_text().splitlines()
    try:
        start = next(index for index, line in enumerate(lines)
                     if re.fullmatch(r'workspace:\s*(?:#.*)?', line))
    except StopIteration as error:
        raise ValueError('Flutter workspace manifest 缺少顶层 workspace 列表') from error
    members = []
    for line in lines[start + 1:]:
        stripped = line.strip()
        if not stripped or stripped.startswith('#'):
            continue
        if not line[0].isspace() and not stripped.startswith('- '):
            break
        match = re.fullmatch(r'-\s+(.+)', stripped)
        if match is None:
            raise ValueError(f'workspace 列表包含无法解析的项：{line!r}')
        value = manifest_string(match.group(1))
        if not value:
            raise ValueError('workspace 列表不能包含空路径')
        members.append(value)
    if not members:
        raise ValueError('Flutter workspace 列表不能为空')
    return members
