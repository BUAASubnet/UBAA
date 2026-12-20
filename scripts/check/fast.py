#!/usr/bin/env python3
"""本地提交与推送前的快检门禁：只按改动域运行敏感扫描、格式化、合同版本与静态分析，不跑全量单测或原生构建。"""
import argparse
from pathlib import Path
import subprocess
import sys

sys.dont_write_bytecode = True
sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'lib'))
from repo import ROOT
from rust_workspace import SHARED_RUNTIME, VAULT_NATIVE, members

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


def collect_changed_paths(root: Path, mode: str, base: str | None) -> list[str]:
    paths: set[str] = set()
    paths.update(_git_lines(root, ['diff', '--cached', '--name-only', '-z']))
    paths.update(_git_lines(root, ['diff', '--name-only', '-z']))
    paths.update(_git_lines(root, ['ls-files', '--others', '--exclude-standard', '-z']))

    effective_base = resolve_base(root, base) if (mode == 'push' or base or not paths) else None
    if effective_base:
        paths.update(_git_lines(root, ['diff', '--name-only', '-z', f'{effective_base}..HEAD']))
    return sorted(paths)


def rust_input(path: str) -> bool:
    return path.endswith('.rs') or Path(path).name in RUST_MANIFESTS or path.startswith(VAULT_NATIVE)


def classify_paths(root: Path, paths: list[str]) -> dict[str, object]:
    rust = any(map(rust_input, paths))
    existing_dart = [
        path for path in paths
        if path.endswith('.dart')
        and not path.startswith(FROZEN_PREFIX)
        and (root / path).is_file()
    ]
    dart = bool(existing_dart) or any(
        path.endswith('.dart') or Path(path).name in DART_MANIFESTS for path in paths
    )
    shell = any(
        (path.endswith('.sh') and not path.startswith(FROZEN_PREFIX))
        or path.startswith('.githooks/')
        for path in paths
    )
    docs = any(path.endswith('.md') for path in paths)
    bridge_api = any(
        path.startswith('crates/ubaa_flutter_bridge/src/api/')
        or path.startswith('packages/ubaa_bindings/lib/src/rust/')
        or path in {
            'packages/ubaa_bindings/flutter_rust_bridge.yaml',
            'packages/ubaa_app/lib/src/bridge/contract_version.dart',
        }
        for path in paths
    )
    cli_api = bool({
        'docs/contracts/cli-json.schema.json',
        'crates/ubaa_command/src/io/schema.rs',
    }.intersection(paths))
    return {
        'rust': rust,
        'dart': dart,
        'existing_dart': existing_dart,
        'shell': shell,
        'docs': docs,
        'bridge_api': bridge_api,
        'cli_api': cli_api,
    }


def clippy_scope(root: Path, paths: list[str]) -> list[str]:
    if {'Cargo.toml', 'Cargo.lock', 'rust-toolchain.toml'}.intersection(paths):
        return ['--workspace']
    inputs = [root / path for path in paths if rust_input(path)]
    try:
        workspace_members = members(root)
    except subprocess.CalledProcessError:
        return ['--workspace']
    crates = [name for name, package in workspace_members.items()
              if any(path.is_relative_to(Path(package['manifest_path']).parent) for path in inputs)]
    return [argument for name in sorted(crates) for argument in ('-p', name)]


def build_plan(
    root: Path,
    mode: str,
    paths: list[str],
) -> list[tuple[str, list[str], dict[str, str]]]:
    flags = classify_paths(root, paths)
    steps: list[tuple[str, list[str], dict[str, str]]] = [
        ('sensitive', [sys.executable, 'scripts/check/sensitive.py'], {}),
        ('diff-check', ['git', 'diff', '--check'], {}),
        ('diff-cached-check', ['git', 'diff', '--cached', '--check'], {}),
    ]
    if flags['rust']:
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
    if flags['shell']:
        steps.append(('shell-check', ['bash', 'scripts/check/shell.sh', 'lenient'], {}))
    if flags['docs']:
        steps.append(('docs-link-check', [sys.executable, 'scripts/check/docs_links.py'], {}))
    if flags['bridge_api'] or flags['cli_api']:
        steps.append(('contract-version-check', ['bash', 'scripts/check/contract-versions.sh'], {}))

    if mode == 'push':
        if flags['rust'] and (scope := clippy_scope(root, paths)):
            feature_flags = ['--all-features'] if scope[0] == '-p' else []
            steps.append((
                'rust-clippy',
                [
                    'cargo',
                    'clippy',
                    '--locked',
                    *scope,
                    '--all-targets',
                    *feature_flags,
                    '--keep-going',
                    '--',
                    '-D',
                    'warnings',
                ],
                {},
            ))
        if flags['dart'] or any(path.startswith(SHARED_RUNTIME) for path in paths):
            steps.append(('flutter-analyze', ['bash', 'scripts/check/flutter-workspace.sh', 'analyze'], {}))
    return steps


def _run_step(
    command: list[str],
    extra_env: dict[str, str],
    root: Path,
    *,
    runner=None,
) -> int:
    import os

    env = os.environ.copy()
    env.update(extra_env)
    if runner is not None:
        return runner(command, root, env)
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
            command,
            extra_env,
            root,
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
    paths = collect_changed_paths(root, args.mode, args.base)
    steps = build_plan(root, args.mode, paths)
    if args.plan:
        for name, command, _ in steps:
            print(f'{name}: {" ".join(command)}')
        return 0

    return run_steps(steps, root, args.mode, fail_fast=args.fail_fast)


if __name__ == '__main__':
    raise SystemExit(main())
