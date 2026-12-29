"""读取 Cargo 工作区成员及其本地依赖关系。"""
from pathlib import Path
import tomllib
from repo import closure


RUST_MANIFESTS = {'Cargo.toml', 'Cargo.lock', 'rust-toolchain.toml'}
VAULT_NATIVE = 'crates/ubaa_runtime/native/'
CLI_SCHEMA = 'crates/ubaa_cli/src/command/io/schema.rs'


def members(root):
    workspace = tomllib.loads((root / 'Cargo.toml').read_text())['workspace']
    packages = {}
    for directory in workspace['members']:
        manifest = root / directory / 'Cargo.toml'
        data = tomllib.loads(manifest.read_text())
        dependencies = []
        for table in (data, *data.get('target', {}).values()):
            for kind in ('dependencies', 'dev-dependencies', 'build-dependencies'):
                for key, spec in table.get(kind, {}).items():
                    if not isinstance(spec, dict):
                        continue
                    inherited = spec.get('workspace', False)
                    if inherited:
                        spec = workspace['dependencies'][key]
                    if isinstance(spec, dict) and 'path' in spec:
                        base = root if inherited else manifest.parent
                        dependencies.append({'path': (base / spec['path']).resolve(), 'kind': kind})
        packages[data['package']['name']] = {'manifest_path': manifest, 'dependencies': dependencies}
    return packages


def affected(packages, seeds, *, consumers=True):
    if unknown := set(seeds) - packages.keys():
        raise ValueError('未登记的 Rust crate：' + '、'.join(sorted(unknown)))
    owners = {Path(package['manifest_path']).parent.resolve(): name for name, package in packages.items()}
    dependencies = {
        name: {owners[dependency['path']] for dependency in package['dependencies']
               if dependency['path'] in owners and (consumers or dependency['kind'] != 'dev-dependencies')}
        for name, package in packages.items()
    }
    return sorted(closure(dependencies, seeds, reverse=consumers))
