//! 历史与模型共用凭据和身份标识检查，保护标题、可见问答和从旧记录恢复的上下文。
use rig_core::redact;
use std::{borrow::Cow, ops::Range};

// 识别完整的占位符和函数调用；密码本身也可能以符号开头。
fn reference(value: &str) -> bool {
    let value = value.trim_end_matches([';', '?', '？', '。']);
    (value.starts_with('<') && value.ends_with('>'))
        || (value.starts_with("${") && value.ends_with('}'))
        || (value.starts_with('$')
            && value[1..]
                .chars()
                .all(|c| c.is_ascii_uppercase() || c == '_'))
        || (value.ends_with(')')
            && value.split_once('(').is_some_and(|(prefix, _)| {
                !prefix.is_empty()
                    && prefix
                        .chars()
                        .all(|c| c.is_ascii_alphabetic() || matches!(c, '.' | ':' | '_'))
            }))
}

// 验证码只取连续的数字，标点可以包裹数字，但不能把更长的编号截成验证码。
fn code(tail: &str, name: &str) -> Option<Range<usize>> {
    let rest = tail.trim_start();
    let value = rest
        .strip_prefix([':', '：', '=', '是', '为'])
        .unwrap_or(rest);
    let digits = value.trim_start_matches(|c: char| {
        c.is_whitespace() || "：:!！(（[【「『\"'`“‘、\\".contains(c)
    });
    let start = tail.len() - digits.len();
    if start == 0 && name == "otp" {
        return None;
    }
    let count = digits.bytes().take_while(u8::is_ascii_digit).count();
    ((4..=8).contains(&count)
        && !digits[count..].starts_with(|c: char| c.is_ascii_alphanumeric() || c == '_'))
    .then_some(start..start + count)
}

fn word(text: &str) -> &str {
    text.split(|c: char| c.is_whitespace() || ",，。；;、\"'`”’！？".contains(c))
        .next()
        .unwrap_or_default()
}

// 只对相应语法中的裸值放行；例如 password = "None" 仍然赋了具体的值。
fn example(name: &str, rest: &str, text: &str) -> bool {
    match name {
        "pwd" if rest.starts_with('=') && text.starts_with('/') => true,
        "密码"
            if rest.starts_with([':', '：']) && text.trim_end_matches(['?', '!']) == "怎么办" =>
        {
            true
        }
        "密钥" if rest.starts_with(['是', '为']) => matches!(
            text,
            "AES128" | "AES192" | "AES256" | "AES-128" | "AES-192" | "AES-256"
        ),
        _ => {
            rest.starts_with([':', '：', '='])
                && matches!(
                    text,
                    "null" | "None" | "none" | "false" | "true" | "undefined"
                )
        }
    }
}

// 外部资料在截取前还要排除值不完整的认证字段，保留明确的非凭据示例。
pub(crate) fn raw_field(name: &str, tail: &str) -> bool {
    let rest = tail.trim_start();
    rest.strip_prefix([':', '：', '='])
        .is_some_and(|value| !example(name, rest, word(value.trim_start())))
}

// 引号中的空格和标点也可能是凭据的一部分。只在没有引号时按词和句子分隔。
fn literal(value: &str) -> (&str, Option<char>) {
    let mut chars = value.chars();
    let end = match chars.next() {
        Some(c @ ('"' | '\'' | '`')) => c,
        Some('“') => '”',
        Some('‘') => '’',
        Some('「') => '」',
        Some('『') => '』',
        Some('\\') if chars.next() == Some('"') => '"',
        _ => return (value, None),
    };
    (chars.as_str(), Some(end))
}

fn assigned(tail: &str, name: &str) -> Option<Range<usize>> {
    let rest = tail
        .strip_prefix(['\'', '"'])
        .filter(|s| s.trim_start().starts_with([':', '：', '=']))
        .unwrap_or(tail);
    if matches!(name, "验证码" | "动态码" | "otp") {
        let span = code(rest, name)?;
        let offset = tail.len() - rest.len();
        return Some(offset + span.start..offset + span.end);
    }
    let rest = rest.trim_start();
    let direct = rest.strip_prefix([':', '：', '=', '是', '为']);
    let value = if let Some(value) = direct {
        value
    } else {
        let rest = rest.strip_prefix('已').unwrap_or(rest);
        ["设置", "修改", "重置", "设", "改"]
            .into_iter()
            .find_map(|verb| rest.strip_prefix(verb))?
            .strip_prefix(['为', '成'])?
    };
    let natural = rest.starts_with(['是', '为']);
    let value = if natural || direct.is_none() {
        value
            .trim_start()
            .trim_start_matches([':', '：'])
            .trim_start()
    } else {
        value.trim_start()
    };
    if reference(value) {
        return None;
    }
    // 声明参数、字段类型不等于写入凭据值。带引号的字面值仍按赋值检查。
    if rest.starts_with(':')
        && value
            .split([',', ';', ')', ' ', '}'])
            .next()
            .is_some_and(|ty| {
                matches!(
                    ty,
                    "&str" | "String" | "str" | "string" | "Option<String>" | "Option<&str>"
                )
            })
    {
        return None;
    }
    let (value, quote) = literal(value);
    let start = tail.len() - value.len();
    let cookie = matches!(name, "cookie" | "set-cookie");
    let text = if let Some(end) = quote {
        value.split(end).next()?
    } else if cookie {
        // 一行可包含多对 Cookie，不能只隐藏分号前的第一项。
        value.split(['\n', '\r', '。', '，']).next()?
    } else {
        word(value)
    };
    if reference(text) || text == redact::REDACTED || (quote.is_none() && example(name, rest, text))
    {
        return None;
    }
    let sensitive = if cookie {
        text.split_once('=')
            .is_some_and(|(k, v)| !k.is_empty() && !v.is_empty())
    } else {
        text.len() >= 4
            && (quote.is_some() || !natural || text.chars().any(|c| c.is_ascii_alphanumeric()))
    };
    sensitive.then_some(start..start + text.len())
}

// 同步恢复码是连续 64 个十六进制字符。摘要标签只说明紧随其后的值，不能豁免整条消息。
fn recovery_codes(lower: &str) -> impl Iterator<Item = Range<usize>> + '_ {
    let mut rest = lower;
    std::iter::from_fn(move || {
        while !rest.is_empty() {
            rest = rest.trim_start_matches(|c: char| !c.is_ascii_hexdigit());
            let start = lower.len() - rest.len();
            rest = rest.trim_start_matches(|c: char| c.is_ascii_hexdigit());
            let end = lower.len() - rest.len();
            if end - start >= 64 {
                let label =
                    lower[..start].trim_end_matches([' ', '\t', '=', ':', '：', '\'', '"', '`']);
                if !label.ends_with("sha256") && !label.ends_with("sha-256") {
                    return Some(start..end);
                }
            }
        }
        None
    })
}

// 无标签时只认完整的手机号或带出生日期的身份证号，不能把普通八位课程号当成学号。
fn standalone_id(value: &str) -> bool {
    let digits = |s: &str| s.bytes().all(|b| b.is_ascii_digit());
    match value.as_bytes() {
        [b'1', b'3'..=b'9', ..] if value.len() == 11 => digits(value),
        [.., b'0'..=b'9' | b'x'] if value.len() == 18 => {
            digits(&value[..17])
                && chrono::NaiveDate::parse_from_str(&value[6..14], "%Y%m%d").is_ok()
        }
        _ => false,
    }
}

// 手机号常写成三段。只取号码本身，保留后面的课程、日期和时间。
fn phone_len(value: &str) -> Option<usize> {
    let local = value
        .strip_prefix("86")
        .unwrap_or(value)
        .trim_start_matches([' ', '-']);
    let (last, _) = local
        .bytes()
        .enumerate()
        .take_while(|(_, b)| b.is_ascii_digit() || matches!(b, b' ' | b'-'))
        .filter(|(_, b)| b.is_ascii_digit())
        .nth(10)?;
    let end = last + 1;
    (!local[end..].starts_with(|c: char| c.is_ascii_alphanumeric()))
        .then_some(value.len() - local.len() + end)
}

fn identifiers(lower: &str) -> impl Iterator<Item = Range<usize>> + '_ {
    let separator = |c: char| !c.is_ascii_alphanumeric() && c != '_';
    let mut offset = 0;
    lower.split_inclusive(separator).filter_map(move |part| {
        let start = offset;
        offset += part.len();
        let value = part.trim_end_matches(separator);
        if value.is_empty() || !value.bytes().any(|b| b.is_ascii_digit()) {
            return None;
        }
        let label = lower[..start].trim_end_matches(|c: char| {
            c.is_whitespace() || "是为=:：+（(【[「『\"'`“‘\\".contains(c)
        });
        let named = |names: &[&str]| names.iter().any(|name| label.ends_with(name));
        let phone = named(&[
            "手机",
            "手机号",
            "手机号码",
            "联系电话",
            "phone",
            "mobile",
            "phone_number",
        ]);
        let student = named(&[
            "学号",
            "学生证号",
            "student_id",
            "studentid",
            "student_no",
            "student_number",
        ]);
        let card = named(&[
            "身份证",
            "身份证号",
            "身份证号码",
            "证件号",
            "证件号码",
            "id_card_number",
        ]);
        let len = if phone {
            phone_len(&lower[start..])?
        } else if standalone_id(value)
            || (student && value.len() >= 5)
            || (card && matches!(value.len(), 15 | 18))
        {
            value.len()
        } else {
            return None;
        };
        Some(start..start + len)
    })
}

const NAMES: &[&str] = &[
    "密码",
    "口令",
    "凭据",
    "验证码",
    "动态码",
    "密钥",
    "恢复码",
    "令牌",
    "password",
    "passwd",
    "pwd",
    "otp",
    "api_key",
    "api-key",
    "api key",
    "apikey",
    "access_token",
    "refresh_token",
    "token",
    "cookie",
    "set-cookie",
];

// 只转换 ASCII 大小写，原文与匹配用的字符串有相同的字节位置。
fn spans<'a>(input: &'a str, lower: &'a str) -> impl Iterator<Item = Range<usize>> + 'a {
    let embedded = |i| input[..i].ends_with(|c: char| c.is_ascii_alphanumeric() || c == '_');
    let keys = lower.match_indices("sk-").filter_map(move |(i, prefix)| {
        let length = lower[i + prefix.len()..]
            .bytes()
            .take_while(|b| b.is_ascii_alphanumeric() || b"-_".contains(b))
            .count();
        (!embedded(i) && length >= 16).then_some(i..i + prefix.len() + length)
    });
    let known = redact::find(input).filter_map(|hit| {
        (hit.kind != redact::Kind::Assigned
            || !reference(input[hit.range.start..].lines().next().unwrap_or_default()))
        .then_some(hit.range)
    });
    let bearer = lower.match_indices("bearer ").filter_map(|(i, prefix)| {
        let rest = input[i + prefix.len()..].trim_start();
        let token = word(rest);
        let start = input.len() - rest.len();
        (token.len() >= 8
            && !reference(token)
            && token
                .bytes()
                .take(8)
                .all(|b| b.is_ascii_alphanumeric() || b"-_./+".contains(&b)))
        .then_some(start..start + token.len())
    });
    let fields = NAMES.iter().flat_map(move |&name| {
        lower.match_indices(name).filter_map(move |(i, _)| {
            if name.is_ascii() && embedded(i) {
                return None;
            }
            let offset = i + name.len();
            let span = assigned(&input[offset..], name)?;
            Some(offset + span.start..offset + span.end)
        })
    });
    recovery_codes(lower)
        .chain(identifiers(lower))
        .chain(keys)
        .chain(known)
        .chain(bearer)
        .chain(fields)
}

/// 识别具体凭据和强身份标识，保留普通数字、课程代码和对敏感术语的讨论。
#[must_use]
pub fn sensitive_input(input: &str) -> bool {
    spans(input, &input.to_ascii_lowercase()).next().is_some()
}

fn unquoted(prompt: &str) -> impl Iterator<Item = (usize, char)> + '_ {
    // 先配对再跳过。孤立引号只占自己的位置，不能连同后面的否定或本人委托一起吞掉。
    let mut pending = Vec::<(char, usize)>::new();
    let mut quoted = Vec::<(usize, usize)>::new();
    for (at, ch) in prompt.char_indices() {
        if matches!(ch, '\'' | '’')
            && prompt[..at].ends_with(|c: char| c.is_ascii_alphanumeric())
            && prompt[at + ch.len_utf8()..].starts_with(|c: char| c.is_ascii_alphanumeric())
        {
            continue;
        }
        let close = match ch {
            '‘' => Some('’'),
            '“' => Some('”'),
            '「' => Some('」'),
            '《' => Some('》'),
            '『' => Some('』'),
            '"' | '`' | '\'' => Some(ch),
            '’' | '”' | '」' | '》' | '』' => None,
            _ => continue,
        };
        let end = at + ch.len_utf8();
        if let Some(i) = pending.iter().rposition(|&(expected, _)| expected == ch) {
            let index = pending[i].1;
            pending.truncate(i);
            quoted.truncate(index + 1);
            quoted[index].1 = end;
        } else {
            if let Some(close) = close {
                pending.push((close, quoted.len()));
            }
            quoted.push((at, end));
        }
    }
    let mut ranges = quoted.into_iter().peekable();
    prompt.char_indices().filter(move |&(at, _)| {
        while ranges.next_if(|&(_, end)| at >= end).is_some() {}
        ranges.peek().is_none_or(|&(start, _)| at < start)
    })
}
// 沿用行首引用和明确的正文标签，不从书名、工具状态或模型回答猜来源。
pub(crate) fn pasted_body(text: &str) -> bool {
    if text.lines().any(|line| {
        line.trim_start()
            .strip_prefix('>')
            .is_some_and(|body| !body.trim().is_empty())
    }) {
        return true;
    }
    unquoted(text).any(|(at, ch)| {
        matches!(ch, ':' | '：')
            && !text[at + ch.len_utf8()..].trim().is_empty()
            && ["通知", "群消息", "公告", "邮件正文", "文件正文"]
                .iter()
                .any(|label| text[..at].trim_end().ends_with(label))
    })
}

pub(super) fn history_text(input: &str) -> Cow<'_, str> {
    let mut ranges: Vec<_> = spans(input, &input.to_ascii_lowercase()).collect();
    if ranges.is_empty() {
        return Cow::Borrowed(input);
    }
    // 同一个值可能同时命中字段名和密钥格式，重叠部分只替换一次。
    ranges.sort_unstable_by_key(|span| span.start);
    let mut masked = String::with_capacity(input.len());
    let mut from = 0;
    for span in ranges {
        if span.start >= from {
            masked.push_str(&input[from..span.start]);
            masked.push_str("<已隐藏>");
        }
        from = from.max(span.end);
    }
    masked.push_str(&input[from..]);
    Cow::Owned(masked)
}

#[test]
fn repeated_masking_preserves_prose_and_removes_overlapping_values() {
    let key = format!("sk-{}", "test".repeat(4));
    let source = format!(
        "API_KEY={key}，注意保密。\nCookie: first=fixture; second=example\n验证码是“731092”！课程编号（123456）。"
    );
    let masked = history_text(&source);
    assert_eq!(
        masked,
        "API_KEY=<已隐藏>，注意保密。\nCookie: <已隐藏>\n验证码是“<已隐藏>”！课程编号（123456）。"
    );
    assert!(!sensitive_input(&masked));
    assert_eq!(history_text(&masked), masked);
}
