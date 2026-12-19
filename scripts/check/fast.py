#!/usr/bin/env python3
"""本地提交与推送前的快检门禁：只按改动域运行格式、结构守卫与静态分析，不跑全量单测或原生构建。"""
import argparse
from pathlib import Path
import re
import subprocess
import sys

sys.dont_write_bytecode = True
sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'lib'))
from repo import ROOT
from rust_workspace import SHARED_RUNTIME, VAULT_NATIVE
from source_files import dart_ui_test

PROD_DART_RE = re.compile(r'^(?:apps|packages)/[^/]+/(?:lib|bin)/.*\.dart$')
SOURCE_PREFIXES = ('crates/', 'tools/', 'apps/', 'packages/', 'services/')
SOURCE_SUFFIXES = ('.rs', '.dart', '.sh', '.py', '.ts', '.mjs', '.cjs')
RUST_MANIFESTS = {'Cargo.toml', 'Cargo.lock', 'rust-toolchain.toml'}
DART_MANIFESTS = {'pubspec.yaml', 'pubspec.lock', 'analysis_options.yaml'}
FROZEN_PREFIX = 'packages/ubaa_bindings/cargokit/'


def _git_lines(root: Path, args: list[str]) -> list[str]:
    result = subprocess.run(
        ['git', '-C', str(root), *args],
        capture_output=True,
        check=False,
    )
    if result.returncode != 0:
        return []
    return [item.decode('utf-8', 'surrogateescape') for item in result.stdout.split(b'\0') if item]


def resolve_base(root: Path, explicit: str | None) -> str | None:
    if explicit:
        return explicit
    for candidate in ('@{upstream}', 'origin/dev', 'HEAD~1'):
        probe = subprocess.run(
            ['git', '-C', str(root), 'rev-parse', '--verify', '--quiet', candidate],
            capture_output=True,
            check=False,
        )
        if probe.returncode == 0:
            return candidate
    return None


def collect_changed_paths(root: Path, mode: str, base: str | None) -> tuple[list[str], str | None]:
    paths: set[str] = set()
    paths.update(_git_lines(root, ['diff', '--cached', '--name-only', '-z']))
    paths.update(_git_lines(root, ['diff', '--name-only', '-z']))
    paths.update(_git_lines(root, ['ls-files', '--others', '--exclude-standard', '-z']))

    effective_base = resolve_base(root, base) if (mode == 'push' or base or not paths) else None
    if effective_base:
        paths.update(_git_lines(root, ['diff', '--name-only', '-z', f'{effective_base}..HEAD']))
    return sorted(paths), effective_base


def _is_frb_generated(path: str) -> bool:
    return path.startswith('packages/ubaa_bindings/lib/src/rust/') or path.endswith('frb_generated.rs')


def classify_paths(root: Path, paths: list[str]) -> dict[str, object]:
    rust = any(path.endswith('.rs') or Path(path).name in RUST_MANIFESTS or path.startswith(VAULT_NATIVE)
               for path in paths)
    existing_dart = [
        path for path in paths
        if path.endswith('.dart')
        and not path.startswith(FROZEN_PREFIX)
        and (root / path).is_file()
    ]
    dart = bool(existing_dart) or any(
        path.endswith('.dart') or Path(path).name in DART_MANIFESTS for path in paths
    )
    prod_dart = any(
        (PROD_DART_RE.match(path) and not path.startswith(FROZEN_PREFIX) and not _is_frb_generated(path))
        or Path(path).name == 'pubspec.yaml'
        for path in paths
    )
    dart_guard = prod_dart or any(map(dart_ui_test, paths))
    shell = any(
        (path.endswith('.sh') and not path.startswith(FROZEN_PREFIX))
        or path.startswith('.githooks/')
        for path in paths
    )
    docs = any(path.endswith('.md') for path in paths)
    source = any(
        (path.startswith(SOURCE_PREFIXES) or path.endswith(SOURCE_SUFFIXES))
        and not path.startswith(FROZEN_PREFIX)
        for path in paths
    )
    bridge_api = any(
        path.startswith('crates/ubaa_flutter_bridge/src/api/')
        or path.startswith('packages/ubaa_bindings/lib/src/rust/')
        or path in {
            'packages/ubaa_bindings/flutter_rust_bridge.yaml',
            'packages/ubaa_app/lib/src/bridge/contract_version.dart',
            'scripts/check/structure/contract_shape.py',
            'scripts/check/structure/bridge_shape.dart',
        }
        for path in paths
    )
    cli_api = bool({
        'docs/contracts/cli-json.schema.json',
        'crates/ubaa_command/src/io/schema.rs',
        'scripts/check/structure/contract_shape.py',
    }.intersection(paths))
    cargo_lock = docs or shell or 'justfile' in paths or any(
        path.startswith('.github/workflows/') for path in paths
    )
    return {
        'rust': rust,
        'dart': dart,
        'existing_dart': existing_dart,
        'prod_dart': prod_dart,
        'dart_guard': dart_guard,
        'shell': shell,
        'docs': docs,
        'source': source,
        'bridge_api': bridge_api,
        'cli_api': cli_api,
        'cargo_lock': cargo_lock,
    }


def build_plan(
    root: Path,
    mode: str,
    paths: list[str],
    base: str | None,
) -> list[tuple[str, list[str], dict[str, str]]]:
    flags = classify_paths(root, paths)
    base_env = {'UBAA_STRUCTURE_BASE': base} if base else {}
    steps: list[tuple[str, list[str], dict[str, str]]] = [
        ('sensitive', ['just', 'check-sensitive'], {}),
        ('diff-check', ['git', 'diff', '--check'], {}),
        ('diff-cached-check', ['git', 'diff', '--cached', '--check'], {}),
    ]
    if flags['source'] or flags['rust'] or flags['dart']:
        steps.append(('structure-source', ['just', 'structure-source-check'], base_env))
    if flags['rust']:
        steps.append(('cli-guard', [sys.executable, 'scripts/check/structure/cli_guard.py'], {}))
        steps.append(('rust-fmt', ['cargo', 'fmt', '--all', '--', '--check'], {}))
    existing_dart: list[str] = flags['existing_dart']  # type: ignore[assignment]
    if mode == 'commit' and existing_dart:
        steps.append((
            'dart-fmt',
            [
                sys.executable,
                'scripts/lib/toolchain.py',
                'dart',
                'format',
                '--output=none',
                '--set-exit-if-changed',
                *existing_dart,
            ],
            {},
        ))
    if flags['dart_guard']:
        steps.append(('dart-guard', [sys.executable, 'scripts/check/structure/dart_guard.py'], base_env))
    if flags['shell']:
        steps.append(('shell-check', ['just', 'shell-check'], {}))
    if flags['docs']:
        steps.append(('docs-link-check', ['just', 'docs-link-check'], {}))
    if flags['cargo_lock']:
        steps.append(('cargo-lock-check', ['just', 'cargo-lock-check'], {}))
    if flags['bridge_api'] or flags['cli_api']:
        steps.append(('contract-version-check', ['just', 'contract-version-check'], {}))
    if flags['bridge_api']:
        steps.append((
            'bridge-contract',
            [sys.executable, 'scripts/check/structure/contract_shape.py', 'bridge'],
            base_env,
        ))
    if flags['cli_api']:
        steps.append((
            'cli-contract',
            [sys.executable, 'scripts/check/structure/contract_shape.py', 'cli'],
            base_env,
        ))

    if mode == 'push':
        if flags['rust']:
            steps.append((
                'rust-guard',
                [sys.executable, 'scripts/check/structure/rust_guard.py', '--clippy'],
                base_env,
            ))
        if flags['dart'] or any(path.startswith(SHARED_RUNTIME) for path in paths):
            steps.append(('flutter-analyze', ['bash', 'scripts/check/flutter-workspace.sh', 'analyze'], {}))
    return steps


def _run_step(
    name: str,
    command: list[str],
    extra_env: dict[str, str],
    root: Path,
    *,
    fail_fast: bool = False,
    runner=None,
) -> int:
    import os

    env = os.environ.copy()
    env.update(extra_env)
    if runner is not None:
        return runner(command, root, env)
    if name == 'structure-source' and command == ['just', 'structure-source-check'] and not fail_fast:
        substeps = (
            (['bash', './scripts/check/layout.sh'], {}),
            ([sys.executable, 'scripts/check/directory_names.py'], {'PYTHONDONTWRITEBYTECODE': '1'}),
            (['bash', 'scripts/tools/python.sh', 'scripts/check/module_graph.py'], {}),
        )
        first_rc = 0
        for subcmd, subenv in substeps:
            merged_env = dict(env)
            merged_env.update(subenv)
            rc = subprocess.run(subcmd, cwd=root, env=merged_env, check=False).returncode
            if rc != 0 and first_rc == 0:
                first_rc = rc
        return first_rc
    return subprocess.run(command, cwd=root, env=env, check=False).returncode


def run_steps(
    steps: list[tuple[str, list[str], dict[str, str]]],
    root: Path,
    mode: str,
    *,
    fail_fast: bool = False,
    runner=None,
) -> int:
    failed: list[tuple[str, int]] = []
    for name, command, extra_env in steps:
        print(f'[check-fast:{mode}] {name}', flush=True)
        rc = _run_step(
            name,
            command,
            extra_env,
            root,
            fail_fast=fail_fast,
            runner=runner,
        )
        if rc != 0:
            print(f'[check-fast:{mode}] 失败：{name}（退出码 {rc}）', file=sys.stderr, flush=True)
            if fail_fast:
                return rc
            failed.append((name, rc))
    if failed:
        summary = ', '.join(f'{name}({rc})' for name, rc in failed)
        print(f'[check-fast:{mode}] 汇总失败（{len(failed)}/{len(steps)} 项）：{summary}', file=sys.stderr)
        return failed[0][1]
    print(f'[check-fast:{mode}] 全部通过（{len(steps)} 项）')
    return 0


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('mode', nargs='?', default='commit', choices=('commit', 'push'))
    parser.add_argument('--base', default=None, help='显式比较基线提交或引用')
    parser.add_argument('--plan', action='store_true', help='只输出计划执行的步骤，不运行')
    parser.add_argument('--fail-fast', action='store_true', help='遇到首个失败步骤立即中止（默认跑完所有检查并汇总）')
    parser.add_argument('--root', type=Path, default=ROOT)
    args = parser.parse_args(argv)

    root = args.root.resolve()
    paths, base = collect_changed_paths(root, args.mode, args.base)
    steps = build_plan(root, args.mode, paths, base)
    if args.plan:
        for name, command, _ in steps:
            print(f'{name}: {" ".join(command)}')
        return 0

    return run_steps(steps, root, args.mode, fail_fast=args.fail_fast)


if __name__ == '__main__':
    raise SystemExit(main())
