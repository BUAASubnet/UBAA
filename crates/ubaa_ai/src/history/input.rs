//! 历史与模型共用凭据检查，保护标题、可见问答和从旧记录恢复的上下文。
use rig_core::redact;
use std::borrow::Cow;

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

fn assigned(tail: &str, name: &str) -> bool {
    let tail = tail.strip_prefix(['\'', '"']).unwrap_or(tail);
    let spaced = tail.starts_with(char::is_whitespace);
    let tail = tail.trim_start();
    let value = match tail.strip_prefix([':', '：', '=', '是', '为']) {
        Some(rest) => rest,
        None if spaced && matches!(name, "验证码" | "动态码" | "otp") => tail,
        None => return false,
    };
    let natural = tail.starts_with(['是', '为']);
    let value = value.trim_start();
    if reference(value) {
        return false;
    }
    // 声明参数、字段类型不等于写入凭据值。带引号的字面值仍按赋值检查。
    if tail.starts_with(':')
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
        return false;
    }
    let value = value.trim_start_matches(['"', '\'', '`']);
    let value = value
        .split(|c: char| {
            c.is_whitespace()
                || matches!(
                    c,
                    ',' | '，' | '。' | '；' | ';' | '"' | '\'' | '`' | '?' | '？'
                )
        })
        .next()
        .unwrap_or_default();
    if reference(value) {
        return false;
    }
    match name {
        "验证码" | "动态码" | "otp" => {
            (4..=8).contains(&value.len()) && value.bytes().all(|c| c.is_ascii_digit())
        }
        "cookie" | "set-cookie" => value
            .split_once('=')
            .is_some_and(|(k, v)| !k.is_empty() && !v.is_empty()),
        _ => {
            value.len() >= 4
                && (!natural || value.chars().any(|c| c.is_ascii_alphanumeric()))
                && !matches!(value, "null" | "none" | "false" | "true" | "undefined")
        }
    }
}

// 同步恢复码是连续 64 个十六进制字符。摘要标签只说明紧随其后的值，不能豁免整条消息。
fn contains_recovery_code(lower: &str) -> bool {
    let mut digits = 0;
    for (i, byte) in lower.bytes().enumerate() {
        if !byte.is_ascii_hexdigit() {
            digits = 0;
            continue;
        }
        digits += 1;
        if digits == 64 {
            let label =
                lower[..i + 1 - 64].trim_end_matches([' ', '\t', '=', ':', '：', '\'', '"', '`']);
            if !label.ends_with("sha256") && !label.ends_with("sha-256") {
                return true;
            }
        }
    }
    false
}

/// 识别已知密钥格式或带具体凭据值的输入，不以普通数字串、课程代码或敏感术语本身为依据。
#[must_use]
pub fn sensitive_input(input: &str) -> bool {
    let lower = input.to_ascii_lowercase();
    if contains_recovery_code(&lower)
        || lower.match_indices("sk-").any(|(i, prefix)| {
            !lower[..i].ends_with(|c: char| c.is_ascii_alphanumeric() || c == '_')
                && lower.as_bytes()[i + prefix.len()..]
                    .get(..16)
                    .is_some_and(|token| {
                        token
                            .iter()
                            .all(|b| b.is_ascii_alphanumeric() || b"-_".contains(b))
                    })
        })
        || redact::find(input).any(|hit| {
            hit.kind != redact::Kind::Assigned
                || !reference(input[hit.range.start..].lines().next().unwrap_or_default())
        })
    {
        return true;
    }
    if lower.match_indices("bearer ").any(|(i, prefix)| {
        let token = lower[i + prefix.len()..]
            .split_whitespace()
            .next()
            .unwrap_or_default();
        token.len() >= 8
            && !reference(token)
            && token
                .bytes()
                .take(8)
                .all(|b| b.is_ascii_alphanumeric() || b"-_./+".contains(&b))
    }) {
        return true;
    }
    [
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
    ]
    .iter()
    .any(|&name| {
        lower.match_indices(name).any(|(i, _)| {
            let embedded = name.is_ascii()
                && input[..i].ends_with(|c: char| c.is_ascii_alphanumeric() || c == '_');
            !embedded && assigned(&input[i + name.len()..], name)
        })
    })
}

pub(super) fn history_text(input: &str) -> Cow<'_, str> {
    if !sensitive_input(input) {
        return Cow::Borrowed(input);
    }
    let masked = redact::text(input);
    if sensitive_input(&masked) {
        Cow::Borrowed("（已隐藏含凭据的内容）")
    } else {
        masked
    }
}
