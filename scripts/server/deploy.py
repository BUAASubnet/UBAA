#!/usr/bin/env python3
"""服务器固定部署入口，仅接收部署密钥通过标准输入传入的运行描述。"""
import argparse
import fcntl
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tarfile
import tempfile
import time
import urllib.parse
import urllib.request
import zipfile

ROOT = Path('/srv/ubaa')
STATE = Path('/var/lib/ubaa')


def run(*args, **kwargs):
    return subprocess.run(args, check=True, **kwargs)


def atomic_json(path, data):
    temporary = path.with_suffix('.pending')
    temporary.write_text(json.dumps(data, ensure_ascii=False, indent=2) + '\n')
    temporary.replace(path)


def point(link, target):
    temporary = link.with_name(link.name + '.pending')
    temporary.unlink(missing_ok=True)
    temporary.symlink_to(target)
    temporary.replace(link)


CHANNELS = ('github', 'app_store', 'app_gallery')
PLATFORMS = frozenset(('android', 'ios', 'ohos', 'macos', 'windows', 'linux'))
STABLE_VERSION_RE = re.compile(r'^\d+\.\d+\.\d+(?:\+\d+)?$')


def stable_version_key(version):
    if not isinstance(version, str) or len(version) > 48 or not STABLE_VERSION_RE.fullmatch(version):
        raise ValueError('无效的正式版本号')
    release, _, build = version.partition('+')
    return (*map(int, release.split('.')), int(build or '0'))


def extract_github_policy(channel):
    if channel is None:
        return None, None
    if not isinstance(channel, dict):
        raise ValueError('无效的 GitHub 渠道配置')
    minimum = channel.get('min_supported_version')
    if minimum is not None:
        stable_version_key(minimum)
    platforms_raw = channel.get('platforms')
    if platforms_raw is None:
        return minimum, None
    if not isinstance(platforms_raw, dict):
        raise ValueError('无效的 GitHub 平台覆盖配置')
    platforms = {}
    for platform, override in platforms_raw.items():
        if platform not in PLATFORMS or not isinstance(override, dict):
            raise ValueError('无效的 GitHub 平台覆盖配置')
        if 'min_supported_version' in override:
            override_min = override['min_supported_version']
            if override_min is not None:
                stable_version_key(override_min)
            platforms[platform] = {'min_supported_version': override_min}
    return minimum, platforms or None


def merge_github_channel(release_channel, policy_channel):
    merged = {
        key: value
        for key, value in release_channel.items()
        if key not in ('min_supported_version', 'platforms')
    }
    minimum, platforms = extract_github_policy(policy_channel)
    latest = merged.get('latest_version')
    latest_key = stable_version_key(latest) if latest is not None else None
    if minimum is not None and latest_key is not None and stable_version_key(minimum) > latest_key:
        raise ValueError('GitHub 渠道的 min_supported_version 不能高于已发布版本')
    merged['min_supported_version'] = minimum
    if platforms is not None:
        for platform, override in platforms.items():
            override_min = override['min_supported_version']
            if override_min is not None and latest_key is not None and stable_version_key(override_min) > latest_key:
                raise ValueError(f'GitHub 渠道 {platform} 的 min_supported_version 不能高于已发布版本')
        merged['platforms'] = platforms
    return merged


def write_content(content):
    path = STATE / 'content.json'
    atomic_json(path, content)
    run('chown', 'ubaa:ubaa', str(path))


def validate_content(content):
    # 完整合同校验由 CI 的内容检查完成，这里只拒绝结构错误，避免写坏线上配置。
    if (not isinstance(content, dict) or set(content) != {'channels', 'announcements'}
            or not isinstance(content['channels'], dict) or set(content['channels']) != set(CHANNELS)
            or not all(value is None or isinstance(value, dict) for value in content['channels'].values())
            or not isinstance(content['announcements'], list)
            or not all(isinstance(item, dict) for item in content['announcements'])):
        raise ValueError('无效的应用服务内容')


def content(incoming):
    validate_content(incoming)
    path = STATE / 'content.json'
    previous = path.read_text() if path.exists() else None
    incoming = json.loads(json.dumps(incoming))
    # GitHub 渠道的版本、地址和更新说明由正式发布事件维护；内容发布仅更新其最低版本门控策略。
    if previous is not None and (STATE / 'published.json').exists():
        live_github = json.loads(previous)['channels']['github']
        incoming_github = incoming['channels']['github']
        if incoming_github is None:
            incoming['channels']['github'] = live_github
        elif isinstance(live_github, dict):
            incoming['channels']['github'] = merge_github_channel(live_github, incoming_github)
    write_content(incoming)
    try:
        run('systemctl', 'restart', 'ubaa-app.service')
        restarted = healthy()
    except subprocess.CalledProcessError:
        restarted = False
    if not restarted:
        if previous is None:
            path.unlink(missing_ok=True)
        else:
            path.write_text(previous)
        run('systemctl', 'restart', 'ubaa-app.service')
        raise RuntimeError('内容发布后重启或健康检查失败，已恢复原内容')


def download(url, destination):
    parsed = urllib.parse.urlsplit(url)
    if parsed.scheme != 'https' or not parsed.hostname or not (
        parsed.hostname.endswith('.blob.core.windows.net')
        or parsed.hostname.endswith('.githubusercontent.com')):
        raise ValueError('不是 GitHub 产物下载地址')
    # 临时签名地址仅走 stdin，日志与进程参数不包含签名。
    run('curl', '--noproxy', '*', '--fail', '--silent', '--show-error', '--location',
        '--connect-timeout', '20', '--max-time', '1800', '--retry', '3',
        '--config', '-', '--output', str(destination),
        input='url = ' + json.dumps(url) + '\n', text=True)


def extract(artifacts, folder):
    for index, artifact in enumerate(artifacts):
        archive = folder / f'{index}.zip'
        download(artifact['url'], archive)
        with zipfile.ZipFile(archive) as package:
            for entry in package.infolist():
                path = Path(entry.filename)
                if path.is_absolute() or '..' in path.parts:
                    raise ValueError('无效的产物路径')
                if entry.is_dir():
                    continue
                target = folder / path
                if target.exists():
                    raise ValueError('产物包含重复路径')
                target.parent.mkdir(parents=True, exist_ok=True)
                with package.open(entry) as source, target.open('wb') as output:
                    shutil.copyfileobj(source, output)
        archive.unlink()


def healthy():
    for _ in range(20):
        try:
            with urllib.request.urlopen('http://127.0.0.1:10080/healthz', timeout=2) as response:
                if response.status == 200:
                    return True
        except OSError:
            pass
        time.sleep(1)
    return False


def application(folder, identifier):
    destination = ROOT / 'app_service' / identifier
    destination.mkdir(parents=True, exist_ok=False)
    with tarfile.open(folder / 'app_service.tar.gz') as package:
        package.extractall(destination, filter='data')
    run('chown', '-R', 'ubaa:ubaa', str(destination))
    run('runuser', '-u', 'ubaa', '--', 'npm', 'ci', '--omit=dev', '--ignore-scripts', '--no-audit', '--no-fund', cwd=destination)
    run('systemd-run', '--quiet', '--wait', '--pipe', '--collect',
        '--property=User=ubaa', '--property=EnvironmentFile=/etc/ubaa/service.env',
        '/usr/local/bin/node', str(destination / '.generated/build/server.js'), '--migrate')
    publisher = folder / 'bhpan-publish'
    if publisher.exists():
        run('install', '-m', '755', str(publisher), '/opt/ubaa/bin/bhpan-publish')
    link = ROOT / 'app_service/current'
    previous = link.resolve() if link.exists() else None
    content_path = STATE / 'content.json'
    # 渠道和公告由 dev 内容发布维护，应用部署只在首次部署时用包内内容初始化。
    initialized = not content_path.exists()
    if initialized:
        write_content(json.loads((destination / 'content.json').read_text()))
    point(link, destination)
    try:
        run('systemctl', 'restart', 'ubaa-app.service')
        restarted = healthy()
    except subprocess.CalledProcessError:
        restarted = False
    if not restarted:
        if initialized:
            content_path.unlink(missing_ok=True)
        if previous:
            point(link, previous)
            run('systemctl', 'restart', 'ubaa-app.service')
        raise RuntimeError('新服务重启或健康检查失败，已恢复原应用版本')


def docs(folder, identifier):
    destination = ROOT / 'docs' / identifier
    shutil.move(str(folder), destination)
    # 缓存中的旧 HTML 仍会引用旧摘要文件，静态资源跨版本保留。
    shutil.copytree(destination / 'assets', ROOT / 'docs/assets', dirs_exist_ok=True)
    run('chmod', '-R', 'a+rX', str(ROOT / 'docs/assets'))
    run('chmod', '-R', 'a+rX', str(destination))
    point(ROOT / 'docs/current', destination)


def release(folder, manifest):
    version, build = manifest['version'], str(manifest['build'])
    if not re.fullmatch(r'\d+\.\d+\.\d+', version) or not build.isdecimal():
        raise ValueError('无效的发布版本')
    destination = ROOT / 'downloads/releases' / ('v' + version) / build
    destination.mkdir(parents=True, exist_ok=True)
    for asset in manifest['assets']:
        name = asset['name']
        if Path(name).name != name:
            raise ValueError('无效文件名')
        matches = list(folder.rglob(name))
        if len(matches) != 1:
            raise ValueError('发布产物不完整')
        source = matches[0]
        for candidate in [source, *([destination / name] if (destination / name).exists() else [])]:
            with candidate.open('rb') as stream:
                digest = hashlib.file_digest(stream, 'sha256').hexdigest()
            if candidate.stat().st_size != asset['size'] or digest != asset['sha256']:
                raise ValueError('发布产物与清单不符，构建号不可复用')
        if not (destination / name).exists():
            shutil.move(source, destination / name)
    atomic_json(destination / 'release.json', manifest)
    run('chmod', '-R', 'a+rX', str(destination))
    # 发布程序通过 facade 执行 Direct 上传，学校凭据仅由服务器读取。
    run('systemd-run', '--quiet', '--wait', '--pipe', '--collect',
        '--property=User=ubaa', '--property=EnvironmentFile=/etc/ubaa/bhpan.env',
        '/opt/ubaa/bin/bhpan-publish', str(destination))
    atomic_json(destination / 'distribution.json', {'complete': True, 'build': build})


def publish(tag):
    candidates = ROOT / 'downloads/releases' / tag
    if not re.fullmatch(r'v\d+\.\d+\.\d+', tag):
        raise ValueError('无效发布标签')
    # 发布事件必须与 GitHub 已公开 Release 的清单完全对应，不能取目录中的最新构建。
    url = f'https://github.com/BUAASubnet/UBAA/releases/download/{tag}/release.json'
    with urllib.request.urlopen(url, timeout=60) as response:
        manifest = json.load(response)
    build = str(manifest['build'])
    if not build.isdecimal():
        raise ValueError('无效构建号')
    notes = manifest.get('notes')
    if not isinstance(notes, str) or not notes.strip():
        raise ValueError('发布清单缺少更新说明')
    directory = candidates / build
    if not (directory / 'distribution.json').exists() or json.loads((directory / 'release.json').read_text()) != manifest:
        raise ValueError('公开 Release 尚未完成服务器和云盘分发')
    live = STATE / 'content.json'
    source = live if live.exists() else ROOT / 'app_service/current/content.json'
    current_content = json.loads(source.read_text())
    release_github = {
        'latest_version': manifest['version'] + '+' + build,
        'url': 'https://www.ubaa.top/download',
        'release_notes': notes,
    }
    current_content['channels']['github'] = merge_github_channel(
        release_github,
        current_content['channels'].get('github'),
    )
    atomic_json(STATE / 'published.json', manifest)
    run('chown', 'ubaa:ubaa', str(STATE / 'published.json'))
    write_content(current_content)
    run('systemctl', 'restart', 'ubaa-app.service')


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--role', choices=('full', 'docs'), default='full')
    args = parser.parse_args(argv)
    os.umask(0o022)
    payload = json.load(sys.stdin)
    operation = payload['operation']
    if operation not in ('app', 'docs', 'release', 'publish', 'content'):
        raise ValueError('无效部署操作')
    if args.role == 'docs' and operation not in ('docs', 'content'):
        raise ValueError('当前部署角色无权执行该操作')
    if not str(payload['run']).isdecimal() or not re.fullmatch('[a-f0-9]{40}', payload['sha']):
        raise ValueError('无效运行标识')
    ROOT.mkdir(parents=True, exist_ok=True)
    with (ROOT / 'deploy.lock').open('w') as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        if operation == 'publish':
            publish(payload['tag'])
        elif operation == 'content':
            content(payload['content'])
        else:
            staging = ROOT / 'staging'
            staging.mkdir(exist_ok=True, mode=0o700)
            with tempfile.TemporaryDirectory(dir=staging) as temporary:
                folder = Path(temporary)
                extract(payload['artifacts'], folder)
                identifier = str(payload['run']) + '-' + payload['sha'][:12] + '-' + str(time.time_ns())
                if operation == 'app':
                    application(folder, identifier)
                elif operation == 'docs':
                    docs(folder, identifier)
                else:
                    release(folder, payload['manifest'])
        print('服务器部署完成：' + operation, flush=True)


if __name__ == '__main__':
    try:
        main()
    except Exception as error:
        # 下载地址和学校认证上下文不进入 Actions 日志。
        print('服务器部署失败：' + type(error).__name__, file=sys.stderr)
        sys.exit(1)
