use std::borrow::Cow;
use std::fmt;
use std::sync::LazyLock;

use regex::Regex;
use serde::de::{DeserializeSeed, MapAccess, SeqAccess, Visitor};
use serde::Deserializer;
use serde_json::{Map, Value, json};
use url::Url;

mod allowlist;

pub(super) fn project(text: &str, target: Option<&Url>) -> Option<Value> {
    let family = target.map_or(allowlist::Family::Unknown, allowlist::family);
    let mut path = Vec::new();
    let mut deserializer = serde_json::Deserializer::from_str(text);
    let seed = NodeSeed {
        family,
        path: &mut path,
    };
    let value = seed.deserialize(&mut deserializer).ok()?;
    deserializer.end().ok()?;
    Some(value)
}

struct NodeSeed<'p, 'de> {
    family: allowlist::Family,
    path: &'p mut Vec<Option<Cow<'de, str>>>,
}

impl<'p, 'de> NodeSeed<'p, 'de> {
    fn allows(&self, value: &Value) -> bool {
        if self.path.len() > 4 {
            return false;
        }
        let mut refs: [Option<&str>; 4] = [None, None, None, None];
        for (slot, entry) in refs.iter_mut().zip(self.path.iter()) {
            *slot = entry.as_deref();
        }
        allowlist::allows(self.family, &refs[..self.path.len()], value)
    }

    fn is_slide_content(&self) -> bool {
        self.family == allowlist::Family::Slides
            && self.path.len() == 3
            && self.path[0].as_deref() == Some("list")
            && self.path[1].is_none()
            && self.path[2].as_deref() == Some("content")
    }
}

impl<'de> DeserializeSeed<'de> for NodeSeed<'_, 'de> {
    type Value = Value;

    fn deserialize<D: Deserializer<'de>>(self, deserializer: D) -> Result<Self::Value, D::Error> {
        if self.path.len() >= 128 {
            return Err(serde::de::Error::custom("JSON nesting depth exceeded"));
        }
        deserializer.deserialize_any(self)
    }
}

impl<'de> Visitor<'de> for NodeSeed<'_, 'de> {
    type Value = Value;

    fn expecting(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        formatter.write_str("JSON value")
    }

    fn visit_bool<E: serde::de::Error>(self, v: bool) -> Result<Value, E> {
        let value = Value::Bool(v);
        Ok(if self.allows(&value) {
            value
        } else {
            json!("[已隐藏:布尔]")
        })
    }

    fn visit_i64<E: serde::de::Error>(self, v: i64) -> Result<Value, E> {
        let value = json!(v);
        if self.allows(&value) {
            return Ok(value);
        }
        let mut digits = v.unsigned_abs().to_string().len();
        if v < 0 {
            digits += 1;
        }
        Ok(json!(format!("[已隐藏:数字:{}]", bucket(digits))))
    }

    fn visit_u64<E: serde::de::Error>(self, v: u64) -> Result<Value, E> {
        let value = json!(v);
        if self.allows(&value) {
            return Ok(value);
        }
        let digits = if v == 0 {
            1
        } else {
            usize::try_from(v.ilog10()).unwrap_or(0) + 1
        };
        Ok(json!(format!("[已隐藏:数字:{}]", bucket(digits))))
    }

    fn visit_f64<E: serde::de::Error>(self, v: f64) -> Result<Value, E> {
        let value = json!(v);
        if self.allows(&value) {
            return Ok(value);
        }
        Ok(json!(format!(
            "[已隐藏:数字:{}]",
            bucket(v.to_string().len())
        )))
    }

    fn visit_str<E: serde::de::Error>(self, v: &str) -> Result<Value, E> {
        let value = Value::String(v.to_owned());
        if self.allows(&value) {
            return Ok(value);
        }
        if v.is_empty() {
            return Ok(value);
        }
        if self.is_slide_content()
            && v.trim_start().starts_with(['{', '['])
            && let Some(projected) = project(v, None)
        {
            return Ok(json!(projected.to_string()));
        }
        Ok(json!(format!(
            "[已隐藏:字符串:{}:{}]",
            bucket(v.chars().count()),
            string_kind(v)
        )))
    }

    fn visit_unit<E: serde::de::Error>(self) -> Result<Value, E> {
        Ok(Value::Null)
    }

    fn visit_seq<A: SeqAccess<'de>>(self, mut seq: A) -> Result<Value, A::Error> {
        let mut entries = Vec::new();
        self.path.push(None);
        let result = (|| {
            while let Some(elem) = seq.next_element_seed(NodeSeed {
                family: self.family,
                path: self.path,
            })? {
                entries.push(elem);
            }
            Ok(Value::Array(entries))
        })();
        self.path.pop();
        result
    }

    fn visit_map<A: MapAccess<'de>>(self, mut map: A) -> Result<Value, A::Error> {
        let mut output = Map::new();
        let mut hidden = 0;
        while let Some(key) = map.next_key::<Cow<'de, str>>()? {
            let valid = safe_key(&key);
            self.path.push(Some(key));
            let safe = map.next_value_seed(NodeSeed {
                family: self.family,
                path: self.path,
            });
            let popped = self.path.pop().flatten();
            let safe = safe?;
            let Some(key) = popped else {
                unreachable!("pushed Some(key) above");
            };
            let mut out_key = if valid {
                key.into_owned()
            } else {
                numbered_key(&mut hidden)
            };
            if output.contains_key(&out_key) {
                out_key = numbered_key(&mut hidden);
            }
            output.insert(out_key, safe);
        }
        Ok(Value::Object(output))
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
    } else if text.contains("://") && Url::parse(text.trim()).is_ok_and(|url| url.has_host()) {
        "网址"
    } else if !text.is_ascii() && HAN.is_match(text) {
        "含中文"
    } else {
        "其他"
    }
}
