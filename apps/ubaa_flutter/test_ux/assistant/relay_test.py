"""离线检查本机中继的接收方和临时票据，不读取模型配置。"""
import json
import os
import runpy
import sys
import tempfile
import unittest
from http.client import HTTPConnection
from pathlib import Path
from unittest.mock import patch
from urllib.parse import urlsplit

relay = runpy.run_path(str(Path(__file__).with_name('run.py')))['model_relay']


class RelayTest(unittest.TestCase):
    def setUp(self):
        path = patch.object(sys, 'path', [str(Path(__file__).parent), *sys.path])
        path.start()
        self.addCleanup(path.stop)

    def test_提议和复核严格使用本轮可见的信息(self):
        choose = runpy.run_path(str(Path(__file__).with_name('model.py')))['choose']
        now = {'role': 'system', 'content': '当前北京时间为2026-12-13'}
        msg = {'role': 'user', 'content': '明天的群通知：2026-12-14 16:00 至 17:00 在教学楼 研讨。'}
        request = {'role': 'user', 'content': '把上面通知放进日程。'}
        scope = {'propose_task': {'parameters': {'oneOf': [{'properties': {'task': {'const': 'agenda'}}}]}}}
        self.assertIsNone(choose([now, msg], scope))
        name, call = choose([now, msg, request], scope)
        self.assertEqual((name, call['task'], call['proposal']['source']), ('propose_task', 'agenda', 'previous_notice'))
        self.assertEqual(call['proposal']['title'], '研讨')
        self.assertIsNone(choose([now, request], scope))
        self.assertIsNone(choose([now, msg, request], {'campus_agenda'}))

    def test_对照日期来自用户且不向新会话注入偏好(self):
        choose = runpy.run_path(str(Path(__file__).with_name('model.py')))['choose']
        messages = [{'role': 'system', 'content': '当前北京时间为2026-12-31'},
                    {'role': 'user', 'content': '给我一份2027-01-02的复习计划。只提建议。'}]
        _, req = choose(messages, {'suggest_study_plan'})
        self.assertEqual((req['from'], req['to'], req['start_minute']), ('2027-01-02', '2027-01-03', 480))
        self.assertFalse(req['explicit_window'])

    def test_只记录模型耗时与工具往返边界(self):
        with tempfile.TemporaryDirectory() as tmp:
            folder = Path(tmp)
            (folder / 'turn').write_text('1')
            measurement = runpy.run_path(str(Path(__file__).with_name('model.py')), init_globals={'folder': folder})['Measurement']
            m = measurement({'messages': [], 'tools': [{'function': {'name': 'campus_agenda'}}]})
            call = {'id': 'private-id', 'function': {'name': 'campus_agenda', 'arguments': 'private-args'}}
            m.frame(json.dumps({'choices': [{'delta': {'tool_calls': [call]}}]}))
            m.save(200)
            rows = (folder / 'counts').read_text()
            self.assertNotIn('private', rows)
            row = json.loads(rows)
            self.assertGreaterEqual(row['end'], row['start'])
            self.assertEqual(row['tools'], ['campus_agenda'])
            self.assertLessEqual(row['call_start'], row['end'])

    def test_中继只持久化声明过的分类标志并能定位核对分歧(self):
        with tempfile.TemporaryDirectory() as tmp:
            folder = Path(tmp)
            (folder / 'turn').write_text('2')
            model = runpy.run_path(str(Path(__file__).with_name('model.py')), init_globals={'folder': folder})
            def record(tool, fields, args):
                body = {'messages': [{'role': 'user', 'content': 'private-prompt'}], 'tools': [
                    {'function': {'name': tool, 'parameters': {'properties': fields}}}]}
                m = model['Measurement'](body)
                for part in [args[:5], args[5:]]:
                    call = {'index': 0, 'id': 'private-id', 'function': {'name': tool, 'arguments': part}}
                    m.frame(json.dumps({'choices': [{'delta': {'tool_calls': [call], 'content': 'private-result'}}]}))
                m.save(200)
                data = (folder / 'counts').read_text()
                self.assertNotIn('private', data)
                return json.loads(data.splitlines()[-1])['trace'][0]
            first = record('propose_task', {}, json.dumps({'task': 'agenda', 'proposal': {
                'operation': 'move', 'recent': True, 'minutes': 60, 'title': 'private-title'}}))
            self.assertEqual(first['family'], 'agenda')
            self.assertTrue(first['recent'])
            self.assertTrue(first['hasTitle'])
            other = record('submit', {'operation': {}}, '{"operation":"cancel","recent":false,"kind":"private-kind"}')
            self.assertEqual(other['kind'], 'other')
            self.assertIn('operation', other['changed'])
            self.assertIn('recent', other['changed'])
            self.assertIn('hasTitle', other['changed'])
            (folder / 'turn').write_text('3')
            memory = record('personal_memory', {}, '{"action":"remember","topic":"private-topic","directive":"private-prompt"}')
            self.assertEqual(memory['directive'], 'present')
            self.assertEqual(memory['topic'], 'ungrounded')
            self.assertFalse(memory['hasWindow'])
            review = record('submit', {'action': {}}, '{"action":"none"}')
            self.assertIn('action', review['changed'])
            study = record('propose_task', {}, '{"task":"study","request":{"sessions":2,"explicit_window":true}}')
            self.assertTrue(study['multiple'])
            self.assertFalse(study['complete'])
            review = record('submit', {'intent': {}}, '{"intent":"question"}')
            self.assertEqual(review['intent'], 'question')
            self.assertFalse(review['hasRequest'])
            self.assertEqual(record('submit', {}, 'private-invalid'), {'invalid': True})
            self.assertEqual(record('private-tool', {}, '{}'), {'unsupported': True})

    def test_合成专用探针能记录流式调用而不留问题(self):
        with tempfile.TemporaryDirectory() as tmp:
            folder = Path(tmp)
            (folder / 'turn').write_text('1')
            with relay(folder=folder) as profile:
                url = urlsplit(profile['baseUrl'])
                client = HTTPConnection(url.hostname, url.port, timeout=5)
                self.addCleanup(client.close)
                args = ('action', 'kind', 'topic', 'text', 'directive', 'study_window')
                tool = dict(name='personal_memory', parameters=dict(properties=dict.fromkeys(args, {})))
                body = dict(messages=[dict(role='user', content='请记住我不喜欢早八自习。')],
                            tools=[dict(function=tool)], stream=True)
                client.request('POST', '/v1/chat/completions', json.dumps(body),
                               {'Authorization': 'Bearer ' + profile['apiKey']})
                response = client.getresponse()
                self.assertEqual(response.status, 200)
                response.read()
                stats = (folder / 'counts').read_text()
                self.assertFalse(profile['apiKey'] in stats or '早八' in json.dumps(json.loads(stats), ensure_ascii=False))
                event = json.loads(stats)['trace'][0]
                self.assertTrue(event['hasWindow'])
                self.assertFalse(event['permitsEarly'])
                self.assertFalse(event['allowsFirstHour'])
                self.assertTrue(event['allowsNextHour'])

    def test_重启保留地址并作废旧票据(self):
        with relay() as first:
            url = urlsplit(first['baseUrl'])
            self.assertEqual(url.hostname, '127.0.0.1')
            self.assertTrue(url.port)
        with relay(port=url.port) as second:
            self.assertTrue(first['baseUrl'] == second['baseUrl'])
            self.assertTrue(first['apiKey'] != second['apiKey'])
            self.assertEqual(second['model'], 'demo')
            client = HTTPConnection(url.hostname, url.port, timeout=5)
            self.addCleanup(client.close)
            client.request('POST', '/v1/chat/completions', b'{}', {'Authorization': 'Bearer ' + first['apiKey']})
            self.assertEqual(client.getresponse().status, 403)

    def test_仅启用真实模式时在本机区分接收方(self):
        seen = []
        def check(url, model):
            seen.append((url, model))
            return 0
        with relay(on_recipient=check):
            self.assertFalse(seen)
        fake = dict(UBAA_AI_API_URL='https://example.invalid', UBAA_AI_API_MODEL='synthetic', UBAA_AI_API_KEY='unused')
        with patch.dict(relay.__wrapped__.__globals__, live_config=lambda live: fake), relay(live=True, on_recipient=check) as profile:
            self.assertEqual(seen, [('https://example.invalid', 'synthetic')])
            self.assertEqual(profile['model'], 'demo')
            self.assertTrue(profile['apiKey'] != fake['UBAA_AI_API_KEY'])

    def test_CI拒绝真实模型(self):
        with patch.dict(os.environ, {'CI': 'true'}), self.assertRaisesRegex(SystemExit, 'CI 禁止真实模型'):
            with relay(live=True):
                self.fail('CI 不应启动真实模型中继')


if __name__ == '__main__':
    unittest.main()
