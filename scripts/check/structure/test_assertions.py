"""识别测试差异中的断言反转、跳过和整例删除。"""
import argparse
from collections import Counter
from difflib import unified_diff
import os
from pathlib import Path
import re
import sys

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
MATCHER = re.compile(r'(?s)(.+),\s*(' + '|'.join(POLARITY) + r')\s*(?:,\s*(?:reason:.*)?)?')
SKIP_OPTION = r'(?:^|[,(])[ \t]*skip:\s*(?!(?:false|null)\b)[^\s,)]'
SKIP_PATTERNS = {
    '.rs': r'^#\s*\[\s*ignore\b',
    '.dart': SKIP_OPTION,
    '.py': r'^(?:@(?:unittest\.|pytest\.mark\.)skip\b|self\.skipTest\s*\()',
}
JS_SKIP = r'^(?:test|it|describe)\.skip\s*\(|' + SKIP_OPTION
COVERAGE = re.compile(r'^覆盖由哪里保留[：:][ \t]*\S.*$', re.M)
TEST_CASES = {
    '.rs': re.compile(r'(?m)^\s*#\[(?:\w+::)*test\b[^\n]*\]\s*'
                      r'(?:#\[[^\n]*\]\s*)*(?:async\s+)?fn\s+(\w+)'),
    '.py': re.compile(r'(?m)^\s*(?:async\s+)?def\s+(test_\w+)\s*\('),
    '.swift': re.compile(r'(?m)^\s*func\s+(test\w+)\s*\('),
}
NAMED_CASE = re.compile(r"""(?mx)^\s*(?:testWidgets|test|it)(?:\.skip)?\s*\(\s*
                           (['"`])((?:\\.|(?!\1)[^\n])*)\1""")


def test_path(path):
    parts = Path(path).parts
    file = Path(path)
    return file.suffix in {'.rs', '.dart', '.py', '.js', '.mjs', '.cjs', '.ts', '.swift'} and (
        bool({'test', 'tests', 'integration_test'}.intersection(parts[:-1]))
        or re.search(r'(?:^|[_.])(?:test|tests|spec)$', file.stem) is not None
    )


def test_cases(path, source):
    pattern = TEST_CASES.get(Path(path).suffix)
    return Counter(pattern.findall(source) if pattern else
                   (match[2] for match in NAMED_CASE.finditer(source)))


def assertions(source):
    found = Counter()
    for match in ASSERTION.finditer(source):
        method, args = match.groups()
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
        found[(key, ' '.join(body.split()), side)] += 1
    return found


def findings(path, before, after):
    old_assertions, new_assertions = assertions(before), assertions(after)
    removed = old_assertions - new_assertions
    added = new_assertions - old_assertions
    for kind, expression, side in removed:
        if (kind, expression, 1 - side) in added:
            yield '断言反转', (kind, expression, side)
    additions = (line[1:].strip() for line in unified_diff(
        before.splitlines(), after.splitlines(), n=0, lineterm='',
    ) if line.startswith('+') and not line.startswith('+++'))
    skip = SKIP_PATTERNS.get(Path(path).suffix, JS_SKIP)
    added_code = '\n'.join(line for line in additions if not line.startswith(('//', '# ', '*')))
    for match in re.finditer(skip, added_code, re.M):
        line_end = added_code.find('\n', match.end())
        yield '新增跳过', added_code[match.start():None if line_end == -1 else line_end]
    for name in test_cases(path, before) - test_cases(path, after):
        yield '整例删除', name


def changed_tests(root, parent, commit):
    changes = git(root, 'diff', '--name-status', '-z', '--find-renames', parent, commit, '--')
    fields = iter(changes.decode().split('\0')[:-1])
    for status, old in zip(fields, fields):
        new = next(fields) if status.startswith(('R', 'C')) else old
        old_test, new_test = test_path(old), test_path(new)
        if not (old_test or new_test):
            continue
        before = git(root, 'show', f'{parent}:{old}').decode() if old_test and status != 'A' else ''
        after = git(root, 'show', f'{commit}:{new}').decode() if new_test and status != 'D' else ''
        yield new if new_test else old, before, after


def check(root, base):
    if not base or set(base) == {'0'}:
        print('T4 未指定提交比较基线')
        return
    errors = []
    revision = git(root, 'rev-parse', '--verify', '--end-of-options', f'{base}^{{commit}}').decode().strip()
    history = git(root, 'rev-list', '--parents', f'{revision}..HEAD').decode().splitlines()
    for entry in history:
        commit, *parents = entry.split()
        message = git(root, 'show', '-s', '--format=%b', commit).decode()
        if not parents or COVERAGE.search(message):
            continue
        by_parent = [{(path, reason, symbol)
                      for path, before, after in changed_tests(root, parent, commit)
                      for reason, symbol in findings(path, before, after)}
                     for parent in parents]
        # 合并时继承任一父提交的改动，已由该提交自己的说明承担。
        for path, reason in sorted({(path, reason) for path, reason, _ in set.intersection(*by_parent)}):
            errors.append(f'{commit[:10]} {path}（{reason}）')
    if errors:
        raise ValueError('T4 请在对应提交正文中补充「覆盖由哪里保留」一行\n' + '\n'.join(errors))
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
