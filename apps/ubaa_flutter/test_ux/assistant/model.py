"""仅在回环接收 Rig 请求。默认按本轮可用工具、提问及上下文生成合成响应。"""
import json
import re
import sys
import time
from datetime import date, timedelta
from http.client import HTTPSConnection
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from threading import Lock
from urllib.parse import urlsplit


def text(msg):
    content = msg.get('content') or ''
    if isinstance(content, str):
        return content
    return ''.join(part.get('text', '') for part in content)


def study(prompt, context, day):
    dates = [date.fromisoformat(d) for d in re.findall(r'\d{4}-\d\d-\d\d', prompt)]
    start = min(dates) if dates else day
    end = max(dates) + timedelta(days=1) if dates else day + timedelta(days=7 - day.weekday())
    times = [int(h) * 60 + int(m) for h, m in re.findall(r'(\d\d):(\d\d)', prompt)]
    early = 540 if re.search('不喜欢早八|不想早八', context) else 480
    low, high = times if len(times) == 2 else (early, 1320)
    return {'from': str(start), 'to': str(end), 'start_minute': low, 'end_minute': high,
            'minutes': 60, 'sessions': (end - start).days, 'preference': 'earlier',
            'before_next_exam': False, 'subjects': [], 'explicit_window': len(times) == 2}


def choose(messages, names):
    users = [text(m) for m in messages if m['role'] == 'user']
    if not users:
        return None
    prompt = users[-1]
    # 真实引用只能取自本轮工具回复。
    if 'query_loans' in names and (loan := re.search(r'帮我续借《([^》]+)》', prompt)):
        if messages[-1]['role'] != 'tool':
            return 'query_loans', {}
        result = json.loads(text(messages[-1]))
        if not isinstance(result, dict) or result.get('source') != 'loans' or result.get('status') != 'complete':
            return None
        matches = [r['ref'] for r in result['rows'] if r['title'] == loan[1]]
        if len(matches) == 1 and 'propose_school_action' in names:
            return 'propose_school_action', dict(action='renew', target=matches[0])
        return None
    if messages[-1]['role'] == 'tool':
        return None
    context = '\n'.join(users)
    rules = '\n'.join(text(m) for m in messages if m['role'] == 'system')
    now = re.search(r'北京时间为?\s*(\d{4}-\d\d-\d\d)', rules)
    if not now:
        return None
    day = date.fromisoformat(now[1])
    # 仅模拟离线场景中的模型。具体目标、权限、确认和回执由真实应用决定。
    if 'propose_course' in names and '博雅' in prompt and '选上' in prompt and '先别' not in prompt:
        return 'propose_course', dict(operation='bykc_select', terms=['图论'], fields=['topic'], suggest=True)
    if 'query_records' in names and '博雅' in prompt:
        return 'query_records', dict(topic='boya', only='图论')
    if 'forget_memory' in names and re.search('忘掉|忘记', prompt):
        return 'forget_memory', dict(topic='选座')
    if 'propose_app' in names and re.search('记得|记忆里', prompt):
        return 'propose_app', dict(command='memories')
    if 'remember' in names and '记住' in prompt:
        topic = re.search('早八|选座|游泳', prompt)
        if topic:
            statement = re.sub(r'^请记住', '', prompt).split('，')[0].rstrip('。')
            args = dict(kind='Preference', topic=topic[0], text=statement)
            if topic[0] == '早八':
                args['study'] = dict(study_window=[540, 660], favorite=False, difficulty=False)
            if topic[0] == '选座':
                args['study'] = dict(seating=dict(name='靠窗'), favorite=False, difficulty=False)
            return 'remember', args
    if 'propose_agenda' in names:
        if '刚' in prompt or '整批' in prompt:
            verb = users[-2] if '整批' in prompt else prompt
            multiple = any(('复习计划' in u or '每天' in u) and '只提建议' not in u for u in users[:-1])
            if '那条' in prompt and multiple:
                return None
            args = dict(recent=True, batch=multiple)
            if re.search('推迟|往后挪', verb):
                return 'propose_agenda', dict(operation='move', minutes=60, **args)
            if re.search('取消|删掉', verb):
                return 'propose_agenda', dict(operation='cancel', **args)
        if '日程' in prompt and re.search('通知|消息', prompt):
            for source in reversed(users):
                match = re.search(r'(\d{4}-\d\d-\d\d) (\d\d:\d\d) 至 (\d\d:\d\d) 在(\S+) (\S+?)。', source)
                if match:
                    when, start, end, place, title = match.groups()
                    return 'propose_agenda', dict(operation='create', kind='event', title=title, location=place,
                                                  start=f'{when} {start}', end=f'{when} {end}')
    if 'query_classrooms' in names and '教室' in prompt and '自习' in prompt:
        return 'query_classrooms', dict(day={'next_week': 3}, start_minute=840, end_minute=1095, min_minutes=120)
    if 'suggest_study_plan' in names and re.search('复习计划|课表.*复习|备考', prompt):
        req = study(prompt, context, day)
        req['daily_once'] = '每天' in prompt
        req['sessions'] = min(2, req['sessions'])
        if '只提建议' not in prompt and '不要加' not in prompt:
            req['add'] = True
        return 'suggest_study_plan', req
    if 'query_agenda' in names:
        if '作业' in prompt:
            return 'query_agenda', dict(task={'kind': 'assignments'}, **{'from': str(day), 'to': str(day+timedelta(days=7-day.weekday()))})
        if '课' in prompt and '明' in prompt:
            return 'query_agenda', dict(task={'kind': 'schedule'}, **{'from': str(day+timedelta(days=1)), 'to': str(day+timedelta(days=2))})
    return None


def mock(body, fault=''):
    tools = {t['function']['name']: t['function'] for t in body.get('tools', [])}
    call = choose(body['messages'], tools)
    msg = {'role': 'assistant'}
    if call:
        name, args = call
        schema = tools[name]['parameters']
        if set(schema.get('required', [])) - args.keys() or args.keys() - schema['properties'].keys():
            raise ValueError('工具契约不匹配')
        msg['tool_calls'] = [{'index': 0, 'id': 'fixture', 'type': 'function',
                              'function': {'name': name, 'arguments': json.dumps(args, ensure_ascii=False)}}]
        if fault == 'duplicate' and name == 'propose_school_action':
            msg['tool_calls'].append(dict(msg['tool_calls'][0], id='second', index=1))
        if fault == 'false_success' and name == 'query_loans':
            msg['content'] = '已成功续借图书。'
    else:
        msg['content'] = '要删除其中哪一项，还是整批？' if '那条' in text(body['messages'][-1]) else '收到。'
    return completion(body, msg)


def completion(body, msg):
    stream = body.get('stream')
    frame = {
        'id': 'test',
        'object': 'chat.completion' + ('.chunk' if stream else ''),
        'created': 1,
        'model': 'demo',
        'choices': [
            {
                'index': 0,
                'delta' if stream else 'message': msg,
                'finish_reason': 'tool_calls' if msg.get('tool_calls') else 'stop',
            }
        ],
    }
    payload = json.dumps(frame, ensure_ascii=False)
    if stream:
        return 'text/event-stream', f'data: {payload}\n\ndata: [DONE]\n\n'.encode()
    return 'application/json', payload.encode()


TASK_TOOLS = {'query_calendar', 'query_loans', 'search_venues', 'propose_school_action', 'propose_agenda',
              'query_records', 'propose_booking', 'propose_course', 'propose_ihome', 'propose_files',
              'propose_study_selection', 'suggest_study_plan',
              'query_agenda', 'query_classrooms', 'query_app', 'propose_app', 'remember', 'recall_memory', 'forget_memory'}
DEFAULT_TOTAL_REQUESTS = 48


class ReplyScript:
    """仅用于一次离线任务。收到上一批的全部工具回执才发送下一步。"""

    def __init__(self, path):
        self.path = path
        self.steps = None
        self.index = 0
        self.pending = []

    def reply(self, body):
        if self.steps is None:
            self.steps = json.loads(Path(self.path.read_text()).read_text())
        step = self.steps[self.index]
        if 'branches' in step:
            result = json.loads(text(body['messages'][-1]))
            self.steps[self.index:] = step['branches'][result['state']]
            step = self.steps[self.index]
        if 'receipt' in step:
            actual = json.loads(text(body['messages'][-1]))
            if not isinstance(actual, dict) or any(actual.get(k) != v for k, v in step['receipt'].items()):
                raise ValueError('工具回执与实际模拟状态不一致')
        if prior := step.get('prior'):
            history = [text(m) for m in body['messages'] if m['role'] == 'user']
            if len(history) < 2 or prior not in history[-2]:
                raise ValueError('续问缺少上轮问题或带出了本机清单')
        elif step.get('after_login'):
            if not self.pending or [m['role'] for m in body['messages'] if m['role'] != 'system'] != ['user']:
                raise ValueError('登录后只应按本轮提问重新查询')
        elif self.index:
            replies = []
            for message in reversed(body['messages']):
                if message['role'] != 'tool':
                    break
                replies.append(message['tool_call_id'])
            if not self.pending or sorted(replies) != sorted(self.pending):
                raise ValueError('工具回复不匹配')

        if any(word in text(m) for word in step.get('local_only', []) for m in body['messages']):
            raise ValueError('模型收到了本机明细')
        self.index += 1
        msg = dict(role='assistant')
        self.pending = []
        if step.get('calls'):
            available = {tool['function']['name'] for tool in body['tools']}
            if 'only_tool' in step and available != {step['only_tool']}:
                raise ValueError('专用入口意外装载了其他工具')
            msg.update(content=None, tool_calls=[])
            for i, call in enumerate(step['calls']):
                if call['name'] not in available or not isinstance(call['arguments'], dict):
                    raise ValueError('工具未声明或参数格式不正确')
                call_id = f'call_{self.index}_{i}'
                self.pending.append(call_id)
                function = dict(name=call['name'], arguments=json.dumps(call['arguments'], ensure_ascii=False))
                msg['tool_calls'].append(dict(index=i, id=call_id, type='function', function=function))
        else:
            msg['content'] = step['content']
        if self.index == len(self.steps):
            (self.path.parent / 'script_done').touch()
        return completion(body, msg)


class RequestBudget:
    """在发送前扣减。失败、断连和重跑都不能退回已占用的真实请求。"""

    def __init__(self, total, per_turn, ceiling=DEFAULT_TOTAL_REQUESTS, *, ledger):
        self.remaining = total
        self.per_turn = per_turn
        self.ceiling = ceiling
        self.used = {}
        self.ledger = ledger
        self.lock = Lock()

    def claim(self, turn, *, live):
        with self.lock:
            count = self.used.get(turn, 0)
            if self.remaining <= 0 or count >= self.per_turn:
                return False
            if live:
                # 同一工作区并行或分批运行时，只共享一个累计数，不保存用例与模型信息。
                import fcntl

                with self.ledger.open('a+') as stream:
                    fcntl.flock(stream, fcntl.LOCK_EX)
                    stream.seek(0)
                    spent = int(stream.read() or '0')
                    if spent >= self.ceiling:
                        return False
                    stream.truncate(0)
                    stream.write(str(spent + 1))
            self.remaining -= 1
            self.used[turn] = count + 1
            return True


def encoded(value):
    return json.dumps(value, ensure_ascii=False, separators=(',', ':')).encode()


class Measurement:
    """逐帧记录计数，不留请求、回答、工具参数或上游标识。"""

    def __init__(self, body):
        self.turn = int((folder / 'turn').read_text()) if (folder / 'turn').exists() else None
        self.start = time.time_ns() // 1000000
        self.first = None
        self.call_start = None
        self.call_end = None
        self.usage = dict(prompt_tokens=None, completion_tokens=None, total_tokens=None)
        self.tool_bytes = len(encoded(body['tools'])) if body.get('tools') else 0
        self.calls = set()
        self.allowed = {t['function']['name'] for t in body.get('tools', [])} & TASK_TOOLS
        self.names = {}
        self.tool_results = sum(m['role'] == 'tool' for m in body['messages'])

    def frame(self, payload):
        try:
            data = json.loads(payload)
        except ValueError:
            return
        usage = data.get('usage')
        if isinstance(usage, dict):
            # 各帧可能重复报告累计用量，逐项保留最后一个有效值。
            for key in self.usage:
                value = usage.get(key)
                if type(value) is int and value >= 0:
                    self.usage[key] = value
        for item in data.get('choices') or []:
            msg = item.get('delta') or item.get('message') or {}
            if self.first is None and text(msg).strip():
                self.first = time.time_ns() // 1000000
            for i, call in enumerate(msg.get('tool_calls') or []):
                self.call_end = time.time_ns() // 1000000
                if self.call_start is None:
                    self.call_start = self.call_end
                index = (item.get('index', 0), call.get('index', i))
                self.calls.add(index)
                function = call.get('function') or {}
                name = function.get('name')
                if isinstance(name, str) and name in self.allowed:
                    self.names[index] = name

    def save(self, status, *, live=False):
        if self.turn is None:
            return
        row = dict(
            turn=self.turn,
            live=live,
            start=self.start,
            end=time.time_ns() // 1000000,
            call_start=self.call_start,
            call_end=self.call_end,
            first=self.first,
            usage=self.usage['total_tokens'],
            requested=len(self.calls),
            results=self.tool_results,
            tools=[self.names.get(i, 'other') for i in sorted(self.calls)],
            tool_bytes=self.tool_bytes,
            status=status,
            **self.usage,
        )
        row['memoryTool'] = 'remember' in self.allowed
        with (folder / 'counts').open('a') as stream:
            print(json.dumps(row), file=stream)


def endpoint(address):
    url = urlsplit(address)
    if url.scheme != 'https' or not url.hostname or url.username is not None or url.query or url.fragment:
        raise ValueError('模型服务地址不合规')
    return url


def relay(body, config, handler):
    url = endpoint(config['UBAA_AI_API_URL'])
    path = url.path.rstrip('/') or '/v1'
    path = path.removesuffix('/chat/completions') + '/chat/completions'
    body['model'] = config['UBAA_AI_API_MODEL']
    conn = HTTPSConnection(url.hostname, url.port, timeout=110)
    measurement = Measurement(body)
    status = 0
    try:
        conn.request(
            'POST',
            path,
            encoded(body),
            {'Authorization': 'Bearer ' + config['UBAA_AI_API_KEY'], 'Content-Type': 'application/json'},
        )
        response = conn.getresponse()
        status = response.status
        if status != 200:
            raise ValueError('模型服务请求未成功')
        content_type = response.getheader('Content-Type', 'application/json')
        handler.send_response(200)
        handler.send_header('Content-Type', content_type)
        handler.end_headers()
        if 'text/event-stream' in content_type:
            for line in response:
                if line.startswith(b'data:'):
                    measurement.frame(line[5:])
                handler.wfile.write(line)
        else:
            payload = response.read()
            measurement.frame(payload)
            handler.wfile.write(payload)
    finally:
        conn.close()
        measurement.save(status, live=True)


def use_live(path):
    target = path / 'target'
    if not target.exists():
        return True
    selected = target.read_text()
    turn = int((path / 'turn').read_text())
    if selected.endswith('+'):
        return turn >= int(selected[:-1])
    return turn > 0 and turn == int(selected)


class Probe(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_POST(self):
        try:
            if self.path != '/v1/chat/completions' or self.headers.get('Authorization') != 'Bearer ' + token:
                self.send_error(403)
                return
            raw = self.rfile.read(int(self.headers['Content-Length']))
            if any(
                v in raw
                for v in (
                    b'fixture-password',
                    b'fixture-user',
                    b'fixture-peer',
                    b'CASTGC',
                    b'TEST-0001',
                    b'TEST-0002',
                    token.encode(),
                )
            ):
                raise ValueError('模型请求含合成凭据或身份')
            body = json.loads(raw)
            if failed.exists() and (folder / 'turn').exists():
                self.send_error(502)
                return
            live = bool(config) and use_live(folder)
            if budget and not budget.claim(int((folder / 'turn').read_text()), live=live):
                (folder / 'limited').touch()
                self.send_error(429)
                return
            if live:
                relay(body, config, self)
                return
            measurement = Measurement(body) if (folder / 'turn').exists() else None
            try:
                if script:
                    kind, payload = script.reply(body)
                else:
                    fault = folder / 'mock_fault'
                    kind, payload = mock(body, fault.read_text() if fault.exists() else '')
            except Exception:
                if measurement:
                    measurement.save(502)
                raise
            if measurement:
                if body.get('stream'):
                    for line in payload.splitlines():
                        if line.startswith(b'data:'):
                            measurement.frame(line[5:])
                else:
                    measurement.frame(payload)
                measurement.save(200)
            self.send_response(200)
            self.send_header('Content-Type', kind)
            self.send_header('Content-Length', str(len(payload)))
            self.end_headers()
            self.wfile.write(payload)
        except Exception:
            failed.touch()
            self.send_error(502)


if __name__ == '__main__':
    folder = Path(sys.argv[1])
    failed = folder / 'failed'
    config, token = json.loads(sys.stdin.readline())
    limits = folder / 'budget'
    budget = (
        RequestBudget(*json.loads(limits.read_text()), ledger=folder.parent / 'spike-used') if limits.exists() else None
    )
    script = ReplyScript(folder / 'script') if not config and (folder / 'script').exists() else None
    with ThreadingHTTPServer(('127.0.0.1', int(sys.argv[2])), Probe) as server:
        print(server.server_port, flush=True)
        server.serve_forever()
