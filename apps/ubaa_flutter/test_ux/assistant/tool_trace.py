"""专用合成场景诊断：只保留固定枚举和布尔值，不保留工具参数、原文或模型标识。"""
import json


TOOLS = {'propose_task', 'submit', 'campus_agenda', 'find_study_classrooms',
         'suggest_study_plan', 'personal_memory', 'school_action', 'read_selected_record',
         'classroom_evidence'}


def _enum(value, allowed):
    if value is None:
        return 'absent'
    return value if isinstance(value, str) and value in allowed.split() else 'other'


def _evidence(value, prompt):
    if not isinstance(value, str) or not value.strip():
        return 'missing'
    return 'present' if value in prompt else 'ungrounded'


def _window(value):
    if not isinstance(value, dict):
        return {'windowSupplied': value is not None, 'hasWindow': False}
    a, b = value.get('start_minute'), value.get('end_minute')
    valid = type(a) is int and type(b) is int and 0 <= a < b <= 1440
    return {'windowSupplied': True, 'hasWindow': valid, 'permitsEarly': valid and a <= 480 < b,
            'allowsFirstHour': valid and a <= 480 and b >= 540,
            'allowsNextHour': valid and a <= 540 and b >= 600}


def _describe(name, args, fields, prompt):
    if name == 'submit':
        family = next((target for key, target in [('plan', 'business'), ('operation', 'agenda'), ('intent', 'study'),
                                                  ('action', 'memory')] if key in fields), 'other')
    elif name == 'school_action':
        family = 'business'
    elif name == 'propose_task':
        family = _enum(args.get('task'), 'classroom campus business boya clarify agenda study')
    else:
        family = {'personal_memory': 'memory', 'suggest_study_plan': 'suggestion'}.get(name, 'other')
    if family == 'business' and 'items' in fields and args.get('kind') == 'suggestion':
        family = 'boya'
    result = {'family': family, 'review': name == 'submit'}
    if family in ('study', 'boya', 'business'):
        order = args.get('enrollment') if family == 'boya' and name == 'propose_task' else args
        if isinstance(order, dict):
            result['instruction'] = _evidence(order.get('instruction'), prompt)
    details = args.get('proposal') or args.get('enrollment') or args
    reading = details.get('reading') if isinstance(details, dict) else None
    if isinstance(reading, dict):
        result['force'] = _enum(reading.get('force'), 'command request selection negated consultation uncertain')
        limits = reading.get('limits')
        result['hasLimits'] = bool(limits)
        result['unbound'] = isinstance(limits, list) and any(
            isinstance(entry, dict) and entry.get('parameter') == 'unsupported' for entry in limits)
    if family == 'boya' and name == 'propose_task':
        proof = args.get('enrollment')
        result['enrollment'] = isinstance(proof, dict)
        if isinstance(proof, dict):
            terms = proof.get('terms')
            result.update(action=_evidence(proof.get('action'), prompt),
                          delegation=_evidence(proof.get('delegation'), prompt),
                          topic=proof.get('fields') == ['topic'],
                          termsGrounded=isinstance(terms, list) and bool(terms) and
                          all(_evidence(term, prompt) == 'present' for term in terms))
    if family == 'boya' and name == 'submit':
        items = args.get('items')
        item = items[0] if isinstance(items, list) and len(items) == 1 else None
        result.update(intent='suggestion', unresolved=bool(args.get('unresolved')),
                      topic=isinstance(item, dict) and item.get('topic') == 'boya',
                      termsGrounded=isinstance(item, dict) and all(_evidence(item.get(k), prompt) == 'present'
                                                                 for k in ('evidence', 'filter')))

    if family == 'business':
        plan = args.get('plan') if name == 'submit' else args
        if not isinstance(plan, dict):
            return result | {'invalid': True}
        result['operation'] = _enum(plan.get('operation'), 'bykc_select loan_renew')
        if name == 'submit':
            terms = plan.get('terms')
            result.update(intent=_enum(args.get('kind'), 'target delegate suggestion clarify query'),
                          action=_evidence(args.get('action'), prompt),
                          delegation=_evidence(args.get('delegation'), prompt),
                          unresolved=bool(args.get('unresolved')), topic=args.get('fields') == ['topic'],
                          termsGrounded=isinstance(terms, list) and bool(terms) and
                          all(_evidence(term, prompt) == 'present' for term in terms))
    if family == 'agenda':
        item = args.get('proposal') if name == 'propose_task' else args
        if not isinstance(item, dict):
            return result | {'invalid': True}
        selection = item.get('selection') if isinstance(item.get('selection'), dict) else {}
        return result | dict(selection=_enum(selection.get('range'), 'whole position'),
                             scopeEvidence=_evidence(selection.get('evidence'), prompt),
                             operation=_enum(item.get('operation'), 'create move cancel none'),
                             directive=_evidence(item.get('directive'), prompt),
                             kind=_enum(item.get('kind'), 'event task'),
                             source=_enum(item.get('source', 'current'), 'current previous_notice continuation'),
                             missing=_enum(item.get('missing'), 'time location recurrence notice target selection'),
                             recent=item.get('recent') is True, batch=item.get('batch') is True,
                             hasTitle=bool(item.get('title')), hasPlace=bool(item.get('location')),
                             hasStart=bool(item.get('start')), hasEnd=bool(item.get('end')),
                             hasDate=bool(item.get('date')), hasOffset=type(item.get('minutes')) is int,
                             relativeConflict=item.get('minutes') is not None and bool(item.get('start') or item.get('due')))
    if family == 'memory':
        result.update(action=_enum(args.get('action'), 'remember suggest forget show recall none'),
                      seating=args.get('scope') == 'seating' or args.get('seating') is True)
        for key in ('directive', 'topic', 'text'):
            result[key] = _evidence(args.get(key), prompt)
        if name != 'submit':
            result.update(_window(args.get('study_window')))
            result['kind'] = _enum(args.get('kind'), 'preference goal learning_experience')
        directive, text, topic = (args.get(k) for k in ('directive', 'text', 'topic'))
        if isinstance(directive, str):
            result['includesTopic'] = isinstance(topic, str) and bool(topic) and topic in directive
            result['includesText'] = isinstance(text, str) and bool(text) and text in directive
    if family in ('study', 'suggestion'):
        if name == 'propose_task':
            result['directive'] = _evidence(args.get('directive'), prompt)
        if name == 'submit':
            result.update(intent=_enum(args.get('intent'), 'schedule suggestion question other'),
                          directive=_evidence(args.get('directive'), prompt), unresolved=bool(args.get('unresolved')))
        request = args if family == 'suggestion' else args.get('request')
        result['hasRequest'] = isinstance(request, dict)
        if result['hasRequest']:
            required = ('from', 'to', 'minutes', 'start_minute', 'end_minute', 'sessions', 'preference', 'before_next_exam')
            result.update(_window(request))
            result.update(complete=all(request.get(k) is not None for k in required),
                          multiple=type(request.get('sessions')) is int and request['sessions'] > 1,
                          explicit=request.get('explicit_window') is True,
                          beforeExam=request.get('before_next_exam') is True, subjects=bool(request.get('subjects')),
                          preference=_enum(request.get('preference'), 'earlier later'))
    return result


class ToolTrace:
    """流式片段只拼到本次响应结束。跨请求只比较同轮同类标志，不推断原始字段相等。"""
    def __init__(self):
        self.previous = None

    def describe(self, turn, name, raw, fields, prompt):
        if name not in TOOLS:
            return {'unsupported': True}
        try:
            args = json.loads(raw)
        except (ValueError, RecursionError):
            return {'invalid': True}
        if not isinstance(args, dict):
            return {'invalid': True}
        result = _describe(name, args, fields, prompt)
        if name == 'submit':
            if self.previous and self.previous[0] == turn:
                prior = self.previous[1]
                result['changed'] = sorted(k for k in result.keys() & prior.keys()
                                           if k != 'review' and result[k] != prior[k])
            self.previous = None
        elif name in ('propose_task', 'personal_memory'):
            self.previous = turn, result
        return result
