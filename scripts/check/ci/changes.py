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
from rust_workspace import DESKTOP_CRATES, RUNTIME, SHARED_RUNTIME, UX_COMMAND_INPUTS, VAULT_NATIVE_INPUTS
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

RUST_BUILD_INPUTS = (
    'Cargo.toml', 'Cargo.lock', 'rust-toolchain.toml', 'version.toml',
    'crates/ubaa_core/', *SHARED_RUNTIME,
    'justfile', 'scripts/lib/', 'scripts/tools/versions.env',
    '.github/actions/toolchain/', '.github/actions/versions/',
    '.github/workflows/flutter-platforms.yml', 'scripts/check/ci/changes.py',
    'scripts/check/ci/native_matrix.json',
)
COMMON_BUILD_INPUTS = (
    *RUST_BUILD_INPUTS, *NATIVE_RUST_CRATES, 'packages/ubaa_bindings/flutter_rust_bridge.yaml',
)
OFFICIAL_TOOLCHAIN_INPUTS = (
    *sorted(FLUTTER_WORKSPACE_INPUTS), 'scripts/bootstrap/flutter.sh',
    'scripts/check/flutter-workspace.sh', 'scripts/check/flutter-toolchains.sh',
    '.github/actions/flutter/',
)


def dart_inputs(packages):
    return tuple(f'{PACKAGES[package]}/{relative}' for package in packages
                 for relative in ('lib/', 'assets/', 'pubspec.yaml', 'analysis_options.yaml'))


SHARED_DART_INPUTS = dart_inputs(('ubaa_app', 'ubaa_domain', 'ubaa_platform', 'ubaa_bindings'))
GUI_INPUTS = (*SHARED_DART_INPUTS, *dart_inputs(('ubaa_host', 'ubaa_ui')))
PLUGIN_BUILD_INPUTS = ('packages/ubaa_bindings/cargokit/',)
CARGOKIT_INPUTS = (*PLUGIN_BUILD_INPUTS, 'crates/ubaa_flutter_bridge/cargokit.yaml',
                  'rust-toolchain.toml', 'scripts/tools/versions.env')
OFFICIAL_GUI_INPUTS = (
    *COMMON_BUILD_INPUTS, *OFFICIAL_TOOLCHAIN_INPUTS, *GUI_INPUTS,
    *dart_inputs(('ubaa_flutter',)), 'apps/ubaa_flutter/.metadata',
    *PLUGIN_BUILD_INPUTS, 'scripts/build/flutter.sh',
    'scripts/release/verify-flutter-artifact.sh',
)
CLI_INPUTS = (
    *RUST_BUILD_INPUTS, 'crates/ubaa_command/', 'crates/ubaa_tools/',
    'packages/ubaa_platform/native/linux/', 'scripts/build/command.py',
    'scripts/tests/platform/desktop_command.py',
)
BUILD_INPUTS = {
    **{platform: (*OFFICIAL_GUI_INPUTS, f'apps/ubaa_flutter/{directory}/',
                  f'packages/ubaa_bindings/{directory}/')
       for platform, directory in NATIVE_DIRS.items()},
    'cli': CLI_INPUTS,
    'ohos': (*COMMON_BUILD_INPUTS, *GUI_INPUTS, *PLUGIN_BUILD_INPUTS, *OHOS, 'scripts/bootstrap/ohos.sh',
             'scripts/build/ohos.sh', 'scripts/check/flutter-toolchains.sh',
             'scripts/tests/secure-storage-ohos.sh', 'scripts/tests/platform-plugins-ohos.sh'),
}
for desktop in ('macos', 'windows'):
    BUILD_INPUTS[desktop] += ('crates/ubaa_command/', 'scripts/build/command.py', 'scripts/tests/platform/desktop_command.py')
BUILD_INPUTS['macos'] += ('apps/ubaa_flutter/integration_test/',)
BUILD_INPUTS['linux-bundle'] = (*BUILD_INPUTS['linux'], *CLI_INPUTS,
                                'scripts/tests/linux-secure-storage.sh')


def build_targets(paths):
    if paths is None:
        return sorted(BUILD_INPUTS)
    paths = set(paths)
    return sorted(target for target, inputs in BUILD_INPUTS.items() if any(
        any(path.startswith(entry) for path in paths) if entry.endswith('/') else entry in paths
        for entry in inputs
    ))


def unowned_platform_sources(root):
    return [source for source in handwritten_paths(root)
            if (parts := Path(source).parts)[0] in {'apps', 'packages'}
            and len(parts) >= 4 and parts[2] in NATIVE_PARTS and not build_targets([source])]


def native_matrix(targets):
    rows = json.loads(Path(__file__).with_name('native_matrix.json').read_text())
    platforms = set(targets)
    if platforms & {'cli', 'linux-bundle'}:
        platforms.add('linux')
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
    try:
        selected = dependents(ROOT, seeds) if seeds else set()
    except (OSError, ValueError):
        return list(PACKAGES)
    return [name for name in PACKAGES if name in selected]


def select(paths):
    if paths is None:
        return {'rust': True, 'desktop_rust_only': False, 'flutter': True, 'flutter_packages': list(PACKAGES),
                'worker': True, 'build_targets': build_targets(None), 'codegen': True, 'cargokit': True}
    shared = any(path.startswith(('.github/', 'scripts/')) or path == 'justfile' for path in paths)
    packages = flutter_packages(paths, shared)
    cargokit = shared or any(path.startswith(CARGOKIT_INPUTS) for path in paths)
    codegen = codegen_required(paths)
    # 未知范围或依赖解析失败时生成检查会保守开启，此时也保留原有 FFI 验收。
    desktop_only = (bool(paths) and not codegen and not UX_COMMAND_INPUTS.intersection(paths)
                    and all(path.startswith((*DESKTOP_CRATES, RUNTIME)) and not path.startswith(SHARED_RUNTIME)
                            for path in paths))
    return {
        'desktop_rust_only': desktop_only,
        'rust': shared or any(path in VAULT_NATIVE_INPUTS or
                             path.startswith(('crates/', 'tools/', 'fixtures/', '.cargo/')) or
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
                               path in {'package.json', 'package-lock.json'} for path in paths),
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
