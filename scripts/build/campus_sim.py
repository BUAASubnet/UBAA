"""构建并运行独立的 macOS 或 iOS 模拟器调试应用。"""
import argparse
import base64
from contextlib import ExitStack, contextmanager
import hashlib
import http.server
import json
import os
from pathlib import Path
import plistlib
import re
import runpy
import secrets
import signal
import subprocess
import sys
import threading

ROOT = Path(__file__).resolve().parents[2]
APP = ROOT / 'apps/ubaa_flutter'
ID = 'cn.edu.ubaa.campussim'
sys.path.insert(0, str(ROOT / 'scripts/lib'))
from environment import read_values
from toolchain import sdk_executable


def sdk(tool):
    root = os.environ.get('UBAA_FLUTTER_HOME')
    config = ROOT / '.env'
    if not root and config.is_file():
        if config.stat().st_mode & 0o777 != 0o600:
            raise SystemExit('请将 .env 权限设为 0600。')
        values = read_values(config, environment={'HOME': str(Path.home())},
                             keys={'UBAA_FLUTTER_HOME'}, expand=True)
        root = values.get('UBAA_FLUTTER_HOME')
    if not root or not Path(root).is_absolute():
        raise SystemExit('请设置 UBAA_FLUTTER_HOME 为 Flutter SDK 的绝对路径。')
    return str(sdk_executable(root, tool))


def child_env():
    env = {k: os.environ[k] for k in (
        'PATH', 'HOME', 'USER', 'TMPDIR', 'LANG', 'LC_ALL', 'DEVELOPER_DIR',
        'CARGO_HOME', 'RUSTUP_HOME', 'PUB_CACHE', 'GEM_HOME', 'GEM_PATH', 'CI',
    ) if k in os.environ}
    env.update(NO_PROXY='127.0.0.1,localhost', FLUTTER_SUPPRESS_ANALYTICS='true')
    return env


def simulator(devices, requested):
    booted = [device['udid'] for runtime, group in devices['devices'].items()
              if runtime.startswith('com.apple.CoreSimulator.SimRuntime.iOS-')
              for device in group if device['state'] == 'Booted'
              and (not requested or device['udid'] == requested)]
    if len(booted) != 1:
        raise SystemExit('请先启动一台 iOS 模拟器；有多台时用 --device 指定已启动的模拟器 UDID。')
    return booted[0]


def verify_product(product, platform):
    contents = product / 'Contents' if platform == 'macos' else product
    info = plistlib.loads((contents / 'Info.plist').read_bytes())
    target = 'macosx' if platform == 'macos' else 'iphonesimulator'
    if info.get('CFBundleIdentifier') != ID or info.get('DTPlatformName') != target:
        raise SystemExit('拒绝启动非模拟校园应用或不匹配的平台。')
    return info['CFBundleExecutable']


@contextmanager
def receivers(relay, state, live):
    """A 可接真实模型，B 始终本机。区分收件方变更与单纯的票据轮换。"""
    previous = json.loads(state.read_text()) if state.exists() else {}
    current, profiles = {}, []
    with ExitStack() as stack:
        for slot in ('A', 'B'):
            use_live = live and slot == 'A'
            old = previous.get(slot, {})
            identity = 'mock'

            def select_port(url, model):
                nonlocal identity
                # 仅本机判断能否沿用同一收件方的授权，不保留真实地址和模型名。
                identity = hashlib.sha256(json.dumps([url, model]).encode()).hexdigest()
                return old['port'] if old.get('identity') == identity else 0

            port = old.get('port', 0) if old.get('identity') == 'mock' else 0
            profile = stack.enter_context(relay(live=use_live, port=port, on_recipient=select_port))
            if use_live and identity == 'mock':
                raise SystemExit('不能确认模型收件方。')
            recipient = old['recipient'] if old.get('identity') == identity else secrets.token_hex(16)
            current[slot] = dict(identity=identity, port=int(profile['baseUrl'].split(':')[-1]),
                                 recipient=recipient)
            label = '真实模型' if use_live else '本机模拟'
            profiles.append(dict(profile, recipient=recipient, name=f'{slot} · {label}'))
        state.write_text(json.dumps(current))
        yield profiles


@contextmanager
def handoff(profile):
    """一次性传递回环票据，不把模型配置放入参数、构建设置、文件或日志。"""
    code = secrets.token_hex(32)
    pending = True

    class Handler(http.server.BaseHTTPRequestHandler):
        def log_message(self, *args):
            pass

        def do_POST(self):
            nonlocal pending
            if not pending or self.path != '/' or self.headers.get('Authorization') != 'Bearer ' + code:
                self.send_error(403)
                return
            pending = False
            body = json.dumps(profile).encode()
            self.send_response(200)
            self.send_header('Cache-Control', 'no-store')
            self.send_header('Content-Length', str(len(body)))
            self.end_headers()
            self.wfile.write(body)

    with http.server.HTTPServer(('127.0.0.1', 0), Handler) as server:
        worker = threading.Thread(target=server.serve_forever, daemon=True)
        worker.start()
        try:
            yield server.server_port, code
        finally:
            server.shutdown()
            worker.join()


def build(platform, device, folder):
    # 保留普通 Flutter 工程的默认目标。模拟入口和标识只交给本次 Xcode 构建。
    env = child_env()
    options = ['--simulator', '--no-codesign'] if device else []
    subprocess.run([sdk('flutter'), 'build', platform, '--debug', '--config-only', *options],
                   cwd=APP, check=True, env=env)
    destination = f'platform=iOS Simulator,id={device}' if device else 'platform=macOS'
    define = base64.b64encode(b'UBAA_UX_SIM=true').decode()
    subprocess.run([
        'xcodebuild', '-workspace', 'Runner.xcworkspace', '-scheme', 'Runner',
        '-configuration', 'Debug', '-destination', destination, '-derivedDataPath', str(folder),
        f'BUILD_DIR={folder}/Build/Products', 'UBAA_SIM_BUILD=1', 'ONLY_ACTIVE_ARCH=YES',
        # 临时签名只使用模拟器或本机身份，不引入正式 App Group 和 Keychain 访问组。
        'CODE_SIGNING_ALLOWED=YES', 'CODE_SIGN_IDENTITY=-', 'DEVELOPMENT_TEAM=',
        'CODE_SIGN_STYLE=Manual', 'CODE_SIGN_ENTITLEMENTS=', 'PROVISIONING_PROFILE_SPECIFIER=',
        'SWIFT_ACTIVE_COMPILATION_CONDITIONS=$(inherited) UBAA_SIM',
        'FLUTTER_TARGET=tool/campus_sim/main.dart', f'DART_DEFINES={define}',
        f'SIM_ID_app={ID}', f'SIM_ID_appex={ID}.widgets',
        'PRODUCT_BUNDLE_IDENTIFIER=$(SIM_ID_$(WRAPPER_EXTENSION):default=$(inherited))',
        'build',
    ], cwd=APP / platform, check=True, env=env)


@contextmanager
def campus(state, args):
    command = [sdk('dart'), str(APP / 'test_ux/support/sim_campus_main.dart'),
               '--state', str(state), '--fixtures', str(ROOT / 'fixtures'), '--fault', args.fault]
    if args.reset:
        command.append('--reset')
    with subprocess.Popen(command, env=child_env(), stdout=subprocess.PIPE, text=True) as server:
        try:
            url = server.stdout.readline().strip()
            match = re.fullmatch(r'http://127\.0\.0\.1:([1-9][0-9]{0,4})', url)
            if not match or int(match[1]) > 65535:
                raise SystemExit('模拟校园没有提供有效的本机地址。')
            yield url
        finally:
            server.terminate()


def launch(product, binary, device, runtime):
    env = child_env()
    if device:
        simctl = ['xcrun', 'simctl']
        subprocess.run([*simctl, 'install', device, str(product)], check=True, env=env)
        env['SIMCTL_CHILD_UBAA_SIMULATOR_ID'] = device
        env.update({f'SIMCTL_CHILD_{k}': v for k, v in runtime.items()})
        command = [*simctl, 'launch', '--console', '--terminate-running-process', device, ID]
    else:
        command = [str(product / 'Contents/MacOS' / binary)]
        env.update(runtime)
    print('请仅使用合成账号。按 Ctrl+C 关闭应用和本机服务。', flush=True)
    with subprocess.Popen(command, env=env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT) as process:
        started = False
        try:
            for line in process.stdout:
                if line.strip() == b'UBAA_SIM:ready':
                    started = True
                    print('模拟校园首帧已显示。', flush=True)
                elif line.startswith(b'UBAA_SIM:failed:'):
                    raise SystemExit('模拟校园启动失败：' + line.decode().split(':')[2])
            if process.wait() != 0 or not started:
                raise SystemExit('模拟应用未正常启动或意外退出。')
        finally:
            process.terminate()


def run(args, local):
    device = None
    if args.platform == 'ios':
        devices = subprocess.check_output(['xcrun', 'simctl', 'list', 'devices', 'booted', '--json'],
                                          env=child_env())
        device = simulator(json.loads(devices), args.device)
    folder = local / 'xcode'
    if not args.no_build:
        build(args.platform, device, folder)
    mode = 'Debug-iphonesimulator' if device else 'Debug'
    products = list((folder / 'Build/Products' / mode).glob('*.app'))
    if len(products) != 1:
        raise SystemExit('没有唯一的调试应用，请去掉 --no-build 重新构建。')
    binary = verify_product(products[0], args.platform)
    relay = runpy.run_path(str(APP / 'test_ux/assistant/run.py'))['model_relay']
    state = local / 'relays.json'
    if args.reset:
        state.unlink(missing_ok=True)
    with receivers(relay, state, args.model) as profiles, \
            campus(local / 'server', args) as url, handoff(profiles) as (port, code):
        runtime = {'UBAA_SIM_CAMPUS': url, 'UBAA_SIM_PORT': str(port), 'UBAA_SIM_CODE': code,
                   'UBAA_SIM_RESET': '1' if args.reset else '0',
                   'UBAA_SIM_INIT_MODELS': '1' if args.init_models else '0'}
        if not device:
            temporary = local / 'tmp'
            temporary.mkdir(mode=0o700, exist_ok=True)
            runtime.update(UBAA_CONFIG_DIR=str(local / 'config'), TMPDIR=str(temporary))
        launch(products[0], binary, device, runtime)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('platform', choices=['macos', 'ios'])
    parser.add_argument('--device', help='已启动的 iOS 模拟器 UDID')
    parser.add_argument('--reset', action='store_true', help='清空此端的模拟校园和模拟应用数据')
    parser.add_argument('--init-models', action='store_true', help='仅为空的模拟模型列表重新配置两个收件方')
    parser.add_argument('--model', action='store_true', help='使用本机配置的真实模型，默认只运行本机 Mock')
    parser.add_argument('--no-build', action='store_true', help='复用本端上次构建的调试应用')
    parser.add_argument('--fault', choices=['none','offline','timeout','expired','ineligible','business','unknown'], default='none')
    args = parser.parse_args()
    if sys.platform != 'darwin' or (args.device and args.platform != 'ios'):
        parser.error('仅在 Mac 上运行；--device 仅用于 iOS 模拟器。')
    if args.model and (os.environ.get('CI') or os.environ.get('GITHUB_ACTIONS')):
        parser.error('CI 禁止真实模型。')
    import fcntl
    os.umask(0o077)
    local = ROOT / '.ubaa_local/campus-sim' / args.platform
    local.mkdir(mode=0o700, parents=True, exist_ok=True)
    with (local / 'running.lock').open('a') as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            raise SystemExit('请先停止该平台的模拟校园。') from None
        signal.signal(signal.SIGTERM, signal.default_int_handler)
        run(args, local)


if __name__ == '__main__':
    try:
        main()
    except KeyboardInterrupt:
        pass
