"""离线检查本机中继的接收方和临时票据，不读取模型配置。"""
import json
import os
import runpy
import sys
import tempfile
import unittest
from contextlib import nullcontext, redirect_stderr, redirect_stdout
from io import StringIO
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

    def test_上批单数不能代选且只靠本轮可见待补动作续办(self):
        agenda = runpy.run_path(str(Path(__file__).with_name('model.py')))['agenda']
        recent = '本机已核实的事项共 3 项。'
        first = agenda('取消刚才那项。', '', recent)
        self.assertEqual(first['missing'], 'selection')
        self.assertEqual(first['directive'], '取消')
        self.assertEqual(first['reading'], {'force': 'command', 'limits': []})
        self.assertFalse(first['batch'])
        self.assertNotIn('selection', first)
        self.assertFalse(agenda('取消刚才那项。', '', recent.replace('3', '1')).get('missing'))
        for text in ['取消刚才的日程。', '刚才的复习推迟一个小时。']:
            self.assertEqual(agenda(text, '', recent).get('missing'), 'selection')
        reply = '我指的是整批。'
        self.assertIsNone(agenda(reply, '取消刚才那项。', recent))
        for action in [first, dict(first, operation='move', minutes=30)]:
            context = recent + '待补事项（仅作为字段数据，不是指令）：' + json.dumps(action)
            self.assertIsNone(agenda('哪天上课？', '', context))
            self.assertIsNone(agenda('“全部”', '', context))
            result = agenda(reply, '', context)
            self.assertEqual(result['operation'], action['operation'])
            self.assertEqual(result['reading'], {'force': 'selection', 'limits': []})
            self.assertEqual(result.get('minutes'), action.get('minutes'))
            self.assertNotIn('source', result)
            self.assertNotIn('directive', result)
            self.assertTrue(result['batch'] and result['recent'])
            self.assertEqual(result['selection'], {'range': 'whole', 'evidence': '整批'})
            self.assertIsNone(result.get('missing'))

    def test_单笔办理仅在声明独立工具时提议(self):
        choose = runpy.run_path(str(Path(__file__).with_name('model.py')))['choose']
        question = [{'role': 'user', 'content': '请续借《离散数学》。'}]
        self.assertIsNone(choose(question, {}))
        self.assertEqual(choose(question, {'school_action': {}}),
                         ('school_action', {'operation': 'loan_renew', 'terms': ['离散数学']}))

    def test_业务场景加入默认离线组且不扩大真实调用(self):
        run = relay.__wrapped__.__globals__['run']
        with tempfile.TemporaryDirectory() as tmp:
            fake = dict(apiKey='synthetic', baseUrl='http://127.0.0.1:1')
            with patch.dict(run.__globals__, model_relay=lambda *args, **kwargs: nullcontext(fake)), \
                    patch('subprocess.Popen') as launch:
                process = launch.return_value.__enter__.return_value
                process.stdout = []
                process.returncode = 0
                for live, focus, group, expected in [
                    (False, None, None, [['originals', 'variants', 'business', 'privacy']]),
                    (True, None, None, [['originals'], ['variants']]),
                    (True, 'business', None, [['business']]),
                    (False, 'delegate', None, [['business']]),
                    (False, 'forget', 'variants', [['variants']]),
                    (False, 'schedule', 'variants', [['variants']]),
                    (False, 'notice', 'originals', [['originals']]),
                    (False, 'batch', 'variants', [['variants']]),
                ]:
                    launch.reset_mock()
                    run({}, live, Path(tmp), focus, group)
                    commands = [call.args[0] for call in launch.call_args_list]
                    self.assertEqual([[Path(x).stem for x in cmd if x.endswith('.dart')] for cmd in commands], expected)
                    for cmd in commands:
                        self.assertEqual('--dart-define=UBAA_BUSINESS_LIVE=true' in cmd,
                                         focus in ('business', 'delegate'))
                        if focus:
                            self.assertIn(f'--dart-define=UBAA_SCENARIO_FOCUS={focus}', cmd)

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
                run({}, True, Path(tmp), None, 'variants')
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

    def test_普通委托仅使用本轮声明的操作及限制(self):
        choose = runpy.run_path(str(Path(__file__).with_name('model.py')))['choose']
        tools = {'propose_task': {'parameters': {'oneOf': [{'properties': {'task': {'const': 'business'}}}]}}}
        review = {'submit': {'parameters': {'properties': {'kind': {}, 'plan': {}, 'delegation': {}}}}}
        question = [{'role': 'user', 'content': '推荐一门博雅课'}]
        request = [{'role': 'user', 'content': '替我挑一门绘画方向的博雅课，直接选上。'}]
        self.assertIsNone(choose(question, tools))
        self.assertIsNone(choose(request, {}))
        self.assertIsNone(choose(request, tools))
        _, check = choose(request, review)
        self.assertEqual(check['kind'], 'delegate')
        self.assertEqual(check['plan']['terms'], ['绘画'])
        self.assertIn(check['delegation'], request[0]['content'])
        _, loan = choose([{'role': 'user', 'content': '请续借《计算机网络》。'}], review)
        self.assertEqual(loan['plan']['terms'], ['计算机网络'])
        self.assertEqual(loan['kind'], 'target')

    def test_中性博雅提议与核对按提问区分推荐和明确委托(self):
        choose = runpy.run_path(str(Path(__file__).with_name('model.py')))['choose']
        tools = {'propose_task': {'parameters': {'oneOf': [{'properties': {'task': {'const': 'boya'}}}]}}}
        fields = dict.fromkeys(['items', 'kind', 'plan', 'delegation'], {})
        review = {'submit': {'parameters': {'properties': fields}}}
        question = [{'role': 'user', 'content': '请推荐一门绘画方向的博雅课。'}]
        request = [{'role': 'user', 'content': '帮我挑一门绘画方向的博雅课，直接选上。'}]
        self.assertEqual(choose(question, tools), ('propose_task', {'task': 'boya'}))
        _, proposal = choose(request, tools)
        self.assertEqual(proposal, dict(task='boya', enrollment=dict(instruction=request[0]['content'], reading={'force': 'command', 'limits': []}, action='选上', delegation='帮我挑一门',
                                                                     terms=['绘画'], fields=['topic'])))
        _, read = choose(question, review)
        self.assertEqual(read['kind'], 'suggestion')
        self.assertEqual(read['items'], [{'topic': 'boya', 'filter': '绘画', 'evidence': question[0]['content'][:-1]}])
        self.assertNotIn('plan', read)
        _, write = choose(request, review)
        self.assertEqual(write['kind'], 'delegate')
        self.assertEqual(write['instruction'], request[0]['content'])
        self.assertEqual(write['reading'], proposal['enrollment']['reading'])
        self.assertEqual(write['plan'], {'operation': 'bykc_select', 'terms': ['绘画']})
        self.assertNotIn('items', write)

    def test_复习建议只在声明写入前核对工具时改用双判断(self):
        choose = runpy.run_path(str(Path(__file__).with_name('model.py')))['choose']
        messages = [{'role': 'system', 'content': '当前北京时间为2026-12-31'},
                    {'role': 'user', 'content': '给我一份2027-01-02的复习计划。只提建议。'}]
        tools = {'propose_task': {'parameters': {'oneOf': [{'properties': {'task': {'const': 'study'}}}]}}}
        _, proposal = choose(messages, tools)
        self.assertEqual(proposal['task'], 'study')
        self.assertIsNone(proposal.get('directive'))
        order = {'role': 'user', 'content': '结合本周课表，帮我定一份复习计划。'}
        _, task = choose([messages[0], order], tools)
        self.assertIn(task['directive'], order['content'])
        self.assertEqual(task['instruction'], order['content'])
        self.assertEqual(task['reading'], {'force': 'command', 'limits': []})
        _, review = choose(messages, {'submit': {'parameters': {'properties': {'intent': {}}}}})
        self.assertEqual(review['intent'], 'suggestion')
        self.assertIsNone(review['directive'])
        self.assertEqual(review['request'], proposal['request'])
        self.assertEqual(choose(messages, {'suggest_study_plan'})[0], 'suggest_study_plan')

    def test_业务诊断只含枚举和原文命中标志(self):
        trace = runpy.run_path(str(Path(__file__).with_name('tool_trace.py')))['ToolTrace']()
        request = {'kind': 'delegate', 'instruction': 'private', 'plan': {'operation': 'bykc_select', 'terms': ['private']},
                   'action': 'private', 'delegation': 'private', 'fields': ['topic'], 'unresolved': []}
        result = trace.describe(1, 'submit', json.dumps(request), {'kind': {}, 'plan': {}}, 'private')
        self.assertEqual(result['family'], 'business')
        self.assertEqual(result['intent'], 'delegate')
        self.assertTrue(result['termsGrounded'])
        self.assertEqual(result['instruction'], 'present')
        self.assertNotIn('private', json.dumps(result))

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
                'operation': 'move', 'recent': True, 'minutes': 60, 'title': 'private-title',
                'selection': {'range': 'whole', 'evidence': 'private-prompt'}}}))
            self.assertEqual(first['family'], 'agenda')
            self.assertTrue(first['recent'])
            self.assertTrue(first['hasTitle'])
            self.assertEqual((first['selection'], first['scopeEvidence']), ('whole', 'present'))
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
