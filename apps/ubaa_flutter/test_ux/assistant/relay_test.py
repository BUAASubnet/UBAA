"""离线检查本机中继的接收方和临时票据，不读取模型配置。"""

import json
import os
import runpy
import sys
import tempfile
import unittest
from concurrent.futures import ThreadPoolExecutor
from contextlib import nullcontext, redirect_stderr, redirect_stdout
from decimal import Decimal
from http.client import HTTPConnection
from io import StringIO
from pathlib import Path
from unittest.mock import Mock, patch
from urllib.parse import urlsplit

relay = runpy.run_path(str(Path(__file__).with_name('run.py')))['model_relay']


def exchange(profile, body, key=None):
    url = urlsplit(profile['baseUrl'])
    client = HTTPConnection(url.hostname, url.port, timeout=5)
    try:
        client.request(
            'POST', '/v1/chat/completions', json.dumps(body), {'Authorization': 'Bearer ' + (key or profile['apiKey'])}
        )
        response = client.getresponse()
        return response.status, response.read()
    finally:
        client.close()


def request(profile, key=None):
    return exchange(profile, dict(messages=[dict(role='user', content='合成问题')]), key)[0]


class AssistantTest(unittest.TestCase):
    def setUp(self):
        path = patch.object(sys, 'path', [str(Path(__file__).parent), *sys.path])
        path.start()
        self.addCleanup(path.stop)


class MetricsTest(AssistantTest):
    def test_流式用量跨帧保留分项且同一工具只计一次(self):
        with tempfile.TemporaryDirectory() as tmp:
            folder = Path(tmp)
            (folder / 'turn').write_text('1')
            measure = runpy.run_path(str(Path(__file__).with_name('model.py')), init_globals={'folder': folder})[
                'Measurement'
            ]
            m = measure({'messages': []})
            delta = {'content': '  ', 'reasoning_content': 'private', 'tool_calls': [{'index': 0}]}
            for _ in range(2):
                m.frame(json.dumps({'choices': [{'delta': delta}]}))
            m.frame(b'{"usage":{"prompt_tokens":14,"total_tokens":16}}')
            m.frame(b'{"usage":{"completion_tokens":2,"prompt_tokens":14}}')
            m.frame(b'[DONE]')
            m.save(200)
            row = json.loads((folder / 'counts').read_text())
            self.assertEqual((row['prompt_tokens'], row['completion_tokens'], row['total_tokens']), (14, 2, 16))
            self.assertEqual((row['requested'], row['tool_bytes'], row['first']), (1, 0, None))
            self.assertNotIn('private', json.dumps(row))

    def test_非流式以实际转发的工具字节计量且失败也占请求(self):
        with tempfile.TemporaryDirectory() as tmp:
            folder = Path(tmp)
            (folder / 'turn').write_text('1')
            forward = runpy.run_path(str(Path(__file__).with_name('model.py')), init_globals={'folder': folder})[
                'relay'
            ]
            config = dict(
                UBAA_AI_API_URL='https://example.invalid',
                UBAA_AI_API_KEY='private-key',
                UBAA_AI_API_MODEL='private-model',
            )
            tools = [dict(function=dict(name='get_schedule', description='考试'))]
            body = dict(messages=[dict(role='user', content='private-prompt')], tools=tools)
            connection = Mock()
            response = connection.getresponse.return_value
            response.status = 200
            response.getheader.return_value = 'application/json'
            response.read.return_value = json.dumps(
                dict(
                    choices=[dict(message=dict(content='private-answer'))],
                    usage=dict(prompt_tokens=0, completion_tokens=True, total_tokens=-1),
                )
            ).encode()
            with patch.dict(forward.__globals__, HTTPSConnection=Mock(return_value=connection)):
                forward(body, config, Mock())
                response.status = 429
                with self.assertRaises(ValueError):
                    forward(body, config, Mock())
            wire = json.dumps(tools, ensure_ascii=False, separators=(',', ':')).encode()
            self.assertIn(wire, connection.request.call_args.args[2])
            counts = (folder / 'counts').read_text()
            self.assertNotIn('private', counts)
            row, failed = map(json.loads, counts.splitlines())
            self.assertIsNotNone(row['first'])
            self.assertEqual(row['tool_bytes'], len(wire))
            self.assertEqual((row['prompt_tokens'], row['completion_tokens'], row['total_tokens']), (0, None, None))
            self.assertEqual((failed['live'], failed['status'], failed['prompt_tokens']), (True, 429, None))

    def test_多请求按首个片段与宿主终点计时且缺用量不补零(self):
        import metrics

        a = dict(
            start=120,
            first=None,
            call_start=180,
            end=200,
            requested=2,
            tool_bytes=21,
            live=True,
            prompt_tokens=10,
            completion_tokens=2,
            total_tokens=12,
        )
        b = dict(
            start=300,
            first=350,
            call_start=None,
            end=400,
            requested=0,
            tool_bytes=8,
            live=True,
            prompt_tokens=20,
            completion_tokens=3,
            total_tokens=23,
        )
        result = dict(
            sent_ms=100,
            first_card_ms=250,
            finished_ms=600,
            user_wait_ms=50,
            confirmations=1,
            submissions=1,
            writes=0,
            raw='private',
        )
        prices = (Decimal(2), Decimal(4))
        summary = metrics.turn_metrics([b, a], result, prices)
        self.assertEqual(
            (
                summary['ttft_ms'],
                summary['first_card_ms'],
                summary['tool_chain_ms'],
                summary['turn_ms'],
                summary['user_wait_ms'],
            ),
            (230, 150, 420, 500, 50),
        )
        self.assertEqual(
            (summary['http_requests'], summary['live_requests'], summary['tool_requests'], summary['tool_bytes']),
            (2, 2, 2, 29),
        )
        self.assertEqual((summary['prompt_tokens'], summary['completion_tokens'], summary['total_tokens']), (30, 5, 35))
        self.assertEqual(Decimal(summary['estimated_cost']), Decimal('0.00008'))
        self.assertEqual((summary['submissions'], summary['writes']), (1, 0))
        self.assertNotIn('private', json.dumps(summary))
        b['completion_tokens'] = None
        partial = metrics.turn_metrics([a, b], {}, prices)
        self.assertEqual(
            (partial['prompt_tokens'], partial['total_tokens'], partial['unreported_requests']), (30, 35, 1)
        )
        for key in ('completion_tokens', 'estimated_cost', 'first_card_ms', 'tool_chain_ms', 'turn_ms'):
            self.assertIsNone(partial[key])
        self.assertIsNone(metrics.turn_metrics([a], result)['ttft_ms'])
        self.assertIsNone(metrics.turn_metrics([b], result)['tool_chain_ms'])
        self.assertIsNone(metrics.turn_metrics([a], result)['estimated_cost'])

    def test_已有场景日志按轮计量且不回显未登记的信息(self):
        import metrics

        row = dict(
            turn=1,
            start=100,
            first=130,
            requested=1,
            call_start=140,
            tools=['private-name'],
            live=True,
            status=200,
            prompt_tokens=10,
            completion_tokens=4,
            total_tokens=14,
        )
        log = f'验收：轮次 1 结束=160 保存=true 确认=1\n验收：轮次 1 发出=90\n计量：{json.dumps(row)}\nprivate\n'
        out = StringIO()
        with patch.object(sys, 'stdin', StringIO(log)), patch.object(sys, 'argv', ['metrics.py']), redirect_stdout(out):
            metrics.main()
        self.assertNotIn('private', out.getvalue())
        summary = json.loads(out.getvalue().splitlines()[0].removeprefix('计量：'))
        self.assertEqual((summary['turn_ms'], summary['ttft_ms'], summary['tool_chain_ms']), (70, 30, 20))
        self.assertEqual(
            (summary['confirmations'], summary['first_card_ms'], summary['http_statuses']), (1, None, [200])
        )

    def test_预算拒绝越限及无票据的请求不进入计量(self):
        with tempfile.TemporaryDirectory() as tmp:
            folder = Path(tmp)
            (folder / 'turn').write_text('1')
            (folder / 'budget').write_text('[3, 2, 48]')
            with relay(folder=folder) as profile:
                self.assertEqual(request(profile, 'wrong'), 403)
                with ThreadPoolExecutor(max_workers=3) as pool:
                    codes = list(pool.map(request, [profile] * 3))
                self.assertEqual(sorted(codes), [200, 200, 429])
                (folder / 'turn').write_text('2')
                self.assertEqual(request(profile), 200)
                self.assertEqual(request(profile), 429)
            self.assertTrue((folder / 'limited').exists())
            self.assertEqual(len((folder / 'counts').read_text().splitlines()), 3)


    def test_真实请求总额跨中继保留且不为模拟实验扣减(self):
        import model

        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / 'requests-used'
            path.write_text('47')
            self.assertTrue(model.RequestBudget(2, 2, ledger=path).claim(1, live=False))
            self.assertEqual(path.read_text(), '47')
            self.assertTrue(model.RequestBudget(2, 2, ledger=path).claim(1, live=True))
            self.assertFalse(model.RequestBudget(2, 2, ledger=path).claim(1, live=True))
            self.assertEqual(path.read_text(), '48')


class RelayTest(AssistantTest):
    def test_业务场景加入默认离线组且不扩大真实调用(self):
        run = relay.__wrapped__.__globals__['run']
        with tempfile.TemporaryDirectory() as tmp:
            fake = dict(apiKey='synthetic', baseUrl='http://127.0.0.1:1')
            with patch.dict(run.__globals__, model_relay=lambda *args, **kwargs: nullcontext(fake)), \
                    patch('subprocess.Popen') as launch:
                process = launch.return_value.__enter__.return_value
                process.stdout = []
                process.returncode = 0
                for live, expected in [(False, 'scenarios'), (True, 'holdout')]:
                    launch.reset_mock()
                    (Path(tmp) / 'counts').write_text(json.dumps({'live': live}))
                    run({}, live, Path(tmp))
                    command = launch.call_args.args[0]
                    self.assertEqual([Path(arg).stem for arg in command if arg.endswith('.dart')], [expected])

    def test_中继只转发指定目标且未就绪不得付费(self):
        route = runpy.run_path(str(Path(__file__).with_name('model.py')))['use_live']
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp)
            self.assertTrue(route(path))
            target = path / 'target'
            target.write_text('0')
            for n in (1, 2, 3):
                (path / 'turn').write_text(str(n))
                self.assertFalse(route(path))
            target.write_text('4')
            self.assertFalse(route(path))
            (path / 'turn').write_text('4')
            self.assertTrue(route(path))
            (path / 'turn').write_text('5')
            self.assertFalse(route(path))
            target.write_text('4+')
            self.assertTrue(route(path))

    def test_真实组失败不重试不吞错且不打印原始错误(self):
        run = relay.__wrapped__.__globals__['run']
        fake = dict(apiKey='synthetic', baseUrl='http://127.0.0.1:1')
        with tempfile.TemporaryDirectory() as tmp, redirect_stdout(StringIO()) as out, \
                patch.dict(run.__globals__, model_relay=lambda *args, **kwargs: nullcontext(fake)), \
                patch('subprocess.Popen') as launch:
            proc = launch.return_value.__enter__.return_value
            proc.stdout = ['private-output', '本轮生成未结束', '验收：轮次 1\n', '验收：博雅推荐失败 B3\n']
            proc.returncode = 2
            with self.assertRaises(SystemExit) as exc:
                run({}, True, Path(tmp))
            self.assertEqual(exc.exception.code, 2)
            self.assertEqual(launch.call_count, 1)
            self.assertNotIn('private-output', out.getvalue())
            self.assertIn('本轮生成未结束', out.getvalue())
            self.assertIn('验收：博雅推荐失败 B3', out.getvalue().splitlines())

    def test_定向子集在构建和配置读取前检查参数(self):
        main = relay.__wrapped__.__globals__['main']
        for ci, args in [('true', ['--group', 'originals']), ('true', ['--live']),
                         ('', ['--group', 'variants', '--focus', 'business']),
                         ('', ['--live', '--focus', 'forget']), ('', ['--live', '--focus', 'schedule'])]:
            with patch.dict(os.environ, {'CI': ci, 'GITHUB_ACTIONS': ''}), \
                    patch.object(sys, 'argv', ['run.py', *args]), patch('subprocess.run') as build, \
                    patch.dict(main.__globals__, run=lambda *args: None), redirect_stderr(StringIO()), \
                    self.assertRaises(SystemExit):
                main()
            build.assert_not_called()

    def test_只记录模型耗时与工具往返边界(self):
        with tempfile.TemporaryDirectory() as tmp:
            folder = Path(tmp)
            (folder / 'turn').write_text('1')
            measurement = runpy.run_path(str(Path(__file__).with_name('model.py')), init_globals={'folder': folder})['Measurement']
            m = measurement({'messages': [], 'tools': [{'function': {'name': 'manage_agenda'}}]})
            call = {'id': 'private-id', 'function': {'name': 'manage_agenda', 'arguments': 'private-args'}}
            m.frame(json.dumps({'choices': [{'delta': {'tool_calls': [call]}}]}))
            m.save(200)
            rows = (folder / 'counts').read_text()
            self.assertNotIn('private', rows)
            row = json.loads(rows)
            self.assertGreaterEqual(row['end'], row['start'])
            self.assertEqual(row['tools'], ['manage_agenda'])
            self.assertLessEqual(row['call_start'], row['end'])

    def test_合成专用探针能记录流式调用而不留问题(self):
        with tempfile.TemporaryDirectory() as tmp:
            folder = Path(tmp)
            (folder / 'turn').write_text('1')
            with relay(folder=folder) as profile:
                url = urlsplit(profile['baseUrl'])
                client = HTTPConnection(url.hostname, url.port, timeout=5)
                self.addCleanup(client.close)
                args = ()
                tool = dict(name='get_library_loans', parameters=dict(properties=dict.fromkeys(args, {})))
                body = dict(messages=[dict(role='system', content='北京时间 2026-12-11'),dict(role='user', content='查一下早八前的借阅。')],
                            tools=[dict(function=tool)], stream=True)
                client.request('POST', '/v1/chat/completions', json.dumps(body),
                               {'Authorization': 'Bearer ' + profile['apiKey']})
                response = client.getresponse()
                self.assertEqual(response.status, 200)
                response.read()
                stats = (folder / 'counts').read_text()
                self.assertFalse(profile['apiKey'] in stats or '早八' in json.dumps(json.loads(stats), ensure_ascii=False))
                self.assertEqual(json.loads(stats)['tools'], ['get_library_loans'])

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

    def test_续借回执和拒绝结果交回模型时不崩溃(self):
        choose = runpy.run_path(str(Path(__file__).with_name('model.py')))['choose']
        base = [dict(role='system', content='北京时间 2026-12-11'), dict(role='user', content='帮我续借《拓扑学导论》。')]
        tools = {'get_library_loans', 'renew_library_loans'}
        for payload in (
            dict(verified='renewed', ref='b1', due_date='2026-12-27'),
            dict(status='declined', message='用户拒绝了该操作'),
            dict(error='invalid_batch', message='写操作须单独调用'),
        ):
            self.assertIsNone(choose([*base, dict(role='tool', content=json.dumps(payload, ensure_ascii=False))], tools))


if __name__ == '__main__':
    unittest.main()
