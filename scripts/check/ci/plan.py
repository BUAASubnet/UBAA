#!/usr/bin/env python3
"""合并验收的生成选择、Flutter 测试及必需检查汇总。"""
import json
import os
from pathlib import Path
import subprocess
import sys
sys.dont_write_bytecode = True
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from changed_checks import BRIDGE_SRC, PACKAGES, generated_binding_input, git_paths, rust_test_input
from repo import ROOT

REQUIRED_JOBS = {'plan', 'scripts', 'rust', 'dependency-audit', 'flutter', 'ux-e2e', 'app-service-contracts', 'native'}
CODEGEN_INPUTS = {
    'Cargo.toml', 'Cargo.lock', 'rust-toolchain.toml', 'scripts/tools/versions.env',
    'crates/ubaa_flutter_bridge/Cargo.toml', BRIDGE_SRC + 'lib.rs', BRIDGE_SRC + 'api.rs',
    'packages/ubaa_bindings/flutter_rust_bridge.yaml', 'packages/ubaa_bindings/pubspec.yaml',
    'scripts/check/flutter-codegen.sh', 'scripts/lib/native_bindings.py', 'scripts/check/ci/plan.py',
    '.github/workflows/frb-codegen.yml',
}


def codegen_required(paths):
    return paths is None or any(
        path in CODEGEN_INPUTS or generated_binding_input(path) or
        (path.startswith(BRIDGE_SRC + 'api/') and path.endswith('.rs') and not rust_test_input(path))
        for path in paths
    )


def accepted(jobs, codegen):
    required = REQUIRED_JOBS | {'codegen'} if codegen else REQUIRED_JOBS
    return required <= jobs.keys() and all(
        value['result'] == 'success' or
        (name == 'codegen' and not codegen and value['result'] == 'skipped')
        for name, value in jobs.items()
    )


def run_flutter_tests(selected):
    for package in selected:
        folder = ROOT / PACKAGES[package]
        test_root = folder / 'test'
        if not test_root.exists():
            continue
        files = sorted(
            str(path.relative_to(folder))
            for path in test_root.rglob('*_test.dart')
            if 'visual' not in path.relative_to(test_root).parts
        )
        if not files:
            continue
        has_visual = (test_root / 'visual').exists()
        cmd = ['just', 'flutter', 'test', '--no-pub', *(files if has_visual else ())]
        subprocess.run(cmd, cwd=folder, check=True)


def main():
    operation = sys.argv[1]
    if operation == 'plan':
        base = os.environ.get('BASE_SHA')
        paths = git_paths(ROOT, 'diff', '--name-only', '-z', '--no-renames', base, 'HEAD', '--') if base else None
        codegen = json.dumps(codegen_required(paths))
        with Path(os.environ['GITHUB_OUTPUT']).open('a') as output:
            output.write(f'codegen={codegen}\n')
        print('FRB 生成检查：' + codegen)
    elif operation == 'test-non-golden':
        run_flutter_tests(json.loads(sys.argv[2]) if sys.argv[2:] else PACKAGES)
    elif operation == 'gate':
        jobs = json.loads(os.environ['NEEDS'])
        print(json.dumps(jobs, ensure_ascii=False))
        if not accepted(jobs, os.environ['CODEGEN_REQUIRED'] == 'true'):
            raise SystemExit(1)
    else:
        raise ValueError('未知 CI 操作')


if __name__ == '__main__':
    main()
