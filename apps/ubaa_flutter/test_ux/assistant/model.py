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


def branches(tool):
    return {option['properties']['task']['const']: option
            for option in tool['parameters'].get('oneOf', [])}


def memory(prompt):
    topic = re.search('早八|选座|游泳', prompt)
    forget = re.search('忘掉|忘记|删除|清除', prompt)
    if topic and forget:
        args = dict(action='forget', topic=topic[0], directive=forget[0])
    elif topic and '记住' in prompt:
        statement = re.sub(r'^(请)?(帮我)?记住[：:]?', '', prompt).split('，')[0].rstrip('。')
        args = dict(action='remember', kind='preference', topic=topic[0], text=statement, directive='记住')
        if topic[0] == '早八' and '不喜欢' in statement:
            args['study_window'] = dict(start_minute=540, end_minute=1440)
    elif re.search('记得|记忆|记住了', prompt):
        return dict(action='show')
    else:
        return None
    if topic[0] == '选座':
        args['scope'] = 'seating'
    return args


def agenda(prompt, previous, rules):
    # 只读当前模型请求里的材料。隔离复核没有上一条材料时，不能复用提议的参数。
    if prompt.startswith('{'):
        fields = json.loads(prompt)
        prompt = fields.get('用户本轮原话', '')
        previous = next((v for k, v in fields.items() if k.startswith('上条材料')), '')
    count = re.search(r'本机已核实的事项共 (\d+) 项', rules)
    multiple = bool(count and int(count[1]) > 1)
    # 提议与复核分别读取本机带来的待补动作，不能从前轮原话或测试轮次猜测。
    pending = re.search(r'待补事项（[^）]*）：(?=\{)', rules)
    if multiple and pending and (whole := re.fullmatch(r'(?:我指的是)?(整批|全部)。?', prompt)):
        prior, _ = json.JSONDecoder().raw_decode(rules[pending.end():])
        operation = prior.get('operation')
        if prior.get('missing') == 'selection' and prior.get('recent') and operation in ('move', 'cancel'):
            item = dict(operation=operation, recent=True, batch=True, reading=dict(force="selection", limits=[]),
                        selection=dict(range='whole', evidence=whole[1]))
            if operation == 'move':
                item['minutes'] = prior['minutes']
            return item
    if '刚' in prompt:
        recent = dict(recent=True, batch=False, reading=dict(force="command", limits=[]))
        if multiple:
            recent['missing'] = 'selection'
        if (verb := re.search('推迟|往后挪', prompt)) and re.search('一个?小时|六十分钟', prompt):
            return dict(operation='move', directive=verb[0], minutes=60, **recent)
        if verb := re.search('取消|删掉', prompt):
            return dict(operation='cancel', directive=verb[0], **recent)
    if '日程' not in prompt or not re.search('通知|消息', prompt):
        return None
    for source, material in [('current', prompt), ('previous_notice', previous)]:
        match = re.search(r'(\d{4}-\d\d-\d\d)\s+(\d\d:\d\d)\s*(?:至|到|-)\s*(\d\d:\d\d)\s*在(\S+?)\s+([^。，]+)', material)
        if match:
            day, start, end, place, title = match.groups()
            return dict(operation='create', source=source, kind='event', title=title, location=place,
                        start=f'{day} {start}', end=f'{day} {end}')
    return None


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


def business(prompt, tasks, fields, standalone):
    # 仅模拟本轮工具选择和逐字摘录。学校候选、权限、是否写入及办理结果均不由模型设置。
    recommendation = re.search(r'推荐一门([^，。]+?)方向的博雅', prompt)
    if recommendation and '不要' not in prompt:
        if 'boya' in tasks:
            return 'propose_task', dict(task='boya')
        if 'items' in fields and 'plan' in fields:
            item = dict(topic='boya', evidence=prompt.rstrip('。'), filter=recommendation[1])
            return 'submit', dict(kind='suggestion', items=[item], unresolved=[])
    if re.search('推荐|建议|能否|不要|取消', prompt):
        return None
    loan = re.search('续借《([^》]+)》', prompt)
    course = re.search(r'((?:帮|替)我挑一门)([^，。]+?)方向的博雅', prompt)
    if loan:
        op, action, term, field, delegation = 'loan_renew', '续借', loan[1], 'name', None
    elif course and '选上' in prompt:
        op, action, term, field, delegation = 'bykc_select', '选上', course[2], 'topic', course[1]
    else:
        return None
    if standalone:
        return 'school_action', dict(operation=op, terms=[term])
    if course and 'boya' in tasks:
        proof = dict(instruction=prompt, reading=dict(force="command", limits=[]), action=action, delegation=delegation, terms=[term], fields=[field])
        return 'propose_task', dict(task='boya', enrollment=proof)
    if 'business' in tasks and not course:
        return 'propose_task', dict(task='business', operation=op)
    if 'plan' in fields and 'delegation' in fields:
        return 'submit', dict(kind='delegate' if delegation else 'target', action=action,
                              instruction=prompt if course else None, reading=dict(force="command", limits=[]) if course else None,
                              delegation=delegation, fields=[field], unresolved=[],
                              plan=dict(operation=op, terms=[term]))
    return None


def choose(messages, names):
    users = [text(m) for m in messages if m['role'] == 'user']
    if not users:
        return None
    prompt = users[-1]
    # 新任务从本轮借阅清单取短引用，单笔办理仍使用既有的独立提议和复核。
    if 'query_loans' in names and (loan := re.search(r'帮我续借《([^》]+)》', prompt)):
        if messages[-1]['role'] != 'tool':
            return 'query_loans', {}
        result = json.loads(text(messages[-1]))
        if result['source'] != 'loans' or result['status'] != 'complete':
            return None
        matches = [r['ref'] for r in result['rows'] if r['title'] == loan[1]]
        if len(matches) == 1 and 'propose_school_action' in names:
            return 'propose_school_action', dict(action='renew', target=matches[0])
        return None
    if messages[-1]['role'] == 'tool':
        return None
    context = '\n'.join(users)
    tools = names if isinstance(names, dict) else {}
    proposal = tools.get('propose_task')
    tasks = branches(proposal) if proposal else {}
    rules = '\n'.join(text(m) for m in messages if m['role'] == 'system')
    fields = tools.get('submit', {}).get('parameters', {}).get('properties', {})
    if request := business(prompt, tasks, fields, 'school_action' in tools):
        return request
    mem = memory(prompt)
    if 'action' in fields and mem:
        return 'submit', {k: mem.get(k) for k in ('action', 'directive', 'topic', 'text')} | {
            'seating': mem.get('scope') == 'seating'}
    if 'personal_memory' in names and mem:
        return 'personal_memory', mem
    if 'agenda' in tasks or 'operation' in fields:
        item = agenda(prompt, users[-2] if len(users) > 1 else '',
                      rules + (proposal or {}).get('description', ''))
        if item:
            if item.get('missing') == 'selection':
                item['selection'] = None
            if 'operation' in fields:
                return 'submit', item
            return 'propose_task', dict(task='agenda', proposal=item)
    weekday = re.search('下个?(?:周|星期)([一二三四五六日])', prompt)
    hours = re.search('([一二两三四])个?小时', prompt)
    if weekday and hours and '下午' in prompt and '教室' in prompt:
        if 'classroom' in tasks:
            return 'propose_task', dict(task='classroom')
        if 'find_study_classrooms' in names:
            day_index = '一二三四五六日'.index(weekday[1]) + 1
            minutes = 60 * ('一二三四'.index(hours[1].replace('两', '二')) + 1)
            return 'find_study_classrooms', dict(day={'next_week': day_index}, start_minute=840,
                                                 end_minute=1095, min_minutes=minutes)
    now = re.search(r'北京时间为\s*(\d{4}-\d\d-\d\d)', rules)
    if not now:
        return None
    day = date.fromisoformat(now[1])
    next_week = day + timedelta(days=7 - day.weekday())
    if re.search('复习.*计划|课表.*复习|备考', prompt):
        req = study(prompt, context, day)
        suggestion = '只提建议' in prompt
        reading = None if suggestion else dict(force='command', limits=[])
        if 'intent' in fields:
            return 'submit', dict(intent='suggestion' if suggestion else 'schedule',
                                  reading=reading, instruction=None if suggestion else prompt,
                                  directive=None if suggestion else prompt.rstrip('。'), request=req, unresolved=[])
        if 'study' in tasks and (not suggestion or 'suggest_study_plan' not in names):
            return 'propose_task', dict(task='study', request=req, reading=reading, instruction=None if suggestion else prompt,
                                        directive=None if suggestion else prompt.rstrip('。'))
        if 'suggest_study_plan' in names:
            return 'suggest_study_plan', req
    if 'campus_agenda' in names:
        if '作业' in prompt:
            return 'campus_agenda', {'from': str(day), 'to': str(next_week),
                                     'task': {'kind': 'assignments'}, 'include_titles': True}
        if '课' in prompt and '明' in prompt:
            return 'campus_agenda', {'from': str(day + timedelta(days=1)), 'to': str(day + timedelta(days=2)),
                                     'task': {'kind': 'schedule'}, 'include_titles': True, 'include_locations': True}
    return None


def mock(body, fault=''):
    tools = {t['function']['name']: t['function'] for t in body.get('tools', [])}
    call = choose(body['messages'], tools)
    msg = {'role': 'assistant'}
    if call:
        name, args = call
        schema = tools[name]['parameters']
        if name == 'propose_task':
            schema = branches(tools[name])[args['task']]
        if set(schema.get('required', [])) - args.keys() or args.keys() - schema['properties'].keys():
            raise ValueError('工具契约不匹配')
        msg['tool_calls'] = [{'index': 0, 'id': 'fixture', 'type': 'function',
                              'function': {'name': name, 'arguments': json.dumps(args, ensure_ascii=False)}}]
        legacy = name == 'propose_task' and args.get('task') == 'business'
        if fault == 'duplicate' and (legacy or name == 'propose_school_action'):
            msg['tool_calls'].append(dict(msg['tool_calls'][0], id='second', index=1))
        if fault == 'false_success' and (legacy or name == 'query_loans'):
            msg['content'] = '已成功续借图书。'
    else:
        msg['content'] = '请查看本机结果。' if body['messages'][-1]['role'] == 'tool' else '收到。'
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


TASK_TOOLS = {'query_calendar', 'query_loans', 'search_venues', 'propose_school_action', 'propose_agenda_change',
              'query_records', 'propose_booking', 'propose_course', 'propose_ihome', 'propose_course_file',
              'propose_print', 'propose_drive', 'propose_schedule', 'propose_study_selection', 'suggest_study_plan',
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
        if 'receipt' in step and json.loads(text(body['messages'][-1])) != step['receipt']:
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


_trace = None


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
        self.fragments = {}
        self.allowed = set()
        if self.turn is not None:
            from tool_trace import TOOLS, ToolTrace

            global _trace
            if _trace is None:
                _trace = ToolTrace()
            tools = {t['function']['name']: t['function'] for t in body.get('tools', [])}
            self.allowed = tools.keys() & (TOOLS | TASK_TOOLS)
            self.boya = 'propose_task' in tools and 'boya' in branches(tools['propose_task'])
            self.fields = tools.get('submit', {}).get('parameters', {}).get('properties', {})
            self.prompt = next((text(m) for m in reversed(body['messages']) if m['role'] == 'user'), '')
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
                if self.turn is not None:
                    chunk = function.get('arguments')
                    if isinstance(chunk, str):
                        self.fragments.setdefault(index, []).append(chunk)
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
        row['memoryTool'] = 'personal_memory' in self.allowed
        row['boyaTool'] = self.boya
        row['suggestionTool'] = 'suggest_study_plan' in self.allowed
        row['trace'] = [
            _trace.describe(
                self.turn, self.names.get(index), ''.join(self.fragments.get(index, [])), self.fields, self.prompt
            )
            for index in self.calls
        ]
        self.fragments.clear()
        self.prompt = ''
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
