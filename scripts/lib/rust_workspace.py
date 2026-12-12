"""读取 Cargo 工作区成员及其本地依赖关系。"""
import json
from pathlib import Path
import subprocess


# Runtime 的跨平台入口同时影响命令和 GUI。桌面材料模块无需触发移动构建。
RUNTIME = 'crates/ubaa_runtime/'
SHARED_RUNTIME = tuple(RUNTIME + path for path in ('Cargo.toml', 'src/lib.rs', 'src/shared.rs', 'src/shared/'))
DESKTOP_CRATES = ('crates/ubaa_vault/', 'crates/ubaa_cli/')
DESKTOP_MANIFESTS = {prefix + 'Cargo.toml' for prefix in DESKTOP_CRATES}
# 这两个测试入口直接参与跨进程 UX 验证，独立桌面程序的构建仍只需要 Rust。
UX_COMMAND_INPUTS = {
    'crates/ubaa_cli/examples/account_command_worker.rs',
    'crates/ubaa_vault/src/synthetic.rs',
}
VAULT_NATIVE_INPUTS = {
    'crates/ubaa_vault/native/service.cc',
    'packages/ubaa_platform/native/linux/command_materials.cc',
}


def members(root):
    metadata = json.loads(subprocess.check_output(
        ['cargo', 'metadata', '--locked', '--offline', '--no-deps', '--format-version', '1'], cwd=root,
    ))
    identities = set(metadata['workspace_members'])
    return {package['name']: package for package in metadata['packages'] if package['id'] in identities}


def affected(packages, seeds):
    affected_names = set(seeds)
    if unknown := affected_names - packages.keys():
        raise ValueError('未登记的 Rust crate：' + '、'.join(sorted(unknown)))
    owners = {Path(package['manifest_path']).parent.resolve(): name for name, package in packages.items()}
    dependencies = {
        name: {owners.get(Path(dependency['path']).resolve()) for dependency in package['dependencies']
               if dependency.get('path')}
        for name, package in packages.items()
    }
    while True:
        expanded = affected_names | {name for name, deps in dependencies.items() if deps & affected_names}
        if expanded == affected_names:
            return sorted(expanded)
        affected_names = expanded
