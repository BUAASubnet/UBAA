#!/usr/bin/env python3
"""独立命令和桌面 App 都从同一锁文件构建 Rust 控制台程序。"""
from pathlib import Path
import platform as host_platform
import shutil
import subprocess
import sys
import tempfile

sys.dont_write_bytecode = True
sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'lib'))
from environment import read_values
from toolchain import load_environment
from repo import ROOT


def run(arguments, environment):
    subprocess.run(arguments, cwd=ROOT, env=environment, check=True)


def windows_resource(folder, version, build, environment):
    """沿用 GUI 的图标、兼容性清单和版本字段；独立构建不要求先打开 VS 开发者终端。"""
    import winreg
    with winreg.OpenKey(winreg.HKEY_LOCAL_MACHINE, r'SOFTWARE\Microsoft\Windows Kits\Installed Roots') as key:
        sdk = Path(winreg.QueryValueEx(key, 'KitsRoot10')[0])
    compilers = (sdk / 'bin').glob('10.*/x64/rc.exe')
    compiler = max(compilers, key=lambda p: tuple(map(int, p.parents[1].name.split('.'))), default=None)
    if not compiler:
        raise ValueError('缺少 Windows SDK 资源编译器 rc.exe')
    include = sdk / 'Include' / compiler.parents[1].name
    runner = ROOT / 'apps/ubaa_flutter/windows/runner'
    major, minor, patch = version.split('.')
    source = folder / 'command.rc'
    source.write_text(f'''#define UBAA_EXECUTABLE_NAME "ubaa-cli.exe"
#define UBAA_INTERNAL_NAME "ubaa-cli"
#define FLUTTER_VERSION "{version}+{build}"
#define FLUTTER_VERSION_MAJOR {major}
#define FLUTTER_VERSION_MINOR {minor}
#define FLUTTER_VERSION_PATCH {patch}
#define FLUTTER_VERSION_BUILD {build}
#include "Runner.rc"
1 24 "runner.exe.manifest"
''', encoding='utf-8')
    resource = folder / 'command.res'
    subprocess.run([compiler, '/nologo', '/i', include / 'um', '/i', include / 'shared',
                    '/i', runner, '/fo', resource, source], cwd=runner, env=environment, check=True)
    return resource


def compile_command(platform, mode, output, environment, *, architectures=()):
    # Xcode 内置 Python 没有 tomllib。版本清单的两个标量沿用仓库的逐行解析器。
    metadata = read_values(ROOT / 'version.toml', keys={'version', 'build_number'})
    version, build = metadata['version'], metadata['build_number']
    environment = {**environment, 'UBAA_COMMAND_APP_VERSION': f'{version}+{build}'}
    windows = platform == 'windows'
    binary = 'ubaa-cli.exe' if windows else 'ubaa-cli'
    cargo = ['cargo', 'rustc' if windows else 'build', '--locked', '-p', 'ubaa-cli', '--bin', 'ubaa-cli']
    if mode == 'release':
        cargo.append('--release')
    target = ROOT / environment.get('CARGO_TARGET_DIR', 'target')
    output.mkdir(parents=True, exist_ok=True)
    destination = output / binary
    if architectures:
        triples = {'arm64': 'aarch64-apple-darwin', 'x86_64': 'x86_64-apple-darwin'}
        if set(architectures) - triples.keys():
            raise ValueError('不支持的 macOS 命令架构')
        sources = []
        for arch in architectures:
            triple = triples[arch]
            run([*cargo, '--target', triple], environment)
            sources.append(target / triple / mode / binary)
        if len(sources) > 1:
            run(['lipo', '-create', *sources, '-output', destination], environment)
        else:
            shutil.copy2(sources[0], destination)
    else:
        triple = environment.get('CARGO_BUILD_TARGET', '')
        if not triple and platform in ('linux', 'windows'):
            arch = 'aarch64' if host_platform.machine().lower() in ('arm64', 'aarch64') else 'x86_64'
            triple = arch + ('-pc-windows-msvc' if windows else '-unknown-linux-gnu')
            cargo.extend(['--target', triple])
        if windows:
            with tempfile.TemporaryDirectory() as folder:
                resource = windows_resource(Path(folder), version, build, environment)
                run([*cargo, '--', '-C', f'link-arg={resource}'], environment)
        else:
            run(cargo, environment)
        source = target / triple / mode / binary
        if source != destination:
            shutil.copy2(source, destination)
    print(f'命令入口：{destination}')


def main():
    host = {'darwin': 'macos', 'win32': 'windows', 'linux': 'linux'}.get(sys.platform)
    requested = sys.argv[1] if len(sys.argv) > 1 else 'host'
    mode = sys.argv[2] if len(sys.argv) > 2 else 'release'
    if mode not in {'debug', 'release'}:
        raise ValueError('命令构建仅接受 debug 或 release')
    if not host or requested not in {'host', host, host + '-bundle'}:
        raise ValueError('桌面命令必须在对应平台构建')
    environment = load_environment()
    architectures = []
    if requested.endswith('-bundle'):
        if len(sys.argv) != 4:
            raise ValueError('App 组装需要指定命令输出目录')
        output = Path(sys.argv[3]).resolve()
        if host == 'macos':
            architectures = environment.get('ARCHS', '').split()
            if not architectures:
                raise ValueError('缺少 macOS App 构建架构')
    elif host == 'windows':
        output = ROOT / 'apps/ubaa_flutter/build/windows/x64/runner' / mode.title()
    else:
        output = ROOT / 'dist/command' / host
        if host == 'linux' and environment.get('UBAA_COMMAND_BUILD_DIR'):
            output = Path(environment['UBAA_COMMAND_BUILD_DIR']).resolve()
    compile_command(host, mode, output, environment, architectures=architectures)


if __name__ == '__main__':
    try:
        main()
    except (ValueError, OSError, subprocess.CalledProcessError) as error:
        raise SystemExit(str(error)) from error
