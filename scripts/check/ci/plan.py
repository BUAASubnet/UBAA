#!/usr/bin/env python3
"""合并验收的生成选择、Flutter 测试及必需检查汇总。"""
import json
import os
from pathlib import Path
import subprocess
import sys
sys.dont_write_bytecode = True
sys.path.insert(0, str(Path(__file__).resolve().parent))
from changes import PACKAGES, ROOT, ci_paths, codegen_required

REQUIRED_JOBS = {'plan', 'scripts', 'rust', 'dependency-audit', 'flutter', 'app-service-contracts', 'native'}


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
        if not test_root.exists() or not any(test_root.rglob('*_test.dart')):
            continue
        subprocess.run(['just', 'flutter', 'test', '--no-pub'], cwd=folder, check=True)


def main():
    operation = sys.argv[1]
    if operation == 'plan':
        codegen = json.dumps(codegen_required(ci_paths()))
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
