use std::fmt;
use std::sync::LazyLock;

use regex::Regex;
use serde::de::{MapAccess, Visitor};
use serde::{Deserialize, Deserializer};
use serde_json::{Map, Value, json, value::RawValue};
use url::Url;

mod allowlist;

struct Object<'a>(Vec<(String, &'a RawValue)>);

impl<'de> Deserialize<'de> for Object<'de> {
    fn deserialize<D: Deserializer<'de>>(deserializer: D) -> Result<Self, D::Error> {
        struct ObjectVisitor;
        impl<'de> Visitor<'de> for ObjectVisitor {
            type Value = Object<'de>;

            fn expecting(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
                formatter.write_str("JSON 对象")
            }

            fn visit_map<M: MapAccess<'de>>(self, mut map: M) -> Result<Self::Value, M::Error> {
                let mut pairs = Vec::new();
                while let Some(pair) = map.next_entry()? {
                    pairs.push(pair);
                }
                Ok(Object(pairs))
            }
        }
        deserializer.deserialize_map(ObjectVisitor)
    }
}

pub(super) fn project(text: &str, target: Option<&Url>) -> Option<Value> {
    let raw = serde_json::from_str::<&RawValue>(text).ok()?;
    Projection {
        family: target.map_or(allowlist::Family::Unknown, allowlist::family),
    }
    .value(raw, &mut Vec::new())
}

struct Projection {
    family: allowlist::Family,
}

impl Projection {
    fn value<'a>(&self, raw: &'a RawValue, path: &mut Vec<Option<&'a str>>) -> Option<Value> {
        if path.len() >= 128 {
            return None;
        }
        match raw.get().as_bytes().first()? {
            b'{' => self.object(raw, path),
            b'[' => {
                let rows: Vec<&RawValue> = serde_json::from_str(raw.get()).ok()?;
                path.push(None);
                let entries = rows
                    .into_iter()
                    .map(|row| self.value(row, path))
                    .collect::<Option<Vec<_>>>();
                path.pop();
                entries.map(Value::Array)
            }
            _ => self.scalar(raw, path),
        }
    }

    fn object(&self, raw: &RawValue, path: &[Option<&str>]) -> Option<Value> {
        let Object(pairs) = serde_json::from_str(raw.get()).ok()?;
        let mut output = Map::new();
        let mut hidden = 0;
        for (key, value) in pairs {
            // 子值只借用当前键，序号根据源对象的顺序分配。
            let mut child_path = path.to_vec();
            child_path.push(Some(&key));
            let safe = self.value(value, &mut child_path)?;
            let mut key = if safe_key(&key) {
                key
            } else {
                numbered_key(&mut hidden)
            };
            if output.contains_key(&key) {
                key = numbered_key(&mut hidden);
            }
            output.insert(key, safe);
        }
        Some(Value::Object(output))
    }

    fn scalar(&self, raw: &RawValue, path: &[Option<&str>]) -> Option<Value> {
        let value: Value = serde_json::from_str(raw.get()).ok()?;
        if allowlist::allows(self.family, path, &value) {
            return Some(value);
        }
        Some(match value {
            Value::Null => Value::Null,
            Value::String(text) if text.is_empty() => Value::String(text),
            Value::String(text) => {
                if self.family == allowlist::Family::Slides
                    && path == [Some("list"), None, Some("content")]
                    && text.trim_start().starts_with(['{', '['])
                    && let Some(projected) = project(&text, None)
                {
                    return Some(json!(projected.to_string()));
                }
                json!(format!(
                    "[已隐藏:字符串:{}:{}]",
                    bucket(text.chars().count()),
                    string_kind(&text)
                ))
            }
            Value::Number(_) => json!(format!("[已隐藏:数字:{}]", bucket(raw.get().len()))),
            Value::Bool(_) => json!("[已隐藏:布尔]"),
            _ => return None,
        })
    }
}

fn safe_key(key: &str) -> bool {
    !key.is_empty()
        && key.len() <= 40
        && key
            .bytes()
            .all(|byte| byte.is_ascii_alphabetic() || byte == b'_')
}

fn numbered_key(hidden: &mut usize) -> String {
    *hidden += 1;
    format!("#k{hidden}")
}

const fn bucket(length: usize) -> &'static str {
    match length {
        0..=4 => "1-4",
        5..=16 => "5-16",
        17..=64 => "17-64",
        _ => "65+",
    }
}

fn string_kind(text: &str) -> &'static str {
    static DATE_TIME: LazyLock<Regex> = LazyLock::new(|| {
        Regex::new(r"^(?:[0-9]{4}[-/][0-9]{1,2}[-/][0-9]{1,2}(?:[ T][0-9]{1,2}:[0-9]{2}(?::[0-9]{2}(?:\.[0-9]+)?)?(?:Z|[+-][0-9]{2}:?[0-9]{2})?)?|[0-9]{1,2}:[0-9]{2}(?::[0-9]{2})?)$")
            .expect("固定的日期或时间样式")
    });
    static HAN: LazyLock<Regex> = LazyLock::new(|| Regex::new(r"\p{Han}").expect("固定的汉字类别"));
    if text.bytes().all(|byte| byte.is_ascii_digit()) {
        "纯数字"
    } else if DATE_TIME.is_match(text) {
        "日期或时间"
    } else if Url::parse(text.trim()).is_ok_and(|url| url.has_host()) {
        "网址"
    } else if HAN.is_match(text) {
        "含中文"
    } else {
        "其他"
    }
}
