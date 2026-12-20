#!/usr/bin/env python3
"""按改动选择开发 CI 的检查。"""
import json
import os
import sys
from pathlib import Path

sys.dont_write_bytecode = True
sys.path[:0] = [str(Path(__file__).resolve().parent), str(Path(__file__).resolve().parents[1])]
from changed_checks import (BRIDGE_SRC, CORE, NATIVE_PARTS, NATIVE_RUST_CRATES, OHOS, PACKAGES, dependents,
                            generated_binding_input, git_paths, rust_test_input)
from plan import codegen_required
from repo import ROOT
from rust_workspace import DESKTOP_CRATES, SHARED_RUNTIME, UX_COMMAND_INPUTS
from source_files import handwritten_paths


FLUTTER_WORKSPACE_INPUTS = {'pubspec.yaml', 'pubspec.lock', 'analysis_options.yaml'}
NATIVE_DIRS = {
    'android-apk': 'android', 'ios-simulator': 'ios', 'linux': 'linux',
    'macos': 'macos', 'windows': 'windows',
}
REASON_SOURCES = (CORE, BRIDGE_SRC)
CHANNEL_SOURCES = (
    *(f'apps/ubaa_flutter/{platform}/' for platform in NATIVE_DIRS.values()),
    'apps/ubaa_ohos/ohos/',
)
NATIVE_SOURCE_SUFFIXES = {'.kt', '.java', '.swift', '.m', '.mm', '.c', '.cc', '.cpp', '.h', '.hpp', '.ets'}

CARGOKIT_INPUTS = ('packages/ubaa_bindings/cargokit/', 'crates/ubaa_flutter_bridge/cargokit.yaml',
                   'rust-toolchain.toml', 'scripts/tools/versions.env')
SHARED_NATIVE = (*CARGOKIT_INPUTS, '.github/actions/flutter/', '.github/actions/rust_cache/',
                 '.github/workflows/flutter-platforms.yml', 'scripts/build/flutter.sh',
                 'scripts/check/ci/native_matrix.json', 'scripts/bootstrap/flutter.sh',
                 'scripts/check/flutter-toolchains.sh', 'scripts/release/verify-flutter-artifact.sh')
PLATFORM_INPUTS = {
    platform: (f'apps/ubaa_flutter/{directory}/', f'packages/ubaa_bindings/{directory}/')
    for platform, directory in NATIVE_DIRS.items()
}
PLATFORM_INPUTS['android-apk'] = (*PLATFORM_INPUTS['android-apk'], '.github/actions/android_setup/')
PLATFORM_INPUTS['ohos'] = (*OHOS, 'scripts/bootstrap/ohos.sh', 'scripts/build/ohos.sh', '.github/actions/ohos_setup/')
SMOKE_INPUTS = (
    *NATIVE_RUST_CRATES, *SHARED_RUNTIME, 'crates/ubaa_command/', 'Cargo.toml', 'Cargo.lock',
    'packages/ubaa_bindings/flutter_rust_bridge.yaml', 'pubspec.yaml', 'pubspec.lock',
    *(f'{directory}/{relative}' for name, directory in PACKAGES.items() if name != 'ubaa_test_support'
      for relative in ('lib/', 'assets/', 'pubspec.yaml')),
)


def build_targets(paths):
    if paths is None:
        return sorted(PLATFORM_INPUTS)
    targets = set()
    for path in paths:
        if path in UX_COMMAND_INPUTS or rust_test_input(path) or path.endswith('.md'):
            continue
        if path.startswith(SHARED_NATIVE):
            return sorted(PLATFORM_INPUTS)
        if path == 'scripts/build/command.py':
            targets.update(('linux', 'macos', 'windows'))
        elif path.startswith(SMOKE_INPUTS):
            targets.add('linux')
        else:
            targets.update(name for name, inputs in PLATFORM_INPUTS.items() if path.startswith(inputs))
    return sorted(targets)


def unowned_platform_sources(root):
    return [source for source in handwritten_paths(root)
            if (parts := Path(source).parts)[0] in {'apps', 'packages'}
            and not rust_test_input(source)
            and len(parts) >= 4 and parts[2] in NATIVE_PARTS and not build_targets([source])]


def native_matrix(targets):
    rows = json.loads(Path(__file__).with_name('native_matrix.json').read_text())
    platforms = set(targets)
    return {'include': [row for row in rows if row['platform'] in platforms]}


def flutter_guard_packages(paths):
    selected = set()
    if any(path.startswith(REASON_SOURCES) and path.endswith('.rs')
           and not rust_test_input(path) and not generated_binding_input(path)
           for path in paths):
        selected.add('ubaa_app')
    if any(path.startswith(CHANNEL_SOURCES) and Path(path).suffix in NATIVE_SOURCE_SUFFIXES
           for path in paths):
        selected.add('ubaa_platform')
    return selected


def flutter_packages(paths, shared):
    if shared or FLUTTER_WORKSPACE_INPUTS.intersection(paths):
        return list(PACKAGES)
    seeds = {name for name, directory in PACKAGES.items()
             if any(path.startswith(directory + '/') for path in paths)}
    seeds.update(flutter_guard_packages(paths))
    if any(path.startswith(SHARED_RUNTIME) for path in paths):
        seeds.add('ubaa_app')
    try:
        selected = dependents(ROOT, seeds) if seeds else set()
    except (OSError, ValueError):
        return list(PACKAGES)
    return [name for name in PACKAGES if name in selected]


def select(paths):
    if paths is None:
        return {'rust': True, 'desktop_rust_only': False, 'flutter': True, 'flutter_packages': list(PACKAGES),
                'worker': True, 'build_targets': build_targets(None), 'codegen': True, 'cargokit': True}
    shared = any(
        path == 'justfile' or (path.startswith(('.github/', 'scripts/'))
        and not path.endswith('.md') and not path.startswith('scripts/live/')
        and path not in {'scripts/check/docs_links.py', 'scripts/release/site-images.sh',
                         '.github/workflows/docs.yml', '.github/workflows/app-content.yml'}
        and not (path.startswith('.github/workflows/release') and path.endswith('.yml')))
        for path in paths
    )
    packages = flutter_packages(paths, shared)
    cargokit = shared or any(path.startswith(CARGOKIT_INPUTS) for path in paths)
    codegen = codegen_required(paths)
    desktop_only = (bool(paths) and not codegen and not UX_COMMAND_INPUTS.intersection(paths)
                    and all(path.startswith(DESKTOP_CRATES)
                            for path in paths))
    return {
        'desktop_rust_only': desktop_only,
        'rust': shared or any(path.startswith(('crates/', 'tools/', 'fixtures/', '.cargo/')) or
                             path in {'Cargo.toml', 'Cargo.lock', 'rust-toolchain.toml',
                                      'rustfmt.toml', 'deny.toml',
                                      'docs/contracts/cli-json.schema.json'} for path in paths),
        'flutter': cargokit or bool(packages) or any(path.startswith(('apps/', 'packages/')) for path in paths),
        'flutter_packages': packages,
        'build_targets': build_targets(paths),
        'codegen': codegen,
        'cargokit': cargokit,
        'worker': shared or any(path.startswith(('services/app_service/', 'docs/contracts/app-service',
                                                 'docs/site/announcements/')) or
                               path in {'package.json', 'package-lock.json',
                                        'docs/site/package.json', 'docs/site/package-lock.json'} for path in paths),
    }


def main():
    if sys.argv[1:] == ['check-build-inputs']:
        unowned = unowned_platform_sources(ROOT)
        if unowned:
            raise SystemExit('X2 平台手写源码缺少构建目标\n' + '\n'.join(unowned))
        print('X2 构建输入闭合检查通过')
        return
    if sys.argv[1:] == ['native-matrix']:
        raw_targets = os.environ.get('BUILD_TARGETS') or ''
        targets = json.loads(raw_targets) if raw_targets else build_targets(None)
        matrix = json.dumps(native_matrix(targets), separators=(',', ':'))
        if output := os.environ.get('GITHUB_OUTPUT'):
            with Path(output).open('a') as stream:
                stream.write(f'matrix={matrix}\n')
                stream.write(f'ohos={json.dumps("ohos" in targets)}\n')
        else:
            print(matrix)
        return
    base = os.environ.get('BASE_SHA', '')
    paths = None
    if base and set(base) != {'0'}:
        paths = git_paths(ROOT, 'diff', '--name-only', '--no-renames', '-z', base, 'HEAD', '--')
    with Path(os.environ['GITHUB_OUTPUT']).open('a') as output:
        for key, value in select(paths).items():
            output.write(f'{key}={json.dumps(value, separators=(",", ":"))}\n')


if __name__ == '__main__':
    main()
