#!/usr/bin/env python3
"""按 Git 改动规划本地确定性检查；未知输入保守执行完整门禁。"""
import argparse
import json
import os
from pathlib import Path
import re
import subprocess
import tomllib

import sys
sys.dont_write_bytecode = True
sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'lib'))
from repo import ROOT, workspace_packages
import rust_workspace
from source_files import classify
PACKAGES = workspace_packages()

CODEGEN = ['env', 'CARGO_INCREMENTAL=0', 'CARGO_BUILD_JOBS=1', 'just', 'flutter-codegen-check']


def git_paths(root, *args):
    output = subprocess.check_output(['git', '-C', str(root), *args], stderr=subprocess.PIPE)
    return {p.decode('utf-8', errors='surrogateescape') for p in output.split(b'\0') if p}


def changed_paths(root, base=''):
    base = base.removeprefix('base=')
    # --no-renames 同时保留移动前后的路径，避免漏掉原模块。
    scopes = [(), ('--cached', 'HEAD')]
    if base:
        revision = subprocess.check_output(
            ['git', '-C', str(root), 'rev-parse', '--verify', '--end-of-options', f'{base}^{{commit}}'],
            text=True, stderr=subprocess.PIPE).strip()
        scopes.append((f'{revision}...HEAD',))
    paths = git_paths(root, 'ls-files', '--others', '--exclude-standard', '-z')
    removed = False
    for scope in scopes:
        output = subprocess.check_output(
            ['git', '-C', str(root), 'diff', '--name-status', '--no-renames', '-z', *scope, '--'],
            stderr=subprocess.PIPE)
        entries = iter(output.split(b'\0')[:-1])
        for status, path in zip(entries, entries, strict=True):
            removed |= status == b'D'
            paths.add(path.decode('utf-8', errors='surrogateescape'))
    return sorted(paths), removed


def dependents(root, seeds):
    # 同时读取 dependencies 与 dev_dependencies，避免漏掉使用生产包的测试消费者。
    owners = {(root / path).resolve(): name for name, path in PACKAGES.items()}
    graph = {}
    for name, path in PACKAGES.items():
        source = (root / path / 'pubspec.yaml').read_text()
        dependencies = set()
        for line in source.splitlines():
            if not re.search(r'\bpath\s*:', line) or re.match(r'^  path:', line):
                continue
            match = re.fullmatch(r' {4,}path:\s*([^\s#]+)\s*(?:#.*)?', line)
            if match is None:
                raise ValueError('无法可靠识别本地依赖，改用完整检查')
            target = (root / path / match[1].strip('\'"')).resolve()
            if target not in owners:
                raise ValueError('发现未登记本地依赖，改用完整检查')
            dependencies.add(owners[target])
        graph[name] = dependencies
    affected = set(seeds)
    while True:
        expanded = affected | {name for name, deps in graph.items() if deps & affected}
        if expanded == affected:
            return affected
        affected = expanded


def previous_reader(root, base=''):
    """读取比较起点的文件内容：有基线时取与 HEAD 的合并基点，否则取 HEAD；读不到返回 None。"""
    base = base.removeprefix('base=')
    revision = 'HEAD'
    if base:
        revision = subprocess.check_output(['git', '-C', str(root), 'merge-base', base, 'HEAD'],
                                           text=True, stderr=subprocess.PIPE).strip()

    def read(path):
        try:
            return subprocess.check_output(['git', '-C', str(root), 'show', f'{revision}:{path}'],
                                           text=True, stderr=subprocess.DEVNULL)
        except subprocess.CalledProcessError:
            return None
    return read


def changes_handwritten_source(root, path, previous):
    absolute = root / path

    def old_content():
        text = previous(path) if previous else None
        return (text or '').encode()

    if absolute.is_file():
        kind = classify(path, absolute.read_bytes)
        if kind == 'generated' and previous is not None:
            text = previous(path)
            return text is not None and classify(path, lambda: text.encode()) == 'handwritten'
        return kind == 'handwritten'
    return classify(path, old_content) == 'handwritten'


BRIDGE = 'ubaa_flutter_bridge'


def bridge_closure(lock_text):
    packages = {}
    for package in tomllib.loads(lock_text)['package']:
        packages.setdefault(package['name'], []).append(package)

    def resolve(dependency):
        name, *rest = dependency.split(' ')
        candidates = packages.get(name, [])
        if rest:
            candidates = [package for package in candidates if package['version'] == rest[0]]
        if len(candidates) != 1:
            raise ValueError('锁文件依赖无法唯一解析')
        return candidates[0]

    closure, stack = {}, [resolve(BRIDGE)]
    while stack:
        package = stack.pop()
        key = (package['name'], package['version'], package.get('source'))
        if key not in closure:
            closure[key] = package.get('checksum')
            stack.extend(resolve(dependency) for dependency in package.get('dependencies', []))
    return closure


def rust_only_manifest(root, path, previous):
    if path == 'tools/core_live/Cargo.toml' or path in rust_workspace.DESKTOP_MANIFESTS:
        return True
    if path not in {'Cargo.lock', 'Cargo.toml'} or previous is None:
        return False
    try:
        old_lock = previous('Cargo.lock')
        new_lock = (root / 'Cargo.lock').read_text()
        if old_lock is None:
            raise ValueError('缺少 Cargo.lock 基线')
        old_closure, new_closure = bridge_closure(old_lock), bridge_closure(new_lock)
        if old_closure != new_closure:
            return False
        if path == 'Cargo.lock':
            return True
        old_text = previous('Cargo.toml')
        if old_text is None:
            raise ValueError('缺少 Cargo.toml 基线')
        old, new = tomllib.loads(old_text), tomllib.loads((root / 'Cargo.toml').read_text())
        old_deps = old.get('workspace', {}).pop('dependencies', {})
        new_deps = new.get('workspace', {}).pop('dependencies', {})
        if old != new:
            return False
        changed = set()
        for name in old_deps.keys() | new_deps.keys():
            if old_deps.get(name) != new_deps.get(name):
                for table in (old_deps, new_deps):
                    entry = table.get(name)
                    changed.add(entry.get('package', name) if isinstance(entry, dict) else name)
        bridge_dependencies = {name for name, _, _ in old_closure} | {name for name, _, _ in new_closure}
        return not (changed & bridge_dependencies)
    except (OSError, ValueError, KeyError, TypeError, tomllib.TOMLDecodeError) as error:
        raise ValueError('无法可靠解析 Rust 依赖') from error


CORE = 'crates/ubaa_core/src/'
BRIDGE_SRC = 'crates/ubaa_flutter_bridge/src/'
BRIDGE_GENERATED = BRIDGE_SRC + 'frb_generated.rs'
PLATFORM_LIB = 'packages/ubaa_platform/lib/'
APP_LIB = 'packages/ubaa_app/lib/src/'
HOST_LIB = 'packages/ubaa_host/lib/src/'
SECURE_STORAGE = (
    *(CORE + path for path in ('session/file_store.rs', 'session/file_safety.rs', 'session/storage.rs',
                               'cache/crypto.rs')),
    *(PLATFORM_LIB + path for path in ('credentials.dart', 'shared_accounts.dart', 'src/credentials.dart',
                                       'src/account_state.dart', 'src/mobile_account_state.dart',
                                       'src/secure_material.dart', 'src/material/')),
)
PROTOCOL = tuple(CORE + path for path in (
    'auth/', 'session/', 'connection/', 'connection.rs', 'connection_codec.rs', 'config.rs',
    'transport/', 'routing/', 'events.rs',
    'internal/route_state/', 'internal/runtime.rs', 'internal/runtime/main_session.rs',
    'internal/runtime/bearer.rs', 'internal/runtime/school_gate.rs', 'internal/runtime/request_batch.rs',
    'ports/reqwest_transport.rs', 'upstream/mod.rs', 'upstream/interactive_auth.rs',
    'facade/auth.rs', 'facade/auth/', 'facade/interactive_auth/', 'facade/required_recovery/',
    'facade/routing.rs', 'facade/routing/', 'facade/write/', 'facade/command_executor.rs',
    'facade/agenda_sync/remote.rs',
))
FFI = (
    *rust_workspace.SHARED_RUNTIME,
    BRIDGE_SRC,
    'packages/ubaa_bindings/lib/ubaa_bindings.dart', 'packages/ubaa_bindings/lib/src/',
    'packages/ubaa_bindings/cargokit/',
    *(f'packages/ubaa_bindings/{platform}/' for platform in ('android', 'ios', 'macos', 'linux', 'windows', 'ohos')),
)
HIGH_RISK = (
    *PROTOCOL, *SECURE_STORAGE, *FFI,
    *(CORE + path for path in (
        'error/', 'repository/', 'cache/files.rs', 'cache/mod.rs', 'cache/store.rs', 'cache/store/', 'cache/profile/mod.rs',
        'internal/sqlite.rs', 'agenda/operations.rs', 'agenda/sqlite.rs', 'agenda/store.rs', 'agenda/sync/',
        'app_service/privacy.rs', 'app_service/queue.rs', 'app_service/sqlite.rs', 'app_service/upload.rs',
        'ports/reqwest_object.rs', 'features/libbook/service.rs', 'features/libbook/crypto.rs',
        'facade/mod.rs', 'facade/client.rs', 'facade/client/app_service.rs', 'facade/client/observation.rs',
        'facade/client/readonly.rs', 'facade/client/operation_control.rs',
        'facade/offline.rs', 'facade/offline/grade_baseline.rs', 'facade/offline/refresh.rs',
        'facade/shared_account/', 'facade/agenda_sync/',
        'facade/academic_cache.rs', 'facade/bykc_cache.rs', 'facade/cgyy_cache.rs',
        'facade/home_cache.rs', 'facade/libbook_cache.rs',
        'facade/ygdk_cache.rs', 'facade/profile_cache/', 'facade/campus/cache.rs',
        'facade/home_cache/', 'facade/ygdk_cache/',
        'facade/sensitive/', 'facade/diagnostic.rs', 'facade/diagnostic/cgyy.rs', 'facade/diagnostic/evaluation.rs',
        'facade/cloud_print/mod.rs',
        'facade/bhpan/mod.rs', 'facade/bhpan/state.rs', 'facade/bhpan/write.rs', 'facade/bhpan/object_upload.rs',
        'facade/bhpan/upload.rs', 'facade/bhpan/versions.rs', 'facade/bhpan/download_file.rs',
    )),
    *(APP_LIB + path for path in (
        'session/', 'store/',
        'bridge/live_bridge_adapter.dart', 'bridge/live_bridge_reads.dart',
        'bridge/live_bridge_dynamic_reads.dart', 'bridge/live_bridge_writes.dart',
        'bridge/live_bridge_interactive_login.dart',
        'bridge/agenda/live_agenda_backend.dart', 'write/',
    )),
    *(HOST_LIB + path for path in (
        'session_bindings.dart', 'local_data.dart',
        'coordinators/login_presenter.dart', 'coordinators/schedule_widgets.dart',
    )),
    PLATFORM_LIB + 'src/infrastructure/network_monitor.dart',
    'packages/ubaa_ui/lib/src/write', 'packages/ubaa_ui/lib/src/app/shell_write.dart',
    'packages/ubaa_ui/lib/src/app/cache_settings.dart',
    'crates/ubaa_command/src/execute/', 'crates/ubaa_command/src/backend/',
    'crates/ubaa_command/src/command/', 'crates/ubaa_command/src/runtime/', 'crates/ubaa_command/src/agenda/',
    'crates/ubaa_command/src/io/input.rs', 'crates/ubaa_command/src/routing.rs',
    'tools/core_live/src/', 'scripts/live/', 'scripts/check/sensitive.py', 'scripts/check/sensitive.sh',
    'scripts/lib/environment.py', 'scripts/lib/live-features.sh', 'scripts/release/macos-entitlements.sh',
    'scripts/release/platforms/apple_signing.py', 'scripts/release/platforms/ohos_signing.mjs',
    'Cargo.lock', 'pubspec.lock', 'rust-toolchain.toml', 'packages/ubaa_bindings/flutter_rust_bridge.yaml',
)
NATIVE_PARTS = {'android', 'ios', 'macos', 'linux', 'windows', 'ohos', 'native', 'cargokit'}
MANIFESTS = {'pubspec.yaml', 'pubspec.lock', 'Cargo.toml', 'Cargo.lock', 'rust-toolchain.toml',
             'flutter_rust_bridge.yaml'}
OHOS = ('apps/ubaa_ohos/', 'packages/ubaa_bindings/ohos/', 'packages/flutter_secure_storage_ohos/',
        'packages/connectivity_plus_ohos/', 'packages/package_info_plus_ohos/')
NATIVE_RUST_CRATES = ('crates/ubaa_core/', 'crates/ubaa_tools/', 'crates/ubaa_ai/', 'crates/ubaa_flutter_bridge/')
DOCUMENT_ROOTS = ('docs/', 'scripts/', '.github/', *NATIVE_RUST_CRATES, *rust_workspace.SHARED_RUNTIME, 'crates/ubaa_command/', *rust_workspace.DESKTOP_CRATES,
                  'tools/core_live/', 'crates/ubaa_test_support/',
                  *OHOS, *(folder + '/' for folder in PACKAGES.values()))
SCRIPT_EXTENSIONS = {'.dart', '.py', '.sh', '.cjs', '.js', '.mjs', '.ts', '.pl', '.yml', '.yaml', '.json', '.txt', '.env'}
DART_STRUCTURE_FILES = {
    'scripts/check/dart_sources.py', 'scripts/check/structure/dart_ast.dart',
    'scripts/check/structure/bridge_shape.dart', 'scripts/check/structure/contract_shape.py',
    'scripts/tests/structure/contract_shape_fixtures.py',
    'crates/ubaa_flutter_bridge/src/api/client.rs',
    'scripts/check/structure/dart_guard.py',
    'scripts/tests/structure/dart_fixtures.py',
    'scripts/check/structure/ratchet.py', 'scripts/lib/source_files.py',
    *(f'scripts/check/structure/baseline/{rule}.json'
      for rule in ('A3', 'B1', 'B2', 'B2-params', 'C1-Dart-dispatch')),
}
RUST_STRUCTURE_FILES = {
    'scripts/check/structure/cli_guard.py', 'scripts/tests/structure/cli_guard_fixtures.py',
    *(prefix + 'Cargo.toml' for prefix in rust_workspace.SHARED_RUNTIME), *rust_workspace.DESKTOP_MANIFESTS, 'scripts/lib/rust_workspace.py',
    'Cargo.toml', 'Cargo.lock', 'rust-toolchain.toml',
    'scripts/check/structure/rust_guard.py', 'scripts/check/structure/rust_source.py',
    'scripts/check/structure/ratchet.py', 'scripts/lib/source_files.py',
    'scripts/tests/structure/rust_fixtures.py',
    'scripts/check/structure/baseline/C1-Rust.json', 'scripts/check/structure/baseline/F1.json',
}
MAINTENANCE_INPUTS = {
    'justfile', 'scripts/check/shell.sh', 'scripts/tests/maintenance-gates.sh',
    'scripts/build/flutter.sh', 'scripts/release/verify-flutter-artifact.sh',
    'scripts/release/macos-entitlements.sh', 'scripts/release/platforms/apple_signing.py',
    'scripts/release/platforms/ohos_signing.mjs', 'scripts/tools/versions.env',
}
LIVE_LAUNCHER_INPUTS = {
    'scripts/tests/live-launchers.sh', 'scripts/lib/environment.py',
    'scripts/lib/live-features.sh', 'scripts/lib/repo.sh', 'scripts/lib/toolchain.sh',
    'scripts/lib/toolchain.py',
}
APP_SERVICE_INPUTS = {
    'docs/contracts/app-service.schema.json', 'docs/contracts/app-service.md',
    'scripts/check/contract-versions.sh', 'scripts/tests/checks/contract_versions_test.py',
    'scripts/check/changed_checks.py', 'scripts/tests/checks/changed_checks_test.py',
    'crates/ubaa_core/src/error/mod.rs', 'packages/ubaa_domain/lib/src/feature/catalog.dart',
    '.github/workflows/ci.yml', '.github/actions/versions/action.yml',
    '.github/actions/toolchain/action.yml', 'scripts/tools/versions.env', 'justfile',
}
PRIVACY_POLICY_INPUTS = {
    'docs/site/tech/privacy-policy.md',
    'packages/ubaa_domain/lib/src/privacy/bundled_policy.dart',
    'scripts/check/app_service/privacy_policy.py',
    'scripts/tests/app_service/privacy_policy_test.py',
}
TOOL_VERSION_INPUTS = {
    'scripts/tools/versions.env', 'scripts/check/tool_versions.py', 'scripts/lib/environment.py',
    'Cargo.toml', 'rust-toolchain.toml', 'crates/ubaa_flutter_bridge/Cargo.toml',
    'crates/ubaa_flutter_bridge/cargokit.yaml', 'packages/ubaa_bindings/pubspec.yaml',
}
VERSION_INPUTS = {
    'version.toml', 'scripts/release/version.py', 'Cargo.toml', 'Cargo.lock',
    'crates/ubaa_core/tests/compile/Cargo.lock', 'pubspec.yaml', 'pubspec.lock',
    'apps/ubaa_ohos/pubspec.yaml', 'apps/ubaa_ohos/pubspec.lock',
    'apps/ubaa_ohos/ohos/AppScope/app.json5', 'apps/ubaa_ohos/ohos/oh-package.json5',
    'apps/ubaa_ohos/ohos/entry/oh-package.json5', 'packages/ubaa_bindings/ohos/oh-package.json5',
    'packages/ubaa_bindings/ohos/src/main/cpp/types/libubaa_flutter_bridge/oh-package.json5',
    'packages/ubaa_bindings/android/build.gradle',
    *(f'{folder}/pubspec.yaml' for folder in PACKAGES.values()),
    *(f'apps/ubaa_flutter/{platform}/Podfile.lock' for platform in ('ios', 'macos')),
    *(f'packages/ubaa_bindings/{platform}/ubaa_bindings.podspec' for platform in ('ios', 'macos')),
}
SITE_INPUTS = {
    'package.json', 'package-lock.json', 'docs/contracts/app-service.schema.json',
    'scripts/check/app_service/content.mjs', 'services/app_service/src/version.mjs',
}
APP_SERVICE_CONTENT_INPUTS = SITE_INPUTS | {
    'docs/contracts/app-service.md', 'services/app_service/config/channels.json',
    'scripts/tests/app_service/content_test.mjs', 'scripts/tests/app_service/announcements_site_test.mjs',
    'scripts/tests/app_service/release_test.mjs',
    'justfile', 'scripts/lib/recipe.py',
    'scripts/check/changed_checks.py', 'scripts/tests/checks/changed_checks_test.py',
    '.github/workflows/ci.yml', '.github/workflows/docs.yml', '.github/workflows/app-content.yml',
    'scripts/server/content.mjs',
}
APP_SERVICE_CONTENT_PATHS = (
    'docs/site/announcements/', 'docs/site/.vitepress/',
    'scripts/release/app_service/', 'fixtures/app_service/announcements/',
)


# 各专项目标拥有自己的路径规则。工作区消费者和未知范围由下方单独处理。
PATH_CHECKS = {
    'app_service': lambda path: path in APP_SERVICE_INPUTS or path.startswith((
        'services/app_service/', 'fixtures/app_service/', CORE + 'app_service/',
        'scripts/check/app_service/', 'scripts/tests/app_service/',
    )),
    'app_service_content': lambda path: path in APP_SERVICE_CONTENT_INPUTS
        or path.startswith(APP_SERVICE_CONTENT_PATHS),
    'privacy_policy': lambda path: path in PRIVACY_POLICY_INPUTS,
    'live_launchers': lambda path: path in LIVE_LAUNCHER_INPUTS or path.startswith('scripts/live/'),
    'tool_versions': lambda path: path in TOOL_VERSION_INPUTS
        or (path.startswith('.github/') and path.endswith('.yml')),
    'versions': lambda path: path in VERSION_INPUTS,
    'docs': lambda path: path.endswith('.md'),
    'site': lambda path: path in SITE_INPUTS or path.startswith('docs/site/'),
}


def workspace_input(path):
    # Markdown 与已知文档资源无需编译。合同 schema、未知扩展仍保守处理。
    markdown = path.endswith('.md') and ('/' not in path or path.startswith(DOCUMENT_ROOTS))
    return not (
        markdown
        or path.startswith(('services/app_service/', 'docs/site/'))
        or (path.startswith('docs/') and Path(path).suffix in {'.svg', '.png', '.jpg', '.jpeg'})
        or path in {'package.json', 'package-lock.json', 'version.toml'}
    )


def script_input(path):
    return ((path.startswith(('scripts/', '.github/')) and Path(path).suffix in SCRIPT_EXTENSIONS)
            or path == 'justfile')


def rust_test_input(path):
    filename = Path(path).name
    return 'tests' in Path(path).parts or filename == 'tests.rs' or filename.endswith('_tests.rs')


def generated_binding_input(path):
    return path == BRIDGE_GENERATED or path.startswith('packages/ubaa_bindings/lib/src/rust/')


def codegen_input(root, path, previous, full):
    filename = Path(path).name
    if path.startswith(BRIDGE_SRC + 'api/') and not rust_test_input(path):
        return True
    if path in {BRIDGE_SRC + name for name in ('api.rs', 'lib.rs')}:
        return True
    if generated_binding_input(path):
        return True
    if filename not in MANIFESTS:
        return False
    return (full or filename not in {'Cargo.lock', 'Cargo.toml'}
            or not rust_only_manifest(root, path, previous))


def feature_protocol_input(path):
    return (path.startswith(CORE + 'features/') and not rust_test_input(path)
            and (Path(path).name in {'auth.rs', 'write.rs', 'upload.rs'}
                 or path == CORE + 'features/cgyy/hangzhou_write.rs'))


def ux_fixture_paths(root):
    # 真 FFI 场景用 readFixtureText 直接引用夹具路径。
    ux = root / PACKAGES['ubaa_flutter'] / 'test_ux'
    literal = re.compile(r'''\breadFixtureText\(\s*['\"]([^'\"]+)['\"]''')
    return {f'fixtures/{fixture}' for source in ux.rglob('*.dart')
            for fixture in literal.findall(source.read_text(encoding='utf-8'))}


def platform_security_input(path):
    file = Path(path)
    return file.suffix == '.entitlements' or file.name in {'AndroidManifest.xml', 'Info.plist'}


def maintenance_input(path):
    return (platform_security_input(path) or path in MAINTENANCE_INPUTS
            or path.startswith(('scripts/release/platforms/', '.github/actions/shellcheck/')))


def risk_input(path):
    # 桌面凭据、账号恢复及命令输入处理沿用存储和命令执行的验收范围。
    if path.startswith((*rust_workspace.DESKTOP_CRATES, *rust_workspace.SHARED_RUNTIME)) and path.endswith('.rs'):
        return not rust_test_input(path)
    if path.startswith(rust_workspace.VAULT_NATIVE):
        return True
    return ((path.startswith(HIGH_RISK) and not generated_binding_input(path))
            or feature_protocol_input(path) or platform_security_input(path))


def platform_scope(path):
    parts = set(Path(path).parts)
    return parts & (NATIVE_PARTS - {'ohos', 'native', 'cargokit'})


def ffi_input(path):
    return path.startswith(FFI) and not rust_test_input(path) and not generated_binding_input(path)


def native_suites(path, host_platform):
    if path.startswith(OHOS):
        return set()
    filename = Path(path).name
    platforms = platform_scope(path) or {host_platform}
    if path.startswith(SECURE_STORAGE):
        if filename.startswith('linux_'):
            platforms = {'linux'}
        elif filename.startswith('windows_'):
            platforms = {'windows'}
        return {('platform/credentials/material_test.dart', platform) for platform in platforms}
    if path.startswith(rust_workspace.VAULT_NATIVE):
        platforms = {'linux'}
    if ffi_input(path):
        if filename == 'android_tls.rs':
            platforms = {'android'}
        return {(suite, platform) for platform in platforms
                for suite in ('synthetic/cache/bridge_test.dart', 'synthetic/app/smoke_test.dart')}
    return set()


def select_checks(root, paths, mode='commit', previous=None, *, deleted_or_renamed=False):
    if mode not in {'commit', 'full'}:
        raise ValueError('检查模式只接受 commit 或 full')
    paths = tuple(paths)
    handwritten = {path for path in paths if changes_handwritten_source(root, path, previous)}
    dart_manifests = {path for path in paths if path.startswith(('apps/', 'packages/'))
                      and path.endswith('/pubspec.yaml')}
    structure = bool(handwritten or dart_manifests)
    dart_structure = (bool(dart_manifests or DART_STRUCTURE_FILES.intersection(paths)
                           or {'pubspec.yaml', 'pubspec.lock'}.intersection(paths))
                      or any(path.endswith('.dart') for path in handwritten)
                      or any(path.startswith('packages/ubaa_bindings/lib/src/rust/api/')
                             for path in paths))
    rust_structure = (bool(RUST_STRUCTURE_FILES.intersection(paths))
                      or any(path.startswith(rust_workspace.VAULT_NATIVE) for path in paths)
                      or any(path.endswith('.rs') for path in handwritten))
    selected, production = set(), set()
    rust_paths, risk_paths, native_checks = set(), set(), set()
    rust_crates = set()
    active_paths = [path for path in paths if workspace_input(path)]
    checks = {
        name: any(matches(path) for path in paths)
        for name, matches in PATH_CHECKS.items()
    }
    checks['docs'] |= deleted_or_renamed
    scripts = ('crates/ubaa_command/src/io/schema.rs' in paths
               or any(script_input(path) for path in active_paths if not path.startswith(OHOS)))
    maintenance = any(maintenance_input(path) for path in active_paths)
    full = mode == 'full'
    codegen = False
    fixture_paths = {path for path in active_paths if path.startswith('fixtures/')}
    ux_e2e = bool(rust_workspace.UX_COMMAND_INPUTS.intersection(paths) or 'scripts/tests/ux_e2e.py' in paths
                  or (fixture_paths and fixture_paths & ux_fixture_paths(root)))
    protocol = any(feature_protocol_input(path) or path.startswith(PROTOCOL) for path in active_paths)
    host_platform = {'darwin': 'macos', 'win32': 'windows'}.get(sys.platform, 'linux')
    notes = set()
    for path in active_paths:
        filename = Path(path).name
        if path == 'scripts/release/dependency-audit.sh':
            notes.add('发布依赖审计入口改动：just dependency-audit 仍需显式联网运行。')
        if path.startswith(OHOS):
            notes.add('OHOS 专属改动：另需 just ohos-check 及相应设备验证，官方 Flutter 检查不能替代。')
        try:
            codegen |= codegen_input(root, path, previous, full)
        except ValueError:
            full = True
            notes.add('无法可靠解析 Rust 依赖：执行完整验收。')
        native_checks.update(native_suites(path, host_platform))
        if risk_input(path):
            risk_paths.add(path)
        if path.startswith(rust_workspace.SHARED_RUNTIME) and ffi_input(path):
            production.add('ubaa_app')
        if path.startswith(rust_workspace.VAULT_NATIVE):
            rust_paths.add(path)
            continue
        if path.startswith(OHOS) or script_input(path):
            continue
        owner = next((name for name, folder in PACKAGES.items() if path.startswith(folder + '/')), None)
        if path == 'packages/ubaa_bindings/flutter_rust_bridge.yaml':
            production.add('ubaa_bindings')
        elif owner:
            relative = path[len(PACKAGES[owner]) + 1:]
            if relative.startswith(('test/', 'integration_test/', 'test_ux/')):
                selected.add(owner)
                if relative.startswith('test_ux/') or relative in {
                    'test/ux/all_screens_ux_invariants_test.dart', 'test/ux/ux_invariants.dart',
                }:
                    ux_e2e = True
                if relative.startswith('integration_test/'):
                    native_checks.add(('ci', host_platform))
                    risk_paths.add(path)
            elif relative.startswith(('lib/', 'assets/')) or relative == 'pubspec.yaml':
                production.add(owner)
            elif set(Path(relative).parts) & NATIVE_PARTS:
                selected.add(owner)
                risk_paths.add(path)
                if not ffi_input(path):
                    native_checks.update(('ci', platform) for platform in platform_scope(path) or {host_platform})
            elif relative == 'analysis_options.yaml':
                production.add(owner)
            else:
                full = True
        elif path in {'Cargo.toml', 'Cargo.lock', 'rust-toolchain.toml'} or (
                path.startswith(('crates/', 'tools/'))
                and (Path(path).suffix == '.rs' or filename == 'Cargo.toml')):
            rust_paths.add(path)
        elif path in {'analysis_options.yaml', 'pubspec.yaml', 'pubspec.lock'}:
            selected.update(PACKAGES)
            if path == 'pubspec.yaml':
                production.update(PACKAGES)
        elif path.startswith('fixtures/'):
            if not path.startswith('fixtures/app_service/'):
                rust_paths.add('crates/ubaa_test_support/Cargo.toml')
        else:
            full = codegen = True
    risk = bool(risk_paths) and not full
    try:
        if not full:
            seeds = selected | production if risk else production
            if seeds:
                selected |= dependents(root, seeds)
            if rust_paths:
                packages = rust_workspace.members(root)
                owners = {
                    Path(package['manifest_path']).parent.resolve().relative_to(root.resolve()).as_posix() + '/': name
                    for name, package in packages.items()
                }
                for rust_path in sorted(rust_paths - {'Cargo.toml', 'Cargo.lock', 'rust-toolchain.toml'}):
                    owner = next((name for prefix, name in sorted(owners.items(), key=lambda item: len(item[0]), reverse=True)
                                  if rust_path.startswith(prefix)), None)
                    if owner is None:
                        raise ValueError('未登记的 Rust crate')
                    rust_crates.add(owner)
                rust_crates = set(rust_workspace.affected(packages, rust_crates))
    except (OSError, ValueError, KeyError, TypeError, subprocess.CalledProcessError):
        full = True
        notes.add('无法可靠解析本地依赖：执行完整验收。')
    if full:
        selected.update(PACKAGES)
        notes.add('未知范围、依赖解析失败或显式 full：执行完整验收。')
    elif risk:
        notes.add('高风险改动：增加 check-risk、受影响包的消费者测试及专项检查。')
        if protocol:
            notes.add('涉及协议变更时，按来源对照门禁记录。')
    site = checks.pop('site')
    return {**checks, 'rust': bool(rust_paths) or full, 'rust_crates': sorted(rust_crates),
            'rust_workspace': bool(rust_paths & {'Cargo.toml', 'Cargo.lock', 'rust-toolchain.toml'}),
            'scripts': scripts, 'structure': structure, 'dart_structure': dart_structure,
            'rust_structure': rust_structure, 'full': full, 'risk': risk and not full,
            'cargo_lock': scripts or checks['docs'],
            'maintenance': maintenance,
            'native': [['just', 'integration-test']] if full else [
                ['just', 'integration-test', f'suite={suite}', f'platform={platform}']
                for suite, platform in sorted(native_checks)],
            'app_service': checks['app_service'] or full,
            'app_service_content': checks['app_service_content'] or full,
            'packages': [name for name in PACKAGES if name in selected],
            'extra': ([CODEGEN] if codegen or full else [])
                     + ([['just', 'ux-e2e']] if ux_e2e or full else [])
                     + ([['npm', 'run', 'docs:build']] if site else []),
            'notes': sorted(notes)}


def commands(plan):
    result = [['just', 'check-sensitive'], ['git', 'diff', '--check']]
    if plan['app_service_content']:
        result.append(['just', 'app-service-content-check'])
    if plan['app_service']:
        result.append(['just', 'app-service-check'])
    if plan['full']:
        result.append(['just', 'check-strict'])
    else:
        if plan['structure'] and not plan['scripts']:
            result.append(['just', 'structure-source-check'])
        if plan['dart_structure']:
            result.append(['just', 'structure-dart-check'])
        if plan['rust_structure']:
            result.append(['just', 'structure-rust-check'])
        crates = [] if plan['rust_workspace'] else plan['rust_crates']
        if plan['rust']:
            result.append(['just', 'check', *crates])
        if plan['risk']:
            result.append(['just', 'check-risk', *crates])
        if plan['scripts']:
            result.append(['just', 'script-check', 'scoped'])
        if plan['docs']:
            result.append(['just', 'docs-link-check'])
        if plan['cargo_lock']:
            result.append(['just', 'cargo-lock-check'])
        if plan['maintenance']:
            result.append(['bash', './scripts/tests/maintenance-gates.sh'])
        if plan['live_launchers']:
            result.append(['bash', './scripts/tests/live-launchers.sh'])
        if plan['privacy_policy']:
            result.append(['just', 'privacy-policy-check'])
        if plan['tool_versions']:
            result.append(['just', 'tool-version-check'])
        if plan['versions']:
            result.append(['just', 'version-check'])
    if plan['packages']:
        result.append(['bash', 'scripts/check/flutter-workspace.sh', 'check', *plan['packages']])
    result.extend(plan['native'])
    result.extend(plan['extra'])
    return result


def structure_base(root, requested):
    if requested:
        return requested.removeprefix('base=')
    configured = os.environ.get('UBAA_STRUCTURE_BASE', '')
    if configured and set(configured) != {'0'}:
        return configured
    upstream = subprocess.run(['git', '-C', str(root), 'merge-base', 'origin/dev', 'HEAD'],
                              capture_output=True, text=True, check=False)
    return upstream.stdout.strip() if upstream.returncode == 0 else ''


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--base', default='', help='可选比较基线；包含基线后提交及全部本地改动')
    parser.add_argument('--mode', choices=['commit', 'full'], default='commit', help='提交分级或完整验收')
    parser.add_argument('--run', action='store_true', help='执行计划；默认仅显示')
    args = parser.parse_args()
    base = structure_base(ROOT, args.base)
    paths, removed = changed_paths(ROOT, args.base)
    if not paths and not base and args.mode != 'full':
        print('没有待检查改动；检查已提交分支时请传入 --base。')
        return
    plan = select_checks(ROOT, paths, args.mode, previous_reader(ROOT, args.base),
                         deleted_or_renamed=removed)
    level = 'full' if plan['full'] else 'L1+' if plan['risk'] else 'L1'
    checks = commands(plan)
    print(json.dumps({'级别': level, '改动': paths, '命令': checks, '专项说明': plan['notes']},
                     ensure_ascii=False, indent=2), flush=True)
    if args.run:
        environment = os.environ.copy()
        if base:
            environment['UBAA_STRUCTURE_BASE'] = base
        for command in checks:
            subprocess.run(command, cwd=ROOT, env=environment, check=True)


if __name__ == '__main__':
    main()
