"""读取 Rust 诊断上下文和属性。匹配类型由 Clippy 判定。"""
from bisect import bisect_left
from collections import defaultdict
import re

TOKEN = re.compile(r'''//[^\n]*|/\*|(?:br|cr|r)(\#{0,255})"[\s\S]*?"\1|'''
                   r'''(?:b|c)?"(?:\\[\s\S]|[^"\\])*"|'''
                   r"""b?'(?:\\(?:u\{[\da-fA-F_]+\}|x[\da-fA-F]{2}|[^\n])|[^'\\\n])'|"""
                   r"""'[\w]+|(?:r#)?[^\W\d]\w*|\d[\w_]*|::|=>|->|[^\s]""")
COMMENT = re.compile(r'/\*|\*/')
NAME = re.compile(r'(?:r#)?[^\W\d]\w*')
SUGGESTED_VARIANT = re.compile(r'(?:(?:r#)?\w+::)+(?:r#)?\w+')


class Source:
    def __init__(self, content):
        self.content = content
        self.text = content.decode()
        self.tokens, self.offsets, self.pairs, self.blocks = [], [], {}, []
        self.parents, self.items, self.imports = {}, {}, defaultdict(dict)
        self.enums = defaultdict(list)
        self.enum_blocks, self.glob_imports, self.impl_paths = defaultdict(set), defaultdict(list), {}
        self.tokenize()
        self.index_items()

    def tokenize(self):
        stack, block, offset = [], -1, 0
        while match := TOKEN.search(self.text, offset):
            word = match[0]
            offset = match.end()
            if word.startswith('//'):
                continue
            if word == '/*':
                depth = 1
                while depth and (boundary := COMMENT.search(self.text, offset)):
                    depth += 1 if boundary[0] == '/*' else -1
                    offset = boundary.end()
                continue
            index = len(self.tokens)
            self.tokens.append(word)
            self.offsets.append(match.start())
            self.blocks.append(block)
            if word in ('{', '(', '['):
                stack.append(index)
                if word == '{':
                    self.parents[index] = block
                    block = index
            elif word in ('}', ')', ']'):
                opening = stack.pop()
                self.pairs[opening] = index
                if word == '}':
                    block = self.parents[opening]

    def parts(self, start, end):
        position = start
        while position < end:
            if self.tokens[position] == ',':
                if start < position:
                    yield start, position
                start = position + 1
            position = self.pairs.get(position, position) + 1
        if start < end:
            yield start, end

    def terminator(self, position):
        angle = 0
        while position < len(self.tokens):
            token = self.tokens[position]
            if token == '<' and not (
                position + 1 < len(self.tokens)
                and self.tokens[position + 1] == '='
                and self.offsets[position + 1] == self.offsets[position] + 1
            ):
                angle += 1
            elif token == '>':
                angle = max(0, angle - 1)
            elif angle == 0 and token in ('{', ';', '}', '='):
                return position
            position = self.pairs.get(position, position) + 1
        return position

    def uses(self, start, end, prefix=()):
        for first, last in self.parts(start, end):
            words = self.tokens[first:last]
            if '{' in words:
                group = words.index('{')
                path = prefix + tuple(word for word in words[:group] if word != '::')
                yield from self.uses(first + group + 1, self.pairs[first + group], path)
                continue
            rename = words.index('as') if 'as' in words else len(words)
            path = prefix + tuple(word for word in words[:rename] if word != '::')
            if path and path[-1] == 'self' and len(path) > 1:
                path = path[:-1]
            if path:
                yield words[-1] if rename < len(words) else path[-1], path

    def index_items(self):
        for index, word in enumerate(self.tokens[:-1]):
            name = self.tokens[index + 1]
            if (word == 'use' and self.tokens[index - 1] != '::'
                    and (NAME.fullmatch(name) or name in {'{', '::'})):
                end = self.tokens.index(';', index + 1)
                block = self.blocks[index]
                for binding, path in self.uses(index + 1, end):
                    if binding == '*':
                        self.glob_imports[block].append(path[:-1])
                    else:
                        self.imports[block][binding] = path
            elif word == 'type' and NAME.fullmatch(name):
                equals = self.terminator(index + 2)
                if self.tokens[equals:equals + 1] == ['=']:
                    path = self.type_path(equals + 1)
                    if path:
                        self.imports[self.blocks[index]][name] = path
            elif word in {'fn', 'enum', 'mod', 'trait'} and NAME.fullmatch(name):
                end = self.terminator(index + 2)
                if self.tokens[end:end + 1] == ['{']:
                    self.items[end] = (word, name)
                    if word == 'enum':
                        self.enums[name].append(self.enum_variants(end))
                        self.enum_blocks[self.blocks[index]].add(name)
            elif word == 'impl' and (index == 0 or self.tokens[index - 1]
                                     in {';', '}', '{', ']', 'pub', 'unsafe'}):
                end = self.terminator(index + 1)
                if self.tokens[end:end + 1] == ['{']:
                    path = self.impl_type(self.tokens[index + 1:end])
                    if path:
                        self.impl_paths[end] = path
                        self.items[end] = (word, path[-1])

    def type_path(self, position):
        if self.tokens[position:position + 1] == ['::']:
            position += 1
        path = []
        while position < len(self.tokens) and NAME.fullmatch(self.tokens[position]):
            path.append(self.tokens[position])
            position += 1
            if self.tokens[position:position + 1] != ['::']:
                break
            position += 1
        return tuple(path)

    def impl_type(self, header):
        depth, path = 0, []
        for word in header:
            if word == 'where' and depth == 0:
                break
            if word == '<':
                depth += 1
            elif word == '>':
                depth -= 1
            elif depth == 0:
                if word == 'for':
                    path.clear()
                else:
                    path.append(word)
        return tuple(word for word in path if NAME.fullmatch(word) and word != 'mut')

    def enum_variants(self, body):
        variants = set()
        for first, end in self.parts(body + 1, self.pairs[body]):
            while self.tokens[first:first + 2] == ['#', '[']:
                first = self.pairs[first + 1] + 1
            if first < end:
                variants.add(self.tokens[first])
        return variants

    def scopes(self, index):
        block = self.blocks[index]
        while block != -1:
            yield block
            block = self.parents[block]
        yield -1

    def label(self, index):
        names = [self.items[block][1] for block in self.scopes(index) if block in self.items]
        return '::'.join(reversed(names))

    def match_index(self, offset):
        return bisect_left(self.offsets, len(self.content[:offset].decode()))

    def bindings(self, index):
        for block in self.scopes(index):
            yield block
            if self.items.get(block, (None,))[0] == 'mod':
                break

    def resolve_path(self, path, index):
        if path == ('Self',):
            impl = next((block for block in self.scopes(index) if block in self.impl_paths), None)
            if impl is None:
                return ()
            path, index = self.impl_paths[impl], impl
        seen = set()
        while path and path[0] not in seen:
            seen.add(path[0])
            for block in self.bindings(index):
                if binding := self.imports.get(block, {}).get(path[0]):
                    path = binding + path[1:]
                    break
            else:
                break
        return path

    def enum_match(self, suggestion, index, candidates, own_crates, extern_crates):
        variants = [word.split('::') for word in SUGGESTED_VARIANT.findall(suggestion)]
        if not variants:
            return None
        written = tuple(variants[0][:-1])
        path = self.resolve_path(written, index)
        foreign = extern_crates - own_crates
        if not path or (len(path) > 1 and path[0] in foreign):
            return None
        name = path[-1]
        suggested = {variant[-1] for variant in variants}
        if not any(suggested <= valid for valid in candidates.get(name, ())):
            return None
        if path == written == (name,):
            local, external_glob = False, False
            for block in self.bindings(index):
                local |= name in self.enum_blocks.get(block, ())
                for glob in self.glob_imports.get(block, ()):
                    resolved = self.resolve_path(glob, index)
                    external_glob |= bool(resolved and resolved[0] in foreign)
            if external_glob and not local:
                return None
        return name

    def suppressions(self):
        for index, word in enumerate(self.tokens):
            if word != '#':
                continue
            first = index + 1
            inner = self.tokens[first:first + 1] == ['!']
            first += inner
            if self.tokens[first:first + 1] != ['[']:
                continue
            end = self.pairs[first]
            for lint in self.unexplained(first + 1, end):
                label = self.label(index)
                if not inner:
                    label = '::'.join(filter(None, (label, self.attributed_item(end + 1))))
                yield label or '<文件>', lint

    def attributed_item(self, first):
        while self.tokens[first:first + 2] == ['#', '[']:
            first = self.pairs[first + 1] + 1
        end = self.terminator(first)
        signature = self.tokens[first:end]
        for index, word in enumerate(signature[:-1]):
            if word in {'fn', 'mod', 'trait', 'struct', 'enum', 'const', 'static', 'type', 'let'}:
                name = signature[index + 1]
                if NAME.fullmatch(name) and name not in {'fn', 'mut', 'unsafe'}:
                    return name
        return ''.join(signature) or '<块>'

    def unexplained(self, first, end):
        kind = self.tokens[first]
        if self.tokens[first + 1:first + 2] != ['(']:
            return
        fields = list(self.parts(first + 2, end - 1))
        if kind == 'cfg_attr':
            for start, stop in fields[1:]:
                yield from self.unexplained(start, stop)
        elif kind in {'allow', 'expect'}:
            lints = [self.tokens[start:stop] for start, stop in fields]
            if any(field[:2] == ['reason', '='] and len(field) == 3
                   and field[2].partition('"')[2].rpartition('"')[0].strip() for field in lints):
                return
            for field in lints:
                if field[0] != 'reason':
                    yield f'{kind}:{"".join(field)}'
