"""从已生成的 Bridge API 和 CLI Schema 提取公开合同形状。"""
import argparse
import json
import os
from pathlib import Path
import re
import subprocess
import sys

sys.dont_write_bytecode = True
sys.path.insert(0, str(Path(__file__).resolve().parents[2] / 'lib'))
from ratchet import BASELINE_DIR, comparison_ref
from repo import ROOT
from source_files import git, git_blobs, git_entries, worktree_paths

BRIDGE_API = 'packages/ubaa_bindings/lib/src/rust/api/'
CLI_SCHEMA = 'docs/contracts/cli-json.schema.json'
VERSIONS = {
    'cli': ('crates/ubaa_command/src/io/schema.rs', 'CLI_JSON_SCHEMA_VERSION'),
    'bridge': ('crates/ubaa_flutter_bridge/src/api/client.rs', 'BRIDGE_CONTRACT_VERSION'),
}
ANNOTATIONS = {'$schema', '$id', '$comment', 'title', 'description', 'default', 'examples'}
SCHEMA_MAPS = {'$defs', 'properties', 'patternProperties', 'dependentSchemas'}
SCHEMA_LISTS = {'allOf', 'anyOf', 'oneOf', 'prefixItems'}
SUBSCHEMAS = {
    'additionalProperties', 'unevaluatedProperties', 'propertyNames', 'items',
    'unevaluatedItems', 'contains', 'not', 'if', 'then', 'else',
}


def schema_shape(schema):
    if not isinstance(schema, dict):
        return schema
    result = {}
    for key, value in schema.items():
        if key in ANNOTATIONS:
            continue
        if key == 'enum' and 'const' not in schema and isinstance(value, list) and len(value) == 1:
            result['const'] = value[0]
            continue
        if key in SCHEMA_MAPS:
            value = {name: schema_shape(child) for name, child in value.items()}
        elif key in SCHEMA_LISTS:
            value = [schema_shape(item) for item in value]
            if key != 'prefixItems':
                value.sort(key=lambda item: json.dumps(item, sort_keys=True))
        elif key in SUBSCHEMAS:
            value = schema_shape(value)
        elif isinstance(value, list) and key in {'required', 'enum', 'type'}:
            value = sorted(value, key=lambda item: json.dumps(item, sort_keys=True))
        result[key] = value
    return result


def json_equal(left, right):
    # Python 将 bool 视为 int 的子类，JSON Schema 将两种标量分开比较。
    if isinstance(left, bool) or isinstance(right, bool):
        return left is right
    if isinstance(left, dict) and isinstance(right, dict):
        return left.keys() == right.keys() and all(json_equal(left[key], right[key]) for key in left)
    if isinstance(left, list) and isinstance(right, list):
        return len(left) == len(right) and all(json_equal(a, b) for a, b in zip(left, right))
    return left == right


def bridge_shape(files):
    config = ROOT / '.dart_tool/package_config.json'
    script = Path(__file__).with_name('bridge_shape.dart')
    if not config.is_file():
        raise ValueError('缺少根工作区包配置，请先执行 just flutter-dependencies')
    inputs = {path.removeprefix(BRIDGE_API): body.decode() for path, body in files.items()
              if path.startswith(BRIDGE_API)}
    if not inputs:
        raise ValueError('缺少 Bridge Dart API')
    result = subprocess.run(
        ['just', 'dart', f'--packages={config}', str(script)], cwd=ROOT,
        input=json.dumps(inputs), text=True, encoding='utf-8', stdout=subprocess.PIPE, check=True,
    )
    return json.loads(result.stdout)


def version(contract, files):
    path, symbol = VERSIONS[contract]
    matches = re.findall(rf'^\s*pub const {symbol}: u32 = (\d+);\s*$',
                         files[path].decode(), re.M)
    if len(matches) != 1:
        raise ValueError(f'{path} 必须恰好声明一个 {symbol}')
    return int(matches[0])


def measure(contract, files):
    return {
        'version': version(contract, files),
        'shape': schema_shape(json.loads(files[CLI_SCHEMA])) if contract == 'cli' else bridge_shape(files),
    }


def snapshot(root, paths, reference=None, *, index=False):
    if not (reference or index):
        return {path: (root / path).read_bytes()
                for path in worktree_paths(root) if paths(path) and (root / path).is_file()}
    entries = [(path, oid) for path, oid, _ in git_entries(root, reference) if paths(path)]
    return git_blobs(root, entries)


def verify(contract, label, actual, recorded, prior):
    if contract == 'cli':
        # 比较旧提交的快照时，也按当前方式表示单成员枚举。
        if recorded and 'shape' in recorded:
            recorded = {**recorded, 'shape': schema_shape(recorded['shape'])}
        if prior:
            prior = {**prior, 'shape': schema_shape(prior['shape'])}
    if prior and (actual['version'] < prior['version'] or
                  (actual['version'] == prior['version']
                   and not json_equal(actual['shape'], prior['shape']))):
        raise ValueError(f'P3 {contract} {label}：合同版本必须提升（基线 v{prior["version"]}）')
    if not json_equal(actual, recorded):
        raise ValueError(f'P3 {contract} {label}：快照与当前合同不一致，请运行 '
                         f'python3 scripts/check/structure/contract_shape.py {contract} --write')


def check(root, contract, reference, write):
    record = f'{BASELINE_DIR}/P3-{contract}.json'
    version_path, _ = VERSIONS[contract]

    def relevant(path):
        if path in {version_path, record}:
            return True
        if contract == 'cli':
            return path == CLI_SCHEMA
        return path.startswith(BRIDGE_API) and path.endswith('.dart')

    current = snapshot(root, relevant)
    actual = measure(contract, current)
    if write:
        path = root / record
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(json.dumps(actual, ensure_ascii=False, indent=2, sort_keys=True) + '\n',
                        encoding='utf-8')
        return
    reference = comparison_ref(root, reference)
    previous = snapshot(root, relevant, reference) if reference else {}
    if record in previous:
        prior = json.loads(previous[record])
        prior['version'] = version(contract, previous)
    else:
        prior = measure(contract, previous) if version_path in previous else None
    verify(contract, '工作区', actual, json.loads(current.get(record, b'null')), prior)
    if git(root, 'diff', '--cached', '--name-only', '--',
           version_path, record, CLI_SCHEMA if contract == 'cli' else BRIDGE_API):
        staged = snapshot(root, relevant, index=True)
        if staged != current:
            verify(contract, '暂存区', measure(contract, staged),
                   json.loads(staged.get(record, b'null')), prior)
    print(f'P3 {contract} 公开合同快照检查通过')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('contract', choices=VERSIONS)
    parser.add_argument('--root', type=Path, default=ROOT)
    parser.add_argument('--write', action='store_true')
    args = parser.parse_args()
    check(args.root, args.contract, os.environ.get('UBAA_STRUCTURE_BASE'), args.write)


if __name__ == '__main__':
    try:
        main()
    except (OSError, ValueError, KeyError, subprocess.CalledProcessError) as error:
        raise SystemExit(str(error)) from error
