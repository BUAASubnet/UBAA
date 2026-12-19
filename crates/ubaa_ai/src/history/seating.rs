//! 本机对真实座位候选排序时只使用有原文依据的正向条件，不提供推荐目标或写入授权。

use schemars::JsonSchema;
use serde::{Deserialize, Serialize};

#[derive(Clone, Default, Deserialize, Serialize, JsonSchema, PartialEq, Eq)]
#[serde(default, deny_unknown_fields)]
pub struct SeatPreference {
    /// 馆名。
    pub library: Option<String>,
    /// 楼层名。
    pub floor: Option<String>,
    /// 分区名。
    pub area: Option<String>,
    /// 具体座位名称或位置特征。
    pub name: Option<String>,
    /// 完整座位编号，保留前导零。
    pub seat: Option<String>,
}

impl SeatPreference {
    pub(super) fn valid(&self) -> bool {
        let fields = [
            &self.library,
            &self.floor,
            &self.area,
            &self.name,
            &self.seat,
        ];
        fields.iter().any(|v| v.is_some())
            && fields.into_iter().flatten().all(|v| {
                !v.trim().is_empty() && v.trim() == v && v.chars().count() <= 40 && plain(v)
            })
    }

    pub(super) fn grounded(&self, text: &str) -> bool {
        if !self.valid() || text.contains(['不', '别', '避', '勿']) {
            return false;
        }
        [
            &self.library,
            &self.floor,
            &self.area,
            &self.name,
            &self.seat,
        ]
        .into_iter()
        .flatten()
        .all(|v| {
            // 提取数字时不能把 120 号的前两位当成 12 号。
            let digit = |c: char| c.is_ascii_digit();
            text.match_indices(v.as_str()).any(|(i, _)| {
                !(v.starts_with(digit) && text[..i].ends_with(digit)
                    || v.ends_with(digit) && text[i + v.len()..].starts_with(digit))
            })
        })
    }
}

// 允许陈述中的时刻，不把通知或键值对的分隔符当作用户本人的口述。
fn only_clock_colons(text: &str) -> bool {
    let boundary = |c: char| !c.is_ascii_digit();
    text.match_indices([':', '：']).all(|(at, colon)| {
        let hour = text[..at].rsplit(boundary).next().unwrap_or_default();
        let minute = text[at + colon.len()..]
            .split(boundary)
            .next()
            .unwrap_or_default();
        minute.len() == 2
            && hour.len() <= 2
            && hour.parse::<u8>().is_ok_and(|h| h < 24)
            && minute.parse::<u8>().is_ok_and(|m| m < 60)
    })
}

// 工具只处理短的自然语言内容。凭据、结构化键值和不透明标识都不作记忆正文。
fn plain(text: &str) -> bool {
    let lower = text.to_ascii_lowercase();
    !text.is_empty()
        && text.chars().count() <= 160
        && !text.contains(['=', '{', '}', '\n', '\r'])
        && only_clock_colons(text)
        && ![
            "密码",
            "密钥",
            "口令",
            "验证码",
            "令牌",
            "cookie",
            "password",
            "token",
            "bearer",
            "api_key",
            "api-key",
            "api key",
            "apikey",
            "sk-",
        ]
        .iter()
        .any(|word| lower.contains(word))
        && !text
            .split(|c: char| !c.is_ascii_alphanumeric() && c != '-' && c != '_')
            .any(|word| word.len() >= 24)
}
