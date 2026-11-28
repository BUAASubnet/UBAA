"""核对工程规范中的自有 Dart 包生产依赖方向。"""
from collections import Counter

import yaml

from ratchet import compare, load, previous


PRODUCTION_DEPENDENCIES = {
    'ubaa_platform': {'ubaa_domain'},
    'ubaa_app': {'ubaa_bindings', 'ubaa_domain', 'ubaa_platform'},
    'ubaa_ui': {'ubaa_domain'},
    'ubaa_host': {'ubaa_app', 'ubaa_domain', 'ubaa_platform', 'ubaa_ui'},
    'ubaa_flutter': {'ubaa_app', 'ubaa_bindings', 'ubaa_host', 'ubaa_platform'},
    'ubaa_ohos': {'ubaa_bindings', 'ubaa_host', 'ubaa_platform',
                  'connectivity_plus_ohos', 'flutter_secure_storage_ohos', 'package_info_plus_ohos'},
    'ubaa_test_support': {'ubaa_app', 'ubaa_bindings', 'ubaa_domain', 'ubaa_platform', 'ubaa_ui'},
}


def layer_errors(closure, reference):
    root = closure.workspace
    packages = {lib.parent.relative_to(root).parts: name for name, lib in closure.packages.items()}
    baseline = load(root, 'D1')
    violations, existing_edges = Counter(), set()
    for path, directives in closure.directives.items():
        relative = path.relative_to(root)
        source = packages.get(relative.parts[:2])
        if source is None or relative.parts[2] != 'lib':
            continue
        permitted = PRODUCTION_DEPENDENCIES.get(source, set()) | {source}
        for kind, uri in directives:
            if kind not in {'import', 'export'}:
                continue
            target = closure.resolve(path, uri, include_generated=True)
            if target is None:
                continue
            dependency = packages.get(target.relative_to(root).parts[:2])
            if dependency is None or dependency in permitted:
                continue
            key = f'{relative.as_posix()} -> {uri}'
            violations[key] += 1
            if key in (baseline or {}):
                existing_edges.add((source, dependency))

    errors = compare('D1', violations, baseline, previous(root, 'D1', reference), lambda _: 0,
                     lambda key, count: f'{key}：{count} 处')
    for source, lib in sorted(closure.packages.items()):
        manifest = lib.parent / 'pubspec.yaml'
        try:
            declared = yaml.safe_load(manifest.read_text()).get('dependencies') or {}
        except yaml.YAMLError as error:
            raise ValueError(f'无法解析 {manifest.relative_to(root)}') from error
        permitted = PRODUCTION_DEPENDENCIES.get(source, set())
        own_dependencies = set(declared) & closure.packages.keys()
        for dependency in sorted(own_dependencies - permitted):
            if (source, dependency) not in existing_edges:
                errors.append(f'D1 {manifest.relative_to(root)}：禁止生产依赖 {dependency}')
    return errors
