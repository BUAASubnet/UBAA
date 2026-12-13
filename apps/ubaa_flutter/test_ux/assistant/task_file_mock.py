"""单笔办理独立识别、独立核实。仅监听回环，不使用任何外部服务。"""
from contextlib import contextmanager
import json
import secrets
from threading import Thread

import model


class FileCalls:
    def __init__(self, folder):
        self.folder = folder
        self.remaining = ['school_action', 'submit']

    def reply(self, body):
        # 两次都是独立提取，不共享上一次的工具回复。实际文件只交给本机选择器。
        name = self.remaining.pop(0)
        messages = body['messages']
        if (not any(name == t['function']['name'] for t in body['tools'])
                or any(m['role'] == 'tool' for m in messages)
                or '下周练习' not in model.text(messages[-1])
                or 'local-only.txt' in str(body) or 'LOCAL_FILE_CONTENT' in str(body)):
            raise ValueError('文件交接请求不符合预期')
        plan = dict(operation='spoc_submit', terms=['下周练习'])
        args = plan if name == 'school_action' else dict(
            kind='target', action='提交', fields=['name'], plan=plan, unresolved=[],
            instruction=None, reading=None, delegation=None)
        function = dict(name=name, arguments=json.dumps(args, ensure_ascii=False))
        call = dict(index=0, id='fixture', type='function', function=function)
        if not self.remaining:
            (self.folder / 'script_done').touch()
        return model.completion(body, dict(role='assistant', tool_calls=[call]))


@contextmanager
def file_relay(folder):
    # 复用原有 Probe 的认证、敏感内容检查和计量。此进程只服务一个离线文件场景。
    model.config = model.budget = None
    model.folder = folder
    model.failed = folder / 'failed'
    model.token = secrets.token_hex(24)
    model.script = FileCalls(folder)
    with model.ThreadingHTTPServer(('127.0.0.1', 0), model.Probe) as server:
        worker = Thread(target=server.serve_forever)
        worker.start()
        try:
            yield dict(baseUrl=f'http://127.0.0.1:{server.server_port}', apiKey=model.token)
        finally:
            server.shutdown()
            worker.join()
