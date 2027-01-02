#!/usr/bin/env python3
"""按工作区依赖和改动路径选择本地验收与 CI 作业。"""
import argparse
import json
import os
from pathlib import Path
import subprocess
import sys

sys.dont_write_bytecode = True
sys.path.insert(0, str(Path(__file__).resolve().parents[2] / 'lib'))
from packages import DART_MANIFESTS, related_packages, workspace_packages
from repo import ROOT
from rust_workspace import CLI_SCHEMA, RUST_MANIFESTS, affected, members
from source_files import changed_files, handwritten_paths

PACKAGES = workspace_packages()
CRATES = members(ROOT)
RUST_DIRS = {name: data['manifest_path'].parent.relative_to(ROOT).as_posix() + '/' for name, data in CRATES.items()}
BRIDGE = RUST_DIRS['ubaa_flutter_bridge']
CORE, BRIDGE_SRC = RUST_DIRS['ubaa-core'] + 'src/', BRIDGE + 'src/'
BINDINGS, HOST = PACKAGES['ubaa_bindings'] + '/', PACKAGES['ubaa_flutter'] + '/'
GENERATED = (BRIDGE_SRC + 'frb_generated.rs', BINDINGS + 'lib/src/rust/')
FRB_CONFIG = BINDINGS + 'flutter_rust_bridge.yaml'
CODEGEN_INPUTS = RUST_MANIFESTS | {
    BRIDGE + 'Cargo.toml', BRIDGE_SRC + 'lib.rs', BRIDGE_SRC + 'api.rs', FRB_CONFIG, BINDINGS + 'pubspec.yaml',
    'scripts/tools/versions.env', 'scripts/check/flutter-codegen.sh', 'scripts/lib/native_bindings.py',
    'scripts/check/ci/plan.py', 'scripts/check/ci/changes.py', '.github/workflows/frb-codegen.yml',
}
MATRIX = json.loads(Path(__file__).with_name('native_matrix.json').read_text())
NATIVE_DIRS = {row['platform']: row['platform'].split('-')[0] for row in MATRIX}
NATIVE_PARTS = {*NATIVE_DIRS.values(), 'ohos', 'native', 'cargokit'}
CHANNEL_SOURCES = (*(HOST + platform + '/' for platform in NATIVE_DIRS.values()), 'apps/ubaa_ohos/ohos/')
NATIVE_SOURCE_SUFFIXES = {'.kt', '.java', '.swift', '.m', '.mm', '.c', '.cc', '.cpp', '.h', '.hpp', '.ets'}

CARGOKIT_INPUTS = (BINDINGS + 'cargokit/', BRIDGE + 'cargokit.yaml',
                   'rust-toolchain.toml', 'scripts/tools/versions.env')
SHARED_NATIVE = (*CARGOKIT_INPUTS, '.github/actions/flutter/', '.github/actions/rust_cache/',
                 '.github/workflows/flutter-platforms.yml', 'scripts/build/flutter.sh',
                 'scripts/check/ci/native_matrix.json', 'scripts/bootstrap/flutter.sh',
                 'scripts/check/flutter-toolchains.sh', 'scripts/release/verify-flutter-artifact.sh')
PLATFORM_INPUTS = {
    platform: (HOST + directory + '/', BINDINGS + directory + '/')
    for platform, directory in NATIVE_DIRS.items()
}
PLATFORM_INPUTS['android-apk'] = (*PLATFORM_INPUTS['android-apk'], '.github/actions/android_setup/')
PLATFORM_INPUTS['ohos'] = ('apps/ubaa_ohos/', BINDINGS + 'ohos/', 'scripts/bootstrap/ohos.sh', 'scripts/build/ohos.sh', '.github/actions/ohos_setup/')
HOST_PACKAGES = related_packages(ROOT, PACKAGES, {'ubaa_flutter'}, consumers=False)
SMOKE_INPUTS = (
    *(RUST_DIRS[name] for name in affected(CRATES, {'ubaa_flutter_bridge'}, consumers=False)),
    'Cargo.toml', 'Cargo.lock', FRB_CONFIG, 'pubspec.yaml', 'pubspec.lock',
    *(f'{PACKAGES[name]}/{relative}' for name in HOST_PACKAGES
      for relative in ('lib/', 'assets/', 'pubspec.yaml')),
)


def ohos_plugin(path):
    return path.startswith('packages/') and path.split('/')[1].endswith('_ohos')


def build_targets(paths):
    if paths is None:
        return sorted(PLATFORM_INPUTS)
    targets = set()
    for path in paths:
        if test_input(path) or path.endswith('.md'):
            continue
        if path.startswith(SHARED_NATIVE):
            return sorted(PLATFORM_INPUTS)
        if path == 'scripts/build/command.py':
            targets.update(('linux', 'macos', 'windows'))
        elif ohos_plugin(path):
            targets.add('ohos')
        elif path.startswith(SMOKE_INPUTS):
            targets.add('linux')
        else:
            targets.update(name for name, inputs in PLATFORM_INPUTS.items() if path.startswith(inputs))
    return sorted(targets)


def unowned_platform_sources(root):
    return [source for source in handwritten_paths(root)
            if (parts := Path(source).parts)[0] in {'apps', 'packages'}
            and not test_input(source)
            and len(parts) >= 4 and parts[2] in NATIVE_PARTS and not build_targets([source])]


def native_matrix(targets):
    return {'include': [row for row in MATRIX if row['platform'] in targets]}


def test_input(path):
    return 'tests' in Path(path).parts or Path(path).name == 'tests.rs' or path.endswith('_tests.rs')


def codegen_required(paths):
    return paths is None or any(path in CODEGEN_INPUTS or path.startswith(GENERATED) or
        (path.startswith(BRIDGE_SRC + 'api/') and path.endswith('.rs') and not test_input(path)) for path in paths)


def flutter_packages(paths):
    if DART_MANIFESTS.intersection(paths):
        return list(PACKAGES)
    seeds = {name for name, directory in PACKAGES.items() if any(path.startswith(directory + '/') for path in paths)}
    for path in paths:
        if (path.startswith((CORE, BRIDGE_SRC)) and path.endswith('.rs') and not test_input(path)
                and not path.startswith(GENERATED)) or (path.startswith(CHANNEL_SOURCES) and Path(path).suffix in NATIVE_SOURCE_SUFFIXES):
            seeds.add('ubaa_app')
    selected = related_packages(ROOT, PACKAGES, seeds) if seeds else set()
    return [name for name in PACKAGES if name in selected]


SCRIPT_DIRS = ('scripts/', '.github/', '.githooks/')
SCRIPT_ONLY = {'scripts/check/docs_links.py', 'scripts/release/site-images.sh', '.github/workflows/docs.yml',
               '.github/workflows/app-content.yml'}
SERVICE = ('services/app_service/', 'docs/contracts/', 'docs/site/announcements/', 'fixtures/app_service/',
           'scripts/check/app_service/', 'scripts/tests/app_service/', 'scripts/release/app_service/',
           'scripts/release/app_service_dashboard.py', CORE + 'app_service/')
SITE = {'package.json', 'package-lock.json', 'docs/site/package.json', 'docs/site/package-lock.json',
        'scripts/check/app_service/content.mjs', 'services/app_service/src/version.mjs'}
RUST_INPUTS = RUST_MANIFESTS | {'rustfmt.toml', 'deny.toml'}
VERSION_FILES = RUST_MANIFESTS | DART_MANIFESTS | {'version.toml', 'cargokit.yaml', 'Podfile.lock',
                                                 'oh-package.json5', 'app.json5', 'build.gradle'}
KNOWN_DIRS = (*SCRIPT_DIRS, *RUST_DIRS.values(), *(path + '/' for path in PACKAGES.values()),
              'apps/ubaa_ohos/', 'docs/', 'fixtures/', 'services/app_service/', '.cargo/')
KNOWN_FILES = RUST_INPUTS | DART_MANIFESTS | SITE | {'justfile', 'version.toml', '.env.example'}


def select(paths, *, local=False):
    full = paths is None
    paths = paths or []
    scripts = [path for path in paths if path == 'justfile' or (path.startswith(SCRIPT_DIRS) and not path.endswith('.md'))]
    shared = full or (not local and any(path not in SCRIPT_ONLY and not path.startswith(
        ('scripts/live/', '.github/workflows/release')) for path in scripts))
    if local:
        paths = [path for path in paths if not path.endswith('.md') or path.startswith('docs/')]
    packages = list(PACKAGES) if shared else flutter_packages(paths)
    cargokit = shared or any(path.startswith(CARGOKIT_INPUTS) for path in paths)
    targets = build_targets(None if full else paths)
    crates = {name for name, folder in RUST_DIRS.items() if any(path.startswith(folder) for path in paths)}
    workspace = bool(RUST_INPUTS.intersection(paths)) or any(path.startswith(('.cargo/', 'fixtures/')) for path in paths)
    rust = shared or workspace or bool(crates) or any(path.startswith(('crates/', 'tools/')) for path in paths)
    worker = shared or bool(SITE.intersection(paths)) or any(path.startswith(SERVICE) for path in paths)
    result = {'rust': rust, 'flutter': cargokit or bool(packages) or any(path.startswith(('apps/', 'packages/')) for path in paths),
              'flutter_packages': packages, 'build_targets': targets, 'codegen': full or codegen_required(paths),
              'cargokit': cargokit, 'worker': worker}
    if local:
        result.update(scripts=bool(scripts) or CLI_SCHEMA in paths, crates=[] if workspace else affected(CRATES, crates))
    return result


def ci_paths():
    base = os.environ.get('BASE_SHA', '')
    if base.strip('0'):
        return changed_files(ROOT, (base, 'HEAD'), worktree=False)[0]


ACCOUNT_STORAGE = {
    f"{PACKAGES['ubaa_app']}/lib/src/platform/{name}.dart"
    for name in ('secure_storage', 'account_secret_box', 'local_account_store', 'storage_cutover', 'device_preferences')
}


def native_checks(paths):
    host = {'darwin': 'macos', 'win32': 'windows'}.get(sys.platform, 'linux')
    suites = set()
    for path in paths:
        if path.endswith('.md') or test_input(path) or path.startswith(GENERATED) or '/ohos/' in path:
            continue
        platforms = set(Path(path).parts) & set(NATIVE_DIRS.values())
        if path.startswith((BRIDGE_SRC, BINDINGS, HOST + 'integration_test/')) or (path.startswith(HOST) and platforms):
            suites.update(('ci', platform) for platform in platforms or {host})
        if (path in ACCOUNT_STORAGE or '/credentials/' in path or path.startswith(CORE + 'session/')
                or (path.startswith(CHANNEL_SOURCES) and ('/notifications/' in path or path.endswith('/NotificationGrantStore.swift')))):
            suites.add(('platform/credentials/material_test.dart', host))
    return [['just', 'integration-test', f'suite={suite}', f'platform={platform}'] for suite, platform in sorted(suites)]


def local_plan(paths, mode, removed=False):
    full = mode == 'full' or any(path not in KNOWN_FILES and not path.startswith(KNOWN_DIRS)
                                 and not path.endswith('.md') and not ohos_plugin(path) for path in paths)
    selected = select(None if full else paths, local=True)
    commands = [['just', 'check-sensitive'], ['git', 'diff', '--check']]
    notes = []
    if selected['worker'] or any(path.startswith('docs/site/.vitepress/') for path in paths):
        commands.append(['just', 'app-service-content-check'])
    if selected['worker']:
        commands.append(['just', 'app-service-check'])
    native = [['just', 'integration-test']] if full else native_checks(paths)
    domains = {'auth', 'session', 'storage', 'store', 'cache', 'transport', 'routing', 'write', 'bridge', 'vault'}
    risk = bool(native) or any(not test_input(path) and not path.endswith('.md') and (
        path.endswith(('.lock', '.entitlements', '_write.rs')) or domains.intersection(Path(path).with_suffix('').parts)
        or path.startswith(('scripts/live/', 'scripts/release/platforms/'))) for path in paths)
    if full:
        commands.append(['just', 'check-strict'])
    else:
        if selected['rust']:
            commands.append(['just', 'check', *selected['crates']])
            if risk:
                commands.append(['just', 'check-risk', *selected['crates']])
        if selected['scripts']:
            commands.append(['just', 'script-check', 'scoped'])
        if removed or any(path.endswith('.md') for path in paths):
            commands.append(['just', 'docs-link-check'])
        if any(path.endswith(('privacy-policy.md', 'bundled_policy.dart', 'privacy_policy.py')) for path in paths):
            commands.append(['just', 'privacy-policy-check'])
        if any(Path(path).name in VERSION_FILES or path.endswith(('.podspec', 'version.py')) for path in paths):
            commands.append(['just', 'version-check'])
        if selected['scripts'] or any(Path(path).name in VERSION_FILES for path in paths):
            commands.append(['just', 'tool-version-check'])
        if any(path.startswith(('scripts/live/', 'scripts/lib/')) for path in paths):
            commands.append(['bash', './scripts/tests/live-launchers.sh'])
        if any(path == 'justfile' or path.startswith(('scripts/build/', 'scripts/release/', 'scripts/check/')) for path in paths):
            commands.append(['bash', './scripts/tests/maintenance-gates.sh'])
    if selected['flutter_packages']:
        commands.append(['bash', 'scripts/check/flutter-workspace.sh', 'check', *selected['flutter_packages']])
    commands.extend(native)
    if selected['codegen']:
        commands.append(['env', 'CARGO_INCREMENTAL=0', 'CARGO_BUILD_JOBS=1', 'just', 'flutter-codegen-check'])
    if SITE.intersection(paths) or any(path.startswith(('docs/site/', 'docs/contracts/')) for path in paths):
        commands.append(['npm', 'run', 'docs:build'])
    if 'ohos' in selected['build_targets']:
        notes.append('OHOS 还需运行 just ohos-check 并在设备上验证。')
    return {'级别': 'full' if full else 'L1+' if risk else 'L1', '改动': paths, '命令': commands, '专项说明': notes}


def run_plan():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--base', default='')
    parser.add_argument('--mode', choices=('commit', 'full'), default='commit')
    parser.add_argument('--run', action='store_true')
    args = parser.parse_args(sys.argv[2:])
    paths, removed = changed_files(ROOT, base=args.base)
    if not paths and args.mode != 'full':
        print('没有待检查改动；检查已提交分支时请传入 --base。')
        return
    plan = local_plan(paths, args.mode, removed)
    print(json.dumps(plan, ensure_ascii=False, indent=2), flush=True)
    if args.run:
        for command in plan['命令']:
            subprocess.run(command, cwd=ROOT, check=True)


def main():
    if sys.argv[1:2] == ['plan']:
        return run_plan()
    if sys.argv[1:] == ['check-build-inputs']:
        unowned = unowned_platform_sources(ROOT)
        if unowned:
            raise SystemExit('X2 平台手写源码缺少构建目标\n' + '\n'.join(unowned))
        print('X2 构建输入闭合检查通过')
        return
    if sys.argv[1:] == ['native-matrix']:
        targets = json.loads(raw) if (raw := os.environ.get('BUILD_TARGETS')) else build_targets(None)
        values = {'matrix': native_matrix(targets), 'ohos': 'ohos' in targets}
        if not os.environ.get('GITHUB_OUTPUT'):
            return print(json.dumps(values['matrix'], separators=(',', ':')))
    else:
        values = select(ci_paths())
    with Path(os.environ['GITHUB_OUTPUT']).open('a') as output:
        for key, value in values.items():
            output.write(f'{key}={json.dumps(value, separators=(",", ":"))}\n')


if __name__ == '__main__':
    main()
