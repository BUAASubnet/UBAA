//! 本机对真实座位候选排序时只使用有原文依据的正向条件，不提供推荐目标或写入授权。
use super::intent::plain;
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
    pub(crate) fn valid(&self) -> bool {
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

    pub(crate) fn grounded(&self, text: &str) -> bool {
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
