"""只运行 Rust 合成校园用例。默认使用模拟中继，真实实验须同时指定 --live 和 --max-requests。"""

import argparse
import json
import os
import subprocess
import sys
import tempfile
from functools import partial
from pathlib import Path
from urllib.parse import urlsplit

import metrics
from model import DEFAULT_TOTAL_REQUESTS, endpoint
from run import LOCAL, ROOT, model_relay


def recipient(url, model, expect_host=None, expect_model=None):
    try:
        host = endpoint(url).hostname
    except ValueError:
        raise SystemExit('模型服务地址不合规') from None
    if expect_host is not None and host != expect_host.lower():
        raise SystemExit('模型服务主机与 --expect-host 不匹配')
    if expect_model is not None and model != expect_model:
        raise SystemExit('模型名称与 --expect-model 不匹配')


def run_case(case, profile, home):
    port = str(urlsplit(profile['baseUrl']).port)
    # 保留离线构建所需的工具链和依赖缓存。测试进程不继承用户凭据、服务地址或代理。
    env = dict(
        PATH=os.environ['PATH'],
        HOME=str(home),
        TMPDIR=str(home),
        NO_PROXY='127.0.0.1,localhost',
        CARGO_NET_OFFLINE='true',
        CARGO_HOME=os.environ.get('CARGO_HOME', str(Path.home() / '.cargo')),
        RUSTUP_HOME=os.environ.get('RUSTUP_HOME', str(Path.home() / '.rustup')),
        UBAA_SCENARIO_PORT=port,
        UBAA_SCENARIO_TOKEN=profile['apiKey'],
        UBAA_SCENARIO_CASE=str(case),
    )
    if target := os.environ.get('CARGO_TARGET_DIR'):
        env['CARGO_TARGET_DIR'] = target
    cmd = [
        'cargo',
        'test',
        '--locked',
        '-p',
        'ubaa-ai',
        '--lib',
        'task::tests::scenario',
        '--',
        '--ignored',
        '--nocapture',
    ]
    if sys.platform == 'darwin':
        policy = (
            '(version 1)(allow default)(deny network-outbound (remote ip "*:*"))'
            f'(allow network-outbound (remote ip "localhost:{port}"))'
        )
        cmd = ['sandbox-exec', '-p', policy, *cmd]
    test = subprocess.run(
        cmd,
        check=False,
        cwd=ROOT,
        env=env,
        stdout=subprocess.PIPE,
        stderr=subprocess.DEVNULL,
        encoding='utf-8',
        errors='replace',
    )
    lines = [line.removeprefix('验收：') for line in test.stdout.splitlines() if line.startswith('验收：')]
    if len(lines) != 1:
        return None
    try:
        result = json.loads(lines[0])
    except ValueError:
        return None
    if not isinstance(result, dict) or not result:
        return None
    # Rust 断言失败仍保留已脱敏的失败判据，绝不把非零退出判成通过。
    return result if not test.returncode or result.get('passed') is False else None


def experiment(args, folder, prices):
    (folder / 'budget').write_text(json.dumps([args.max_requests, args.max_per_case, args.max_total_requests]))
    if args.script:
        (folder / 'script').write_text(str(args.script))
    counts = folder / 'counts'
    rows, results = [], {}
    failure = None
    check = partial(recipient, expect_host=args.expect_host, expect_model=args.expect_model)
    with model_relay(args.live, folder=folder, on_recipient=check) as profile:
        for turn, case in enumerate(args.cases, start=1):
            if len(rows) >= args.max_requests:
                failure = '本批请求额度已用完，停止后续用例'
                break
            (folder / 'turn').write_text(str(turn))
            with tempfile.TemporaryDirectory(dir=folder) as home:
                result = run_case(case, profile, home)
            if counts.exists():
                rows = [json.loads(line) for line in counts.read_text().splitlines()]
            results[turn] = result or {}
            current = [row for row in rows if row['turn'] == turn]
            if (folder / 'limited').exists():
                failure = '中继已阻止超出预算的请求'
            elif (folder / 'failed').exists():
                failure = '模型中继失败'
            elif result is None:
                failure = 'Rust 测试失败或未返回唯一的验收结果'
            elif args.live and not any(row['live'] for row in current):
                failure = '未观测到本用例的真实模型请求'
            elif args.script and not (folder / 'script_done').exists():
                failure = '离线响应脚本未执行完'
            elif result.get('requests') is not None and metrics.number(result['requests']) != len(current):
                failure = 'Rust 请求数与中继实际请求数不符'
            elif result.get('tools') is not None and metrics.number(result['tools']) != sum(
                r['requested'] for r in current
            ):
                failure = 'Rust 工具调用数与实际调用数不符'
            elif result.get('passed') is False:
                failure = '合成校园用例未通过'
            if failure:
                break
    metrics.report(rows, results, prices)
    if failure:
        print(failure, file=sys.stderr)
        return 1
    return 0


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__, allow_abbrev=False)
    parser.add_argument('cases', type=Path, nargs='+', help='仅传本地合成数据 JSON，每个文件为一个任务')
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument('--live', action='store_true', help='仅限已授权的本机实验')
    mode.add_argument('--script', type=Path, help='单用例离线响应数组，每项为 calls 或 content')
    parser.add_argument('--expect-host', help='启动前核对 HTTPS 主机名')
    parser.add_argument('--expect-model', help='启动前核对模型名称')
    parser.add_argument('--max-requests', type=int, help='本批总请求上限')
    parser.add_argument('--max-per-case', type=int, default=8, help='单个任务的请求上限，默认 8')
    parser.add_argument(
        '--max-total-requests',
        type=int,
        default=DEFAULT_TOTAL_REQUESTS,
        help=f'工作区跨批次真实请求上限，默认 {DEFAULT_TOTAL_REQUESTS}',
    )
    metrics.add_prices(parser)
    args = parser.parse_args(argv)
    prices = metrics.prices_from(parser, args)
    if args.max_requests is None:
        if args.live:
            parser.error('真实实验须显式指定 --max-requests')
        args.max_requests = args.max_per_case * len(args.cases)
    if min(args.max_requests, args.max_per_case, args.max_total_requests) <= 0:
        parser.error('请求上限须为正整数')
    if args.live and args.max_requests > args.max_total_requests:
        parser.error('本批上限不得超过累计上限')
    if not args.live and (args.expect_host is not None or args.expect_model is not None):
        parser.error('模型配置匹配仅用于 --live')
    args.cases = [path.resolve() for path in args.cases]
    if any(path.suffix != '.json' or not path.is_file() for path in args.cases):
        parser.error('用例须为本地合成 JSON 文件')
    if args.script:
        args.script = args.script.resolve()
        if (
            len(args.cases) != 1
            or args.script in args.cases
            or args.script.suffix != '.json'
            or not args.script.is_file()
        ):
            parser.error('离线响应脚本须为独立的 JSON 文件，且只配一个用例')
    if args.live and sys.platform != 'darwin':
        parser.error('真实实验须在本机 macOS 网络沙箱中运行')
    LOCAL.mkdir(mode=0o700, parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=LOCAL) as tmp:
        return experiment(args, Path(tmp), prices)


if __name__ == '__main__':
    sys.exit(main())
