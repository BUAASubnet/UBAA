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


def choose(messages, names):
    result = select_call(messages)
    return result if result and result[0] in names else None


def select_call(messages):
    start = max(index for index, msg in enumerate(messages) if msg['role'] == 'user')
    prompt = text(messages[start])
    results = [json.loads(text(msg)) for msg in messages[start:] if msg['role'] == 'tool']
    step = len(results)
    if any('本机编号' in text(msg) or '合成订单' in text(msg) for msg in messages):
        raise ValueError('本机标识进入模型')
    days = re.findall(r'\d{4}-\d{2}-\d{2}', prompt)
    if '中断日程准备' in prompt and not step:
        return 'manage_agenda', dict(action='create', title='实验', start='2026-12-16T09:00:00')
    if '查实验作业' in prompt:
        if step == 0:
            return 'get_schedule', dict(start_date=days[0], end_date=days[1], sources=['assignments'], status='pending')
        reference = next(row['ref'] for row in results[0]['data']['items'] if row['source'] == 'spoc' and '矩阵练习' in str(row['title']))
        if step == 1:
            return 'get_item_detail', dict(target_ref=reference)
        if step == 2 and results[1]['status'] == 'ok' and results[1]['data']['body']['untrusted'] and '说明推导过程' in results[1]['data']['body']['text']:
            return 'manage_agenda', dict(action='create', title='提交实验', anchor_ref=reference, offset_minutes=-30)
    if '自习草稿' in prompt:
        if step == 0:
            return 'find_free_slots', dict(start_date='2026-12-16', end_date='2026-12-18', min_duration_minutes=60)
        if step == 1:
            return 'manage_agenda', dict(action='draft',items=[dict(title=title,start=f'2026-12-{day}T09:00:00',end=f'2026-12-{day}T10:00:00') for day,title in [(16,'物理'),(17,'数学')]])
    if '推迟半小时' in prompt and not step:
        return 'manage_agenda', dict(action='draft', items=[dict(title='物理', start='2026-12-16T09:30:00', end='2026-12-16T10:30:00'), dict(title='数学', start='2026-12-17T09:00:00', end='2026-12-17T10:00:00')])
    if '两项都创建' in prompt and not step:
        previous = next(text(msg) for msg in reversed(messages[:start]) if msg['role'] == 'assistant')
        return 'manage_agenda', dict(action='create', draft_ref=re.search(r'draft_\d+', previous).group())
    if '两次研讨室' in prompt:
        if step in (0, 1):
            return 'get_spaces', dict(scope='venues', date=days[step])
        if step in (2, 3):
            slot = results[step - 2]['data']['items'][0]
            return 'book_or_cancel_space', dict(action='reserve', target_ref=slot['ref'])
        if step == 4:
            refs = [result['data']['items'][0]['receipt_ref'] for result in results[2:4]]
            if len(set(refs)) != 2:
                raise ValueError('不同预约共用了回执')
            return 'manage_agenda', dict(action='create', items=[
                dict(title=f'准备材料{index}', anchor_ref=ref, offset_minutes=-30)
                for index, ref in enumerate(refs, 1)])
    if '三本书' in prompt:
        if not step:
            return 'get_library_loans', {}
        if step == 1:
            return 'renew_library_loans', dict(target_refs=[item['ref'] for item in results[0]['data']['items']])
    if '借阅' in prompt and not step:
        return 'get_library_loans', {}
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
        msg['content'] = '过渡文字'
    elif body['messages'][-1]['role'] == 'tool' and (draft := json.loads(text(body['messages'][-1])).get('data') or {}).get('draft_ref'):
        msg['content'] = '已生成草稿 ' + draft['draft_ref']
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


TASK_TOOLS = set('get_schedule find_free_slots get_academic_info get_library_loans get_spaces get_campus_info list_files get_item_detail recall_memory manage_agenda book_or_cancel_space renew_library_loans run_academic_action submit_exercise_checkin manage_files manage_memory run_app_action'.split())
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
