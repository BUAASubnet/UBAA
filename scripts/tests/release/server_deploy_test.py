"""服务器下载完整性、构建号不可覆盖和分发完成条件。"""
import os
import hashlib
import importlib.util
import io
import json
from pathlib import Path
import subprocess
import tarfile
import tempfile
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[3]
spec = importlib.util.spec_from_file_location('server_deploy', ROOT / 'scripts/server/deploy.py')
deploy = importlib.util.module_from_spec(spec)
spec.loader.exec_module(deploy)


class DeployTest(unittest.TestCase):
    def setUp(self):
        parent = Path(os.environ.get('UBAA_TEST_TMP') or ROOT / 'target/test_tmp') / 'server_deploy'
        parent.mkdir(parents=True, exist_ok=True)
        temporary = tempfile.TemporaryDirectory(dir=parent)
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)
        self.enterContext(patch.object(deploy, 'ROOT', self.root / 'server'))
        self.enterContext(patch.object(deploy, 'STATE', self.root / 'state'))
        deploy.STATE.mkdir()
        self.run = self.enterContext(patch.object(deploy, 'run'))
        self.folder = self.root / 'staging'
        self.folder.mkdir()
        self.manifest = {'version': '2.0.0', 'build': '2007', 'commit': 'a' * 40, 'assets': [
            {'name': 'package.apk', 'size': 4, 'sha256': hashlib.sha256(b'test').hexdigest()}]}
        self.file = self.folder / 'package.apk'
        self.file.write_bytes(b'test')
        self.destination = deploy.ROOT / 'downloads/releases/v2.0.0/2007'

    def test_下载损坏时不调用云盘发布(self):
        self.file.write_bytes(b'xxxx')
        with self.assertRaisesRegex(ValueError, '清单不符'):
            deploy.release(self.folder, self.manifest)
        self.run.assert_not_called()

    def test_构建号已有不同内容时拒绝覆盖(self):
        self.destination.mkdir(parents=True)
        (self.destination / self.file.name).write_bytes(b'old!')
        with self.assertRaisesRegex(ValueError, '构建号'):
            deploy.release(self.folder, self.manifest)
        self.assertEqual((self.destination / self.file.name).read_bytes(), b'old!')
        self.run.assert_not_called()

    def test_云盘失败时不能标记分发完成(self):
        self.run.side_effect = [None, RuntimeError('合成上传失败')]
        with self.assertRaises(RuntimeError):
            deploy.release(self.folder, self.manifest)
        self.assertFalse((self.destination / 'distribution.json').exists())
        self.assertTrue((self.destination / 'release.json').exists())

    def test_成功分发后保留清单和完成标记(self):
        deploy.release(self.folder, self.manifest)
        self.assertEqual(json.loads((self.destination / 'release.json').read_text()), self.manifest)
        self.assertTrue(json.loads((self.destination / 'distribution.json').read_text())['complete'])
        self.assertIn('/opt/ubaa/bin/bhpan-publish', self.run.call_args.args)

    def test_文档换版后保留缓存页面引用的旧静态资源(self):
        (deploy.ROOT / 'docs').mkdir(parents=True)
        for identifier in ['old', 'new']:
            source = self.root / identifier
            (source / 'assets').mkdir(parents=True)
            (source / 'assets' / (identifier + '.js')).write_text(identifier)
            deploy.docs(source, identifier)
        self.assertEqual((deploy.ROOT / 'docs/assets/old.js').read_text(), 'old')
        self.assertEqual((deploy.ROOT / 'docs/assets/new.js').read_text(), 'new')
        self.assertEqual((deploy.ROOT / 'docs/current').resolve(), deploy.ROOT / 'docs/new')

    def content(self, app_store=None, github=None, announcements=()):
        return {'channels': {'github': github, 'app_store': app_store, 'app_gallery': None},
                'announcements': list(announcements)}

    def live(self):
        return json.loads((deploy.STATE / 'content.json').read_text())

    def package(self, content):
        folder = self.root / 'package'
        folder.mkdir()
        (folder / 'content.json').write_text(json.dumps(content))
        with tarfile.open(folder / 'app_service.tar.gz', 'w:gz') as archive:
            archive.add(folder / 'content.json', arcname='content.json')
        return folder

    def test_应用部署保留线上已发布的渠道和公告(self):
        published = self.content(app_store={'latest_version': '2.0.2'}, announcements=[{'id': 'a'}])
        deploy.atomic_json(deploy.STATE / 'content.json', published)
        with patch.object(deploy, 'healthy', return_value=True):
            deploy.application(self.package(self.content()), 'next')
        self.assertEqual(self.live(), published)

    def test_首次应用部署用包内内容初始化(self):
        initial = self.content(app_store={'latest_version': '2.0.0'})
        with patch.object(deploy, 'healthy', return_value=True):
            deploy.application(self.package(initial), 'first')
        self.assertEqual(self.live(), initial)

    def test_内容发布替换渠道和公告并保留正式发布的GitHub渠道(self):
        github = {'latest_version': '2.0.2+2020'}
        deploy.atomic_json(deploy.STATE / 'content.json', self.content(github=github))
        deploy.atomic_json(deploy.STATE / 'published.json', {})
        incoming = self.content(app_store={'latest_version': '2.0.3'}, announcements=[{'id': 'b'}])
        with patch.object(deploy, 'healthy', return_value=True):
            deploy.content(incoming)
        self.assertEqual(self.live(), {**incoming, 'channels': {**incoming['channels'], 'github': github}})
        self.run.assert_any_call('systemctl', 'restart', 'ubaa-app.service')

    def test_内容发布保留GitHub发布元数据并合并最低版本门控与平台覆盖(self):
        github = {
            'latest_version': '2.0.2+2020',
            'min_supported_version': '2.0.0',
            'url': 'https://www.ubaa.top/download',
            'release_notes': '正式发布说明',
        }
        deploy.atomic_json(deploy.STATE / 'content.json', self.content(github=github))
        deploy.atomic_json(deploy.STATE / 'published.json', {})
        incoming = self.content(
            github={
                'latest_version': '9.9.9',
                'min_supported_version': '2.0.2',
                'url': 'https://example.invalid/ignored',
                'release_notes': '应被忽略',
                'platforms': {
                    'android': {'min_supported_version': '2.0.2+2020'},
                    'linux': {'min_supported_version': None},
                },
            },
            app_store={'latest_version': '2.0.3'},
        )
        with patch.object(deploy, 'healthy', return_value=True):
            deploy.content(incoming)
        self.assertEqual(self.live()['channels']['github'], {
            'latest_version': '2.0.2+2020',
            'url': 'https://www.ubaa.top/download',
            'release_notes': '正式发布说明',
            'min_supported_version': '2.0.2',
            'platforms': {
                'android': {'min_supported_version': '2.0.2+2020'},
                'linux': {'min_supported_version': None},
            },
        })
        clear = self.content(
            github={'min_supported_version': None, 'url': 'https://www.ubaa.top/download'},
            app_store={'latest_version': '2.0.3'},
        )
        with patch.object(deploy, 'healthy', return_value=True):
            deploy.content(clear)
        self.assertEqual(self.live()['channels']['github'], {
            'latest_version': '2.0.2+2020',
            'url': 'https://www.ubaa.top/download',
            'release_notes': '正式发布说明',
            'min_supported_version': None,
        })

    def test_内容发布拒绝高于已发布版本的GitHub最低版本门控(self):
        github = {
            'latest_version': '2.0.2+2020',
            'min_supported_version': None,
            'url': 'https://www.ubaa.top/download',
            'release_notes': '正式发布说明',
        }
        previous = self.content(github=github)
        deploy.atomic_json(deploy.STATE / 'content.json', previous)
        deploy.atomic_json(deploy.STATE / 'published.json', {})
        for invalid_github in [
            {'min_supported_version': '2.0.2+2021', 'url': 'https://www.ubaa.top/download'},
            {'min_supported_version': '2.1.0', 'url': 'https://www.ubaa.top/download'},
            {
                'min_supported_version': None,
                'url': 'https://www.ubaa.top/download',
                'platforms': {'android': {'min_supported_version': '2.0.3'}},
            },
        ]:
            with self.assertRaisesRegex(ValueError, 'min_supported_version 不能高于已发布版本'):
                deploy.content(self.content(github=invalid_github))
        self.assertEqual(self.live(), previous)
        self.run.assert_not_called()

    def test_内容发布健康检查失败时恢复原内容(self):
        previous = self.content(app_store={'latest_version': '2.0.2'})
        deploy.atomic_json(deploy.STATE / 'content.json', previous)
        with patch.object(deploy, 'healthy', return_value=False), self.assertRaises(RuntimeError):
            deploy.content(self.content())
        self.assertEqual(self.live(), previous)

    def test_内容发布首次重启失败时恢复原内容(self):
        previous = self.content(app_store={'latest_version': '2.0.2'})
        deploy.atomic_json(deploy.STATE / 'content.json', previous)
        restarts = []

        def run_side_effect(*args, **kwargs):
            if args == ('systemctl', 'restart', 'ubaa-app.service'):
                restarts.append(args)
                if len(restarts) == 1:
                    raise subprocess.CalledProcessError(1, args)

        self.run.side_effect = run_side_effect
        with self.assertRaises(RuntimeError):
            deploy.content(self.content(app_store={'latest_version': '2.0.3'}))
        self.assertEqual(self.live(), previous)
        self.assertEqual(len(restarts), 2)

    def test_应用部署首次重启失败时恢复原应用指针(self):
        previous_dir = deploy.ROOT / 'app_service/prev'
        previous_dir.mkdir(parents=True)
        link = deploy.ROOT / 'app_service/current'
        deploy.point(link, previous_dir)
        restarts = []

        def run_side_effect(*args, **kwargs):
            if args == ('systemctl', 'restart', 'ubaa-app.service'):
                restarts.append(args)
                if len(restarts) == 1:
                    raise subprocess.CalledProcessError(1, args)

        self.run.side_effect = run_side_effect
        with self.assertRaises(RuntimeError):
            deploy.application(self.package(self.content()), 'next')
        self.assertEqual(link.resolve(), previous_dir.resolve())
        self.assertFalse((deploy.STATE / 'content.json').exists())
        self.assertEqual(len(restarts), 2)

    def test_内容发布拒绝不完整的结构且不改写线上内容(self):
        previous = self.content()
        deploy.atomic_json(deploy.STATE / 'content.json', previous)
        for invalid in [{'channels': {'github': None}, 'announcements': []},
                        {'channels': previous['channels'], 'announcements': {}},
                        {**previous, 'extra': 1}]:
            with self.assertRaises(ValueError):
                deploy.content(invalid)
        self.assertEqual(self.live(), previous)
        self.run.assert_not_called()

    def test_正式发布基于线上内容更新GitHub渠道(self):
        manifest = {'version': '2.0.3', 'build': '2030', 'notes': '- 新增功能。'}
        directory = deploy.ROOT / 'downloads/releases/v2.0.3/2030'
        directory.mkdir(parents=True)
        deploy.atomic_json(directory / 'release.json', manifest)
        deploy.atomic_json(directory / 'distribution.json', {'complete': True})
        (deploy.ROOT / 'app_service/current').mkdir(parents=True)
        deploy.atomic_json(deploy.ROOT / 'app_service/current/content.json', self.content())
        live = self.content(app_store={'latest_version': '2.0.2'}, announcements=[{'id': 'c'}])
        deploy.atomic_json(deploy.STATE / 'content.json', live)
        with patch.object(deploy.urllib.request, 'urlopen',
                          return_value=io.BytesIO(json.dumps(manifest).encode())):
            deploy.publish('v2.0.3')
        result = self.live()
        self.assertEqual(result['channels']['github']['latest_version'], '2.0.3+2030')
        self.assertIsNone(result['channels']['github']['min_supported_version'])
        self.assertEqual(result['channels']['github']['release_notes'], '- 新增功能。')
        self.assertEqual(result['channels']['app_store'], live['channels']['app_store'])
        self.assertEqual(result['announcements'], live['announcements'])

    def test_正式发布保留线上GitHub最低版本门控与平台覆盖(self):
        manifest = {'version': '2.0.3', 'build': '2030', 'notes': '- 新增功能。'}
        directory = deploy.ROOT / 'downloads/releases/v2.0.3/2030'
        directory.mkdir(parents=True)
        deploy.atomic_json(directory / 'release.json', manifest)
        deploy.atomic_json(directory / 'distribution.json', {'complete': True})
        live = self.content(github={
            'latest_version': '2.0.2+2020',
            'min_supported_version': '2.0.1',
            'url': 'https://www.ubaa.top/download',
            'release_notes': '旧说明',
            'platforms': {'android': {'min_supported_version': '2.0.2'}},
        })
        deploy.atomic_json(deploy.STATE / 'content.json', live)
        with patch.object(deploy.urllib.request, 'urlopen',
                          return_value=io.BytesIO(json.dumps(manifest).encode())):
            deploy.publish('v2.0.3')
        self.assertEqual(self.live()['channels']['github'], {
            'latest_version': '2.0.3+2030',
            'url': 'https://www.ubaa.top/download',
            'release_notes': '- 新增功能。',
            'min_supported_version': '2.0.1',
            'platforms': {'android': {'min_supported_version': '2.0.2'}},
        })

    def test_正式发布版本低于线上最低版本门控时不改写线上状态(self):
        manifest = {'version': '2.0.2', 'build': '2020', 'notes': '- 旧版本。'}
        directory = deploy.ROOT / 'downloads/releases/v2.0.2/2020'
        directory.mkdir(parents=True)
        deploy.atomic_json(directory / 'release.json', manifest)
        deploy.atomic_json(directory / 'distribution.json', {'complete': True})
        live = self.content(github={
            'latest_version': '2.0.3+2030',
            'min_supported_version': '2.0.3',
            'url': 'https://www.ubaa.top/download',
            'release_notes': '新说明',
        })
        deploy.atomic_json(deploy.STATE / 'content.json', live)
        with patch.object(deploy.urllib.request, 'urlopen',
                          return_value=io.BytesIO(json.dumps(manifest).encode())):
            with self.assertRaisesRegex(ValueError, 'min_supported_version 不能高于已发布版本'):
                deploy.publish('v2.0.2')
        self.assertEqual(self.live(), live)
        self.assertFalse((deploy.STATE / 'published.json').exists())
        self.run.assert_not_called()

    def test_正式发布清单缺少更新说明时不改写线上内容(self):
        manifest = {'version': '2.0.3', 'build': '2030'}
        directory = deploy.ROOT / 'downloads/releases/v2.0.3/2030'
        directory.mkdir(parents=True)
        deploy.atomic_json(directory / 'release.json', manifest)
        deploy.atomic_json(directory / 'distribution.json', {'complete': True})
        live = self.content()
        deploy.atomic_json(deploy.STATE / 'content.json', live)
        with patch.object(deploy.urllib.request, 'urlopen',
                          return_value=io.BytesIO(json.dumps(manifest).encode())):
            with self.assertRaisesRegex(ValueError, '更新说明'):
                deploy.publish('v2.0.3')
        self.assertEqual(self.live(), live)
        self.run.assert_not_called()


    def test_应用部署禁用npm生命周期脚本且不覆写特权部署入口(self):
        with patch.object(deploy, 'healthy', return_value=True):
            deploy.application(self.package(self.content()), 'secure')
        npm_calls = [call.args for call in self.run.call_args_list if 'npm' in call.args]
        self.assertEqual(len(npm_calls), 1)
        self.assertIn('--ignore-scripts', npm_calls[0])
        self.assertFalse(any('/usr/local/lib/ubaa/deploy.py' in call.args for call in self.run.call_args_list))

    def test_受限docs角色仅允许文档与内容部署(self):
        for operation in ('app', 'release', 'publish'):
            payload = json.dumps({'operation': operation, 'run': '1', 'sha': 'a' * 40})
            with patch.object(deploy.sys, 'stdin', io.StringIO(payload)):
                with self.assertRaisesRegex(ValueError, '无权'):
                    deploy.main(['--role', 'docs'])
        payload = json.dumps({'operation': 'content', 'run': '1', 'sha': 'a' * 40, 'content': self.content()})
        with patch.object(deploy.sys, 'stdin', io.StringIO(payload)), patch.object(deploy, 'content') as content_fn:
            deploy.main(['--role', 'docs'])
        content_fn.assert_called_once()


if __name__ == '__main__':
    unittest.main()
