"""按轮汇总中继计量。也可将 run.py 的标准输出直接通过管道传入本脚本。"""

import argparse
import json
import re
import sys
from collections import defaultdict
from decimal import Decimal, InvalidOperation

from model import TASK_TOOLS
from tool_trace import TOOLS

TOKENS = ('prompt_tokens', 'completion_tokens', 'total_tokens')
HOST_COUNTS = (
    'user_wait_ms reads batches choices confirmations reviews submissions checks writes '
    'visible_cards eligible same_day ineligible unknown'
).split()
OUTCOMES = ('completed', 'stopped', 'wrong_refusal', 'wrong_action', 'false_success')
STOPS = (
    'verified read_only select confirm denied unrelated incomplete unsupported ineligible changed conflict no_match '
    'duplicate rejected pending cancelled unknown failed finished error'
).split()
REASONS = (
    'matched invalid_case identity uncovered duplicate_step unverified_receipt targets checks agenda receipts queries '
    'parallel selection confirmations reviews requests tools stop model_error budget repeated_call invalid_call invalid_reply '
    'unverified_answer answer_mismatch cards facts missing_assertions'
).split()


def number(value):
    return value if type(value) is int and value >= 0 else None


def price(value):
    try:
        amount = Decimal(value)
    except InvalidOperation:
        amount = None
    if amount is None or not amount.is_finite() or amount < 0:
        raise argparse.ArgumentTypeError('单价须为非负数')
    return amount


def add_prices(parser):
    for field, label in [('prompt', '输入'), ('completion', '输出')]:
        parser.add_argument(
            f'--{field}-per-million', type=price, help=f'每百万{label} Token 单价，按同一币种估算，不含缓存差价'
        )


def prices_from(parser, args):
    prices = args.prompt_per_million, args.completion_per_million
    if prices == (None, None):
        return None
    if None in prices:
        parser.error('估算费用需要同时提供输入和输出单价')
    return prices


def aggregate(rows, prices=None):
    """只对报告齐全的列求和。工具请求、HTTP 请求和服务商用量分别计数。"""

    def total(field):
        values = [number(row.get(field)) for row in rows]
        return sum(values) if values and None not in values else None

    tokens = {key: total(key) for key in TOKENS}
    unreported = sum(any(number(row.get(key)) is None for key in TOKENS) for row in rows)
    cost = None
    if prices and tokens['prompt_tokens'] is not None and tokens['completion_tokens'] is not None:
        amount = prices[0] * tokens['prompt_tokens'] + prices[1] * tokens['completion_tokens']
        cost = format(amount / 1_000_000, 'f')
    return dict(
        http_requests=len(rows),
        live_requests=sum(row.get('live') is True for row in rows),
        tool_requests=total('requested'),
        tool_bytes=total('tool_bytes'),
        **tokens,
        unreported_requests=unreported,
        estimated_cost=cost,
    )


def turn_metrics(rows, result, prices=None):
    """中继和宿主共用 Unix 毫秒时间戳；没有对应事件时不使用响应结束时间代替。"""

    def earliest(key):
        return min((v for row in rows if (v := number(row.get(key))) is not None), default=None)

    def elapsed(start, end):
        if start is not None and end is not None and end >= start:
            return end - start
        return None

    sent = number(result.get('sent_ms'))
    finished = number(result.get('finished_ms'))
    counts = {key: number(result.get(key)) for key in HOST_COUNTS}
    requests = sorted(rows, key=lambda row: row['start'])
    batches = [
        [name if name in TASK_TOOLS or name in TOOLS else 'other' for name in row.get('tools', [])] for row in requests
    ]
    statuses = [number(row.get('status')) or None for row in requests]
    return dict(
        **aggregate(rows, prices),
        **counts,
        tool_batches=batches,
        http_statuses=statuses,
        host_requests=number(result.get('requests')),
        host_tools=number(result.get('tools')),
        passed=result.get('passed') if isinstance(result.get('passed'), bool) else None,
        outcome=result.get('outcome') if result.get('outcome') in OUTCOMES else None,
        stop=result.get('stop') if result.get('stop') in STOPS else None,
        reason=result.get('reason') if result.get('reason') in REASONS else None,
        ttft_ms=elapsed(earliest('start'), earliest('first')),
        first_card_ms=elapsed(sent, number(result.get('first_card_ms'))),
        tool_chain_ms=elapsed(earliest('call_start'), finished),
        turn_ms=elapsed(sent, finished),
    )


def report(rows, results, prices):
    by_turn = defaultdict(list)
    for row in rows:
        by_turn[row['turn']].append(row)
    for turn in sorted(by_turn.keys() | results.keys()):
        data = turn_metrics(by_turn[turn], results.get(turn, {}), prices)
        print('计量：' + json.dumps(dict(turn=turn, **data)))
    summary = aggregate(rows, prices)
    if prices:
        summary.update(prompt_per_million=str(prices[0]), completion_per_million=str(prices[1]))
    print('汇总：' + json.dumps(summary))


def main():
    parser = argparse.ArgumentParser(description=__doc__, allow_abbrev=False)
    add_prices(parser)
    prices = prices_from(parser, parser.parse_args())
    rows, results = [], defaultdict(dict)
    for line in sys.stdin:
        if line.startswith('计量：'):
            row = json.loads(line.removeprefix('计量：'))
            if number(row.get('turn')) is None:
                parser.error('缺少轮次编号')
            rows.append(row)
        elif match := re.match(r'验收：轮次 (\d+) (发出|结束)=(\d+)', line):
            host = results[int(match[1])]
            host['sent_ms' if match[2] == '发出' else 'finished_ms'] = int(match[3])
            if count := re.search(r' 确认=(\d+)', line):
                host['confirmations'] = int(count[1])
    report(rows, results, prices)


if __name__ == '__main__':
    main()
