"""比较结构规则的实测值、候选额度和已有额度。"""
import json

from source_files import git

BASELINE_DIR = 'scripts/check/structure/baseline'


def load(root, rule, reference=None, *, index=False):
    path = f'{BASELINE_DIR}/{rule}.json'
    if reference:
        if not git(root, 'ls-tree', '--name-only', reference, '--', path):
            return None
        content = git(root, 'show', f'{reference}:{path}')
    elif index:
        if not git(root, 'ls-files', '--', path):
            return None
        content = git(root, 'show', f':{path}')
    else:
        absolute = root / path
        if not absolute.is_file():
            return None
        content = absolute.read_bytes()
    values = json.loads(content)
    if not isinstance(values, dict) or any(type(value) is not int or value < 1 for value in values.values()):
        raise ValueError(f'{path} 的额度必须是正整数')
    return values


def comparison_ref(root, reference):
    if reference and set(reference) != {'0'}:
        return reference
    return 'HEAD' if git(root, 'rev-parse', '--revs-only', 'HEAD') else None


def compare_snapshots(root, rule, reference, index, worktree, limit, describe, measure_reference):
    prior = load(root, rule, reference) if reference else None
    candidate = load(root, rule)
    staged = load(root, rule, index=True)
    if prior is None:
        # 首次登记只允许继承比较提交中已经出现的违例。
        prior = {key: value for key, value in measure_reference().items() if value > limit(key)}
        if staged is None:
            # 首次登记文件可尚未暂存，暂存源码仍不能超过比较提交的实测值。
            staged = prior
        candidate = candidate or {}
    errors = []
    if index != worktree or staged != candidate:
        errors.extend(compare(f'{rule} index', index, staged, prior, limit, describe,
                              report_reductions=False))
    errors.extend(compare(f'{rule} worktree', worktree, candidate, prior, limit, describe))
    return errors


def compare(rule, measured, allowances, prior, limit, describe, *, report_reductions=True):
    if allowances is None:
        return [f'{rule}：清空额度时保留 baseline 文件，内容写为 {{}}']
    errors = []
    for key in sorted(measured.keys() | allowances.keys()):
        actual = measured.get(key, 0)
        normal = limit(key)
        allowed = allowances.get(key, normal)
        prior_allowed = prior.get(key, normal)
        if allowed > prior_allowed:
            errors.append(f'{rule} {key}：额度 {allowed} > {prior_allowed}')
        if actual > allowed:
            errors.append(f'{rule} {describe(key, actual)} > {allowed}')
        elif report_reductions and key in allowances and actual < allowed:
            print(f'{rule} {describe(key, actual)}（额度 {allowed}，可收紧）')
    return errors
