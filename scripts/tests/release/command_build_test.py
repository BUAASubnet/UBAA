"""桌面独立命令与 App 使用同一 Cargo 目标和发布声明。"""
import importlib.util
import subprocess
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[3]
spec = importlib.util.spec_from_file_location('command_build', ROOT / 'scripts/build/command.py')
command = importlib.util.module_from_spec(spec)
spec.loader.exec_module(command)
spec = importlib.util.spec_from_file_location('desktop_command', ROOT / 'scripts/tests/platform/desktop_command.py')
desktop = importlib.util.module_from_spec(spec)
spec.loader.exec_module(desktop)


class CommandBuildTest(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.root = Path(directory.name).resolve()
        (self.root / 'version.toml').write_text('version = "2.3.0"\nbuild_number = 2300\n')
        self.environment = {'UBAA_APP_SERVICE_URL': 'https://service.example.invalid',
                            'UBAA_DISTRIBUTION_CHANNEL': 'github', 'CARGO_TARGET_DIR': 'cargo output'}
        self.enterContext(patch.object(command, 'ROOT', self.root))
        self.enterContext(patch.object(command, 'load_environment', return_value=self.environment))
        self.builds = []

    def build(self, platform, *args):
        host = {'linux': 'linux', 'macos': 'darwin', 'windows': 'win32'}[platform]
        with patch.object(command.sys, 'platform', host), \
             patch.object(command.sys, 'argv', ['command.py', *args]), \
             patch.object(command, 'run', side_effect=self.compile):
            command.main()

    def compile(self, args, env):
        self.assertEqual(args[0], 'cargo')
        self.assertIn('--locked', args)
        self.assertEqual(args[args.index('-p') + 1], 'ubaa-cli')
        self.assertEqual(args[args.index('--bin') + 1], 'ubaa-cli')
        self.assertNotIn('--all-features', args)
        self.assertEqual(env['UBAA_COMMAND_APP_VERSION'], '2.3.0+2300')
        for key, value in self.environment.items():
            self.assertEqual(env[key], value)
        output = self.root / env['CARGO_TARGET_DIR']
        if '--target' in args:
            output /= args[args.index('--target') + 1]
        elif 'CARGO_BUILD_TARGET' in env:
            output /= env['CARGO_BUILD_TARGET']
        output /= 'release' if '--release' in args else 'debug'
        output.mkdir(parents=True, exist_ok=True)
        binary = output / ('ubaa-cli.exe' if command.sys.platform == 'win32' else 'ubaa-cli')
        binary.write_bytes(b'Rust')
        binary.chmod(0o755)
        self.builds.append(args)

    def test_桌面命令复用本机目标且尊重显式目标(self):
        with patch.object(command, 'windows_resource', return_value=self.root / 'Runner.res'):
            for host, suffix in [('linux', 'unknown-linux-gnu'), ('windows', 'pc-windows-msvc')]:
                for machine, arch in [('AMD64', 'x86_64'), ('arm64', 'aarch64'), ('aarch64', 'aarch64')]:
                    with self.subTest(host=host, machine=machine), patch('platform.machine', return_value=machine):
                        self.build(host, host, 'debug')
                        args = self.builds[-1]
                        self.assertEqual(args[args.index('--target') + 1], f'{arch}-{suffix}')
        self.environment['CARGO_BUILD_TARGET'] = 'x86_64-unknown-linux-musl'
        self.build('linux', 'linux')
        self.assertNotIn('--target', self.builds[-1])

    def test_独立命令不构建图形宿主(self):
        for platform in ('linux', 'macos'):
            with self.subTest(platform=platform):
                self.build(platform, platform)
                output = self.root / 'dist/command' / platform
                self.assertEqual(list(output.iterdir()), [output / 'ubaa-cli'])
                self.assertEqual((output / 'ubaa-cli').read_bytes(), b'Rust')
                self.assertIn('--release', self.builds[-1])

    def test_Linux自定义SSH目录和App都交付同一个命令(self):
        output = self.root / 'ssh path'
        self.environment['UBAA_COMMAND_BUILD_DIR'] = str(output)
        self.build('linux', 'linux', 'debug')
        bundle = self.root / 'bundle'
        self.build('linux', 'linux-bundle', 'debug', str(bundle))
        for path in (output, bundle):
            self.assertEqual((path / 'ubaa-cli').read_bytes(), b'Rust')
            self.assertFalse((path / 'lib').exists())
        self.assertTrue(all('--release' not in args for args in self.builds))

    def test_macOS按App架构嵌入且不回退到本机架构(self):
        output = self.root / 'UBAA.app/Contents/MacOS'
        self.environment['ARCHS'] = 'x86_64'
        self.build('macos', 'macos-bundle', 'release', str(output))
        self.assertIn('x86_64-apple-darwin', self.builds[-1])
        self.assertEqual((output / 'ubaa-cli').read_bytes(), b'Rust')
        self.environment['ARCHS'] = 'unknown'
        with self.assertRaises(ValueError):
            self.build('macos', 'macos-bundle', 'release', str(output))

    def test_Windows控制台链接版本资源(self):
        with patch.object(command, 'windows_resource', return_value=self.root / 'Runner.res'):
            self.build('windows', 'windows', 'debug')
        self.assertIn('link-arg=' + str(self.root / 'Runner.res'), self.builds[-1])
        binary = self.root / 'apps/ubaa_flutter/build/windows/x64/runner/Debug/ubaa-cli.exe'
        self.assertEqual(binary.read_bytes(), b'Rust')

    def test_三端产物同时验证独立程序和App命令模式(self):
        for platform in ('macos', 'linux', 'windows'):
            artifact = self.root / platform
            folder = artifact / 'Contents/MacOS' if platform == 'macos' else artifact
            folder.mkdir(parents=True)
            suffix = '.exe' if platform == 'windows' else ''
            binary, app = folder / ('ubaa-cli' + suffix), folder / ('UBAA' + suffix)
            binary.touch()
            app.touch()
            calls = []

            def launch(args, **kwargs):
                calls.append(args)
                if Path(args[0]).name == binary.name and Path(args[0]) != binary:
                    self.assertEqual(list(Path(args[0]).parent.iterdir()), [Path(args[0])])
                if '--json' in args:
                    return subprocess.CompletedProcess(args, 2, '{"ok":false,"error":{"code":"invalid_input"}}', '')
                if '--ubaa-invalid-option' in args:
                    return subprocess.CompletedProcess(args, 2, '', '参数无效')
                return subprocess.CompletedProcess(args, 0, 'ubaa-cli', '')

            with self.subTest(platform=platform), patch.object(desktop.sys, 'argv', ['test', platform, str(artifact)]), \
                 patch.object(desktop.subprocess, 'run', side_effect=launch):
                desktop.main()
                for prefix in ([str(app), '--command'], [str(binary)]):
                    self.assertIn([*prefix, '--help'], calls)
                    self.assertIn([*prefix, '--ubaa-invalid-option'], calls)
                self.assertTrue(any(Path(args[0]).name == binary.name and Path(args[0]) != binary
                                    for args in calls))

    def test_三端入口在GUI前分流并随包安装(self):
        app = ROOT / 'apps/ubaa_flutter'
        for platform in ('windows', 'linux'):
            cmake = (app / platform / 'CMakeLists.txt').read_text()
            self.assertIn(f'{platform}-bundle', cmake)
            self.assertIn('ubaa-cli', cmake)
        windows = (app / 'windows/runner/main.cpp').read_text()
        self.assertLess(windows.index('--command'), windows.index('CreateMutex'))
        forward = (app / 'windows/runner/command_main.cpp').read_text()
        self.assertIn('CreateProcessW(', forward)
        self.assertNotIn('FlutterEngine', forward)
        linux = (app / 'linux/runner/main.cc').read_text()
        self.assertLess(linux.index('execv('), linux.index('my_application_new('))
        macos = (app / 'macos/Runner/main.swift').read_text()
        self.assertLess(macos.index('runCommand('), macos.index('gui_role.lock'))
        self.assertIn('execv(', (app / 'macos/Runner/CommandRunner.swift').read_text())
        self.assertIn('macos-bundle', (app / 'macos/Podfile').read_text())
        signing = (ROOT / 'scripts/release/platforms/macos.sh').read_text()
        self.assertLess(signing.index('Contents/MacOS/ubaa-cli'), signing.index('--entitlements'))


if __name__ == '__main__':
    unittest.main()
