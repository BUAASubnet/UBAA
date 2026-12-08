"""识别提交后仍保留的断言反转、断言净减少、跳过和整例删除。"""
import argparse
import ast
from collections import Counter, defaultdict, deque
from dataclasses import dataclass
from difflib import SequenceMatcher
import os
from pathlib import Path
import re
import sys
from textwrap import dedent

sys.dont_write_bytecode = True
sys.path.insert(0, str(Path(__file__).resolve().parents[2] / 'lib'))
from repo import ROOT
from source_files import git

MIRRORS = [
    ('isTrue', 'isFalse'), ('isNull', 'isNotNull'), ('isEmpty', 'isNotEmpty'),
    ('findsOneWidget', 'findsNothing'), ('true', 'false'),
]
POLARITY = {name: (positive, side) for positive, negative in MIRRORS
            for side, name in enumerate((positive, negative))}
ASSERTION = re.compile(r'(?m)^\s*(assert(?:_eq|_ne)?!|expect)\s*\(([^;]*?)\)\s*;')
NODE_ASSERTION = re.compile(r'(?<![\w.])assert(?:\.\w+)?\s*\(')
ASSERTION_CALLS = {
    '.dart': re.compile(r'\bexpect(?:Later)?\s*\('),
    '.rs': re.compile(r'\bassert(?:_eq|_ne)?\s*!\s*\('),
    '.swift': re.compile(r'\b(?:XCTAssert\w*|XCTFail)\s*\('),
    **{suffix: NODE_ASSERTION for suffix in ('.js', '.mjs', '.cjs', '.ts')},
}
MATCHER = re.compile(r'(?s)(.+),\s*(' + '|'.join(POLARITY) + r')\s*(?:,\s*(?:reason:.*)?)?')
COVERAGE = re.compile(r'^覆盖由哪里保留[：:][ \t]*\S.*$', re.M)
COVERAGE_SUPPLEMENT = re.compile(r'^覆盖由哪里保留（([0-9a-f]{40})）[：:][ \t]*\S.*$', re.M)
RUST_CASE = re.compile(r'(?m)^[ \t]*((?:#\[[^\n]*\]\s*)+)(?:async\s+)?fn\s+(\w+)')
RUST_TEST = re.compile(r'#\[\s*(?:\w+::)*test\b')
RUST_SKIP = re.compile(r'#\[\s*ignore\b')
RUST_CONDITIONAL_ATTR = re.compile(r'#\[\s*cfg_attr\s*\(')
RUST_CONDITIONAL_SKIP = re.compile(r',\s*ignore\b')
SWIFT_CASE = re.compile(r'(?m)^[ \t]*func\s+(test\w+)\s*\(')
NAMED_CASE = re.compile(r"""(?mx)^[ \t]*(testWidgets|test|it|group|describe)(\.skip)?\s*\(\s*
                           (['"\x60])((?:\\.|(?!\3)[^\n])*)\3""")
SKIP_OPTION = re.compile(r',\s*skip:\s*([^\s,)]+)')
# 字符串被遮蔽为 ~，参数边界用于区分整个字符串与以字符串开头的表达式。
DART_STRING_SKIP = re.compile(r'r?~+(?:(?:\s+r?|r)~+)*\s*[,)]')
SKIP_ORDER = {'none': 0, 'conditional': 1, 'unconditional': 2}
COMMENTS = r'//[^\n]*|/\*[\s\S]*?\*/'
DOUBLE_QUOTED = r'"(?:\\[\s\S]|[^"\\])*"'
TEXT = re.compile(COMMENTS + r"""|'''[\s\S]*?'''|""" + '"""[\\s\\S]*?"""'
                  + r"""|'(?:\\[\s\S]|[^'\\])*'|\x60(?:\\[\s\S]|[^\x60\\])*\x60|""" + DOUBLE_QUOTED)
RUST_TEXT = re.compile(COMMENTS + r'''|(?:br|cr|r)(\#*)"[\s\S]*?"\1|'''
                       + DOUBLE_QUOTED + r"""|'(?:\\[^\n]|[^'\\\n])'""")


@dataclass(frozen=True)
class Case:
    body: str
    skip_kind: str

    @property
    def skipped(self):
        return self.skip_kind != 'none'


def test_path(path):
    parts = Path(path).parts
    file = Path(path)
    return file.suffix in {'.rs', '.dart', '.py', '.js', '.mjs', '.cjs', '.ts', '.swift'} and (
        bool({'test', 'tests', 'integration_test', 'test_ux'}.intersection(parts[:-1]))
        or re.search(r'(?:^|[_.])(?:test|tests|spec)$', file.stem) is not None
        or (file.suffix == '.swift' and any(part.endswith('Tests') for part in parts[:-1]))
    )


def masked(source, suffix):
    pattern = RUST_TEXT if suffix == '.rs' else TEXT
    return pattern.sub(lambda match: re.sub(r'[^\n]', ' ' if match[0].startswith('/') else '~',
                                            match[0]), source)


def delimiters(code):
    stack, ends = [], {}
    for match in re.finditer(r'[][{}()]', code):
        if match[0] in ('[', '{', '('):
            stack.append(match.start())
        elif stack:
            ends[stack.pop()] = match.start()
    return ends


def rust_skip_kind(attrs):
    if RUST_SKIP.search(attrs):
        return 'unconditional'
    ends = delimiters(attrs)
    for attribute in RUST_CONDITIONAL_ATTR.finditer(attrs):
        opening = attribute.end() - 1
        index = opening + 1
        while index < ends.get(opening, opening):
            if RUST_CONDITIONAL_SKIP.match(attrs, index):
                return 'conditional'
            index = ends.get(index, index) + 1
    return 'none'


def python_cases(source):
    lines = source.splitlines(keepends=True)
    for node in ast.walk(ast.parse(source)):
        if not isinstance(node, (ast.FunctionDef, ast.AsyncFunctionDef)) or not node.name.startswith('test_'):
            continue
        body = ''.join(lines[node.body[0].lineno - 1:node.end_lineno])
        skipped = (any(ast.unparse(decorator).split('(')[0] in {'unittest.skip', 'pytest.mark.skip'}
                       for decorator in node.decorator_list) or
                   any(isinstance(call, ast.Call) and ast.unparse(call.func) == 'self.skipTest'
                       for call in ast.walk(node)))
        yield node.name, body, 'unconditional' if skipped else 'none'


def named_cases(source, code, ends, *, dart):
    skipped_groups = []
    for match in NAMED_CASE.finditer(source):
        opening = code.find('(', match.start(), match.end())
        if opening not in ends:
            continue
        end = ends[opening]
        # 只在调用层查找 skip，跳过回调体与其他嵌套表达式。
        index, block = match.end(), None
        while index < end and not (option := SKIP_OPTION.match(code, index)):
            if code[index] == '{':
                block = index
            index = ends.get(index, index) + 1
        literal_skip = dart and index < end and DART_STRING_SKIP.match(code, option.start(1), end + 1)
        if match[2] or (index < end and (option[1] == 'true' or literal_skip)):
            skip_kind = 'unconditional'
        elif index < end and option[1] not in {'false', 'null'}:
            skip_kind = 'conditional'
        else:
            skip_kind = 'none'
        if match[1] in {'group', 'describe'}:
            if skip_kind != 'none':
                skipped_groups.append((end, skip_kind))
            continue
        body = source[block + 1:ends[block]] if block is not None else source[match.end():index]
        inherited = (kind for group_end, kind in skipped_groups if opening < group_end)
        yield match[4], body, max((skip_kind, *inherited), key=SKIP_ORDER.__getitem__)


def cases(path, source):
    suffix = Path(path).suffix
    if suffix == '.py':
        yield from python_cases(source)
        return
    code = masked(source, suffix)
    ends = delimiters(code)
    if suffix not in {'.rs', '.swift'}:
        yield from named_cases(source, code, ends, dart=suffix == '.dart')
        return
    pattern = RUST_CASE if suffix == '.rs' else SWIFT_CASE
    for match in pattern.finditer(code):
        if suffix == '.rs':
            attrs, name = match.groups()
            if not RUST_TEST.search(attrs):
                continue
            skipped = rust_skip_kind(attrs)
        else:
            name, skipped = match[1], 'none'
        opening = code.find('{', match.end())
        if opening in ends:
            yield name, source[opening + 1:ends[opening]], skipped


def assertion(method, args):
    args = args.strip()
    if method == 'expect':
        matcher = MATCHER.fullmatch(args)
        if matcher:
            body, name = matcher.groups()
            key, side = POLARITY[name]
        else:
            key = 'expect'
            wrapped = re.fullmatch(r'(?s)(.+),\s*isNot\(\s*(.+?)\s*\)\s*,?', args)
            side = int(wrapped is not None)
            body = f'{wrapped[1]}, {wrapped[2]}' if wrapped else args.removesuffix(',')
    elif method == 'assert!':
        side = int(args.startswith('!'))
        body = args.removeprefix('!') if side else args
        key = method
    else:
        key = 'assert_eq!'
        body = args
        side = int(method == 'assert_ne!')
        matcher = MATCHER.fullmatch(args)
        if matcher and matcher[2] in {'true', 'false'}:
            body, name = matcher.groups()
            key, negated = POLARITY[name]
            side ^= negated
    return key, ' '.join(body.split()), side


def assertion_parts(body, suffix):
    code = masked(body, suffix)
    parts, cursor, slot = [], 0, 0
    for match in ASSERTION.finditer(body):
        if code[match.start(1)] != match[1][0]:
            continue
        parts.extend(line.strip() for line in body[cursor:match.start()].splitlines() if line.strip())
        if not parts or isinstance(parts[-1], str):
            parts.append([])
        parts[-1].append((slot, assertion(*match.groups())))
        slot += 1
        cursor = match.end()
    parts.extend(line.strip() for line in body[cursor:].splitlines() if line.strip())
    return parts


def aligned(before, after, key):
    matcher = SequenceMatcher(None, list(map(key, before)), list(map(key, after)), autojunk=False)
    for _, old_start, old_end, new_start, new_end in matcher.get_opcodes():
        if old_end - old_start == new_end - new_start:
            yield from zip(before[old_start:old_end], after[new_start:new_end])


def reversals(path, before, after):
    suffix = Path(path).suffix
    old_parts, new_parts = assertion_parts(before, suffix), assertion_parts(after, suffix)
    for old, new in aligned(old_parts, new_parts, lambda part: part if isinstance(part, str) else None):
        if isinstance(old, str) or isinstance(new, str):
            continue
        # 相邻断言按原有顺序配对。数量变化时先定位原样保留的断言。
        pairs = zip(old, new) if len(old) == len(new) else aligned(old, new, lambda item: item[1])
        for (slot, (kind, expression, side)), (_, updated) in pairs:
            if updated == (kind, expression, 1 - side):
                yield slot


def case_map(path, source):
    counts = Counter()
    for name, body, skipped in cases(path, source):
        counts[name] += 1
        yield (path, name, counts[name]), Case(dedent(body).strip('\n'), skipped)


def assertion_count(path, source):
    suffix = Path(path).suffix
    if suffix == '.py':
        return sum(isinstance(node, ast.Assert) or (
            isinstance(node, ast.Call) and isinstance(node.func, ast.Attribute)
            and isinstance(node.func.value, ast.Name) and node.func.value.id in {'self', 'cls'}
            and node.func.attr.startswith('assert')
        ) for node in ast.walk(ast.parse(source)))
    pattern = ASSERTION_CALLS.get(suffix)
    return len(pattern.findall(masked(source, suffix))) if pattern else 0


def findings(root, before, after):
    old, new = {}, {}
    losses = {}
    changes = git(root, 'diff', '--name-status', '-z', '--no-renames', before, after, '--')
    fields = iter(changes.decode().split('\0')[:-1])
    for status, path in zip(fields, fields):
        if not test_path(path):
            continue
        previous = git(root, 'show', f'{before}:{path}').decode() if status != 'A' else ''
        current = git(root, 'show', f'{after}:{path}').decode() if status != 'D' else ''
        old.update(case_map(path, previous))
        new.update(case_map(path, current))
        if status in {'M', 'D'}:
            losses[path] = assertion_count(path, previous) - assertion_count(path, current)

    def body_key(identity, case):
        return Path(identity[0]).suffix, case.body

    # 同名同文件先配对，再用原样保留的测试体配对改名和跨文件移动。
    unmatched = defaultdict(deque)
    for identity in sorted(new.keys() - old.keys()):
        unmatched[body_key(identity, new[identity])].append(identity)
    for identity, previous in old.items():
        target = identity
        if identity not in new:
            candidates = unmatched[body_key(identity, previous)]
            if not candidates:
                yield identity, '整例删除', None
            else:
                target = candidates.popleft()
            # 原样移动的断言仍归原文件计数，整例删除已单独记录。
            path, destination = identity[0], target[0]
            if target == identity or path != destination:
                count = assertion_count(path, previous.body)
                if path in losses:
                    losses[path] -= count
                if path != destination and destination in losses:
                    losses[destination] += count
            if target == identity:
                continue
        current = new.pop(target)
        if SKIP_ORDER[current.skip_kind] > SKIP_ORDER[previous.skip_kind]:
            yield identity, '新增跳过', None
        if previous.body != current.body:
            for slot in reversals(identity[0], previous.body, current.body):
                yield identity, '断言反转', slot
    for identity, current in new.items():
        if current.skipped:
            yield identity, '新增跳过', None
    for path, count in losses.items():
        for slot in range(count):
            yield (path, '', 0), '断言净减少', slot


def check(root, base):
    if not base or set(base) == {'0'}:
        print('T4 未指定提交比较基线')
        return
    revision = git(root, 'rev-parse', '--verify', '--end-of-options', f'{base}^{{commit}}').decode().strip()
    head = git(root, 'rev-parse', 'HEAD').decode().strip()
    pending = {head: set(findings(root, revision, head))}
    if pending[head]:
        history = git(root, 'rev-list', '--topo-order', '--parents', f'{revision}..{head}').decode().splitlines()
    else:
        history = []
    # 补记必须明确指向原提交，普通覆盖说明仍只适用于所在提交。
    messages = git(root, 'log', '--format=%b', f'{revision}..{head}').decode()
    supplements = set(COVERAGE_SUPPLEMENT.findall(messages))
    errors, measured = set(), {revision: set()}
    for entry in history:
        commit, *parents = entry.split()
        remaining = pending.pop(commit, set())
        if not remaining:
            continue
        introduced = remaining.copy()
        for parent in parents:
            if parent not in measured:
                measured[parent] = set(findings(root, revision, parent))
            inherited = remaining & measured[parent]
            introduced -= inherited
            if inherited:
                pending.setdefault(parent, set()).update(inherited)
        if introduced and commit not in supplements and not COVERAGE.search(
                git(root, 'show', '-s', '--format=%b', commit).decode()):
            errors.update((commit[:10], path, reason) for (path, _, _), reason, _ in introduced)
    if errors:
        raise ValueError('T4 请在对应提交正文中补充「覆盖由哪里保留」一行\n' +
                         '\n'.join(f'{commit} {path}（{reason}）' for commit, path, reason in sorted(errors)))
    print('T4 测试差异检查通过')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--root', type=Path, default=ROOT)
    parser.add_argument('--base', default=os.environ.get('UBAA_STRUCTURE_BASE'))
    args = parser.parse_args()
    check(args.root, args.base)


if __name__ == '__main__':
    try:
        main()
    except (OSError, ValueError) as error:
        raise SystemExit(str(error)) from error
