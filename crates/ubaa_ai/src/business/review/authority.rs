//! 两次独立提取本轮请求的语义和限制。只有宿主实际执行的参数才能承接硬条件。
use crate::records::{evidence_offset, unquoted};
use schemars::JsonSchema;
use serde::{Deserialize, Serialize};
use std::ops::Range;

#[derive(Clone, Copy, Deserialize, Serialize, JsonSchema, PartialEq, Eq)]
#[serde(rename_all = "snake_case")]
enum Force {
    /// 本人要求助手现在执行。
    Command,
    /// 本人以问句直接请助手办事，不是询问能否办理或结果。
    Request,
    /// 只回答本机追问的选择范围，没有新动作。
    Selection,
    Negated,
    Consultation,
    Uncertain,
}

/// 本次办理实际采用的参数。其他限制必须列为 unsupported，不能近似替换。
#[derive(Clone, Copy, Deserialize, Serialize, JsonSchema, PartialEq, Eq)]
#[serde(rename_all = "snake_case")]
pub(crate) enum Parameter {
    /// 只排除本人已有日程冲突，不能表示排除某天、时段或课程属性。
    CalendarConflicts,
    Day,
    Period,
    /// evidence 保留完整排除原文，plan.exclude 按顺序只填被排除的目标值。
    Exclude,
    Subjects,
    IgnoreHabit,
    Window,
    /// 只改选中的一项，保持其他事项不变。
    Position,
    Unsupported,
}

#[derive(Clone, Deserialize, Serialize, JsonSchema, PartialEq, Eq)]
#[serde(deny_unknown_fields)]
struct Limit {
    parameter: Parameter,
    /// 逐字摘出本人限制的完整原文，包含否定和限制对象。不能截掉限定词。
    evidence: String,
}

#[derive(Clone, Deserialize, Serialize, JsonSchema, PartialEq, Eq)]
#[serde(deny_unknown_fields)]
pub struct Reading {
    force: Force,
    /// 逐项标明附加限制和排除条件。已填入明确日期、数量、名称等实参的正向条件不用重复。无法执行的标为 unsupported，无附加限制填空数组。
    limits: Vec<Limit>,
}

pub(crate) fn span(prompt: &str, raw: &str) -> Option<Range<usize>> {
    let raw = raw.trim();
    if raw.is_empty() || unquoted(raw).count() != raw.chars().count() {
        return None;
    }
    let at = evidence_offset(prompt, raw)?;
    Some(at..at + raw.len())
}

const END: [char; 10] = ['。', '；', ';', '，', ',', '\n', '！', '!', '？', '?'];

// 可多摘相邻分句，但不能把施事、动作前的否定或句尾的限定裁掉。
pub(crate) fn complete(prompt: &str, instruction: Option<&str>, action: Option<&str>) -> bool {
    let (Some(raw), Some(action)) = (instruction, action) else {
        return false;
    };
    let Some(verb) = span(prompt, action.trim_end_matches(END)) else {
        return false;
    };
    let raw = raw.trim().trim_end_matches(END);
    prompt.match_indices(raw).any(|(start, _)| {
        let end = start + raw.len();
        start <= verb.start
            && end >= verb.end
            && (start == 0 || prompt[..start].trim_end().ends_with(END))
            && (end == prompt.len() || prompt[end..].trim_start().starts_with(END))
    })
}

impl Reading {
    /// 只比较两轮语义，不授予执行权。调用方仍须分别核实本人原话和实际参数。
    pub(crate) fn agrees(&self, other: &Self) -> bool {
        self.limits == other.limits
            && (self.force == other.force
                || matches!(
                    (self.force, other.force),
                    (Force::Command, Force::Request) | (Force::Request, Force::Command)
                ))
    }

    /// 普通日程字段比对时允许冗余的正向分类，不提供任何操作证据。
    pub(crate) fn redundant(&self, prompt: &str) -> bool {
        self.limits.is_empty()
            && (self.force == Force::Request
                || self.force == Force::Command && !prompt.trim_end().ends_with(['？', '?', '吗']))
            && !unquoted(prompt).any(|(_, c)| matches!(c, '不' | '别' | '勿' | '莫' | '只' | '仅'))
    }

    // 只检查否定是否被从动作或限制中截掉。限制必须各自回到本轮原话和已核实的实参。
    pub(crate) fn matches(
        &self,
        prompt: &str,
        action: Option<&str>,
        receipt: bool,
        mut bound: impl FnMut(Parameter, &str) -> bool,
    ) -> bool {
        match self.force {
            Force::Command
                if action.is_some() && !prompt.trim_end().ends_with(['？', '?', '吗']) => {}
            Force::Request if action.is_some() => {}
            Force::Selection
                if action.is_none() && !prompt.trim_end().ends_with(['？', '?', '吗']) => {}
            Force::Command
            | Force::Request
            | Force::Selection
            | Force::Negated
            | Force::Consultation
            | Force::Uncertain => return false,
        }
        // “别评体育课，其他全部评”中，只有排除分句外的“评”能证明办理动作。
        let verb = action.and_then(|a| {
            let mut verb = span(prompt, a)?;
            for limit in self
                .limits
                .iter()
                .filter(|l| l.parameter == Parameter::Exclude)
            {
                let range = span(prompt, &limit.evidence)?;
                if range.contains(&verb.start) {
                    let next = span(&prompt[range.end..], a)?;
                    verb = range.end + next.start..range.end + next.end;
                }
            }
            Some(verb)
        });
        if action.is_some() && verb.is_none() {
            return false;
        }
        let mut covered = Vec::new();
        for limit in &self.limits {
            let Some(r) = span(prompt, &limit.evidence) else {
                return false;
            };
            if verb.as_ref().is_some_and(|v| {
                let overlap = r.start < v.end && v.start < r.end;
                let cut = r.end <= v.start
                    && prompt[r.end..v.start].trim().is_empty()
                    && limit.parameter != Parameter::Subjects
                    && prompt[r.clone()].contains(['不', '别', '勿', '莫']);
                overlap || cut
            }) || limit.parameter == Parameter::Unsupported
                || !bound(limit.parameter, &prompt[r.clone()])
            {
                return false;
            }
            // 只允许真实排除条件承接否定，不能将拒绝执行标成任意日期或筛选值。
            let evidence = &prompt[r.clone()];
            if evidence.contains(['别', '勿', '莫'])
                && !matches!(
                    limit.parameter,
                    Parameter::Position | Parameter::Subjects | Parameter::Exclude
                )
                || evidence.contains('不')
                    && matches!(
                        limit.parameter,
                        Parameter::Day | Parameter::Period | Parameter::Window
                    )
                || evidence.contains(['只', '仅'])
                    && matches!(
                        limit.parameter,
                        Parameter::IgnoreHabit | Parameter::CalendarConflicts
                    )
            {
                return false;
            }
            covered.push(r);
        }
        unquoted(prompt).all(|(at, c)| {
            !(matches!(c, '不' | '别' | '勿' | '莫') || !receipt && matches!(c, '只' | '仅'))
                || covered.iter().any(|r| r.contains(&at))
        })
    }
}

// 快捷办理没有普通聊天提议。它只能使用本轮独立核对的动作与本人原话。
pub(crate) fn direct(prompt: &str, action: &str) -> bool {
    span(prompt, action).is_some()
        && !prompt.trim_end().ends_with(['？', '?', '吗'])
        && !unquoted(prompt).any(|(_, c)| matches!(c, '不' | '别' | '勿' | '莫' | '只' | '仅'))
}

const NON_ACTION: &str = "请帮替我给为就只仅的是指要说第这那项条个";

// 只用于博雅委托。剥离句首非动作字和从已核实目标开始的宾语，数量本身不能充当动作。
pub(super) fn choice_core<'a>(excerpt: &'a str, terms: &[String]) -> Option<&'a str> {
    let excerpt = excerpt.trim_end_matches(END);
    if excerpt.contains(END) {
        return None;
    }
    let end = terms
        .iter()
        .filter_map(|t| excerpt.find(t.trim()))
        .min()
        .unwrap_or(excerpt.len());
    let core = excerpt[..end]
        .trim_start_matches(|c: char| c.is_whitespace() || NON_ACTION.contains(c))
        .trim_end();
    (!core.is_empty() && !core.starts_with(super::numeral)).then_some(core)
}

pub(crate) fn same_phrase(prompt: &str, first: Option<&str>, second: Option<&str>) -> bool {
    let excerpt = |s: Option<&str>| span(prompt, s?);
    let (Some(a), Some(b)) = (excerpt(first), excerpt(second)) else {
        return false;
    };
    let (short, long) = if a.len() <= b.len() { (a, b) } else { (b, a) };
    let raw = &prompt[short.clone()];
    long.start <= short.start
        && short.end <= long.end
        && raw.chars().filter(|c| c.is_alphabetic()).nth(1).is_some()
        && raw
            .chars()
            .any(|c| c.is_alphabetic() && !super::numeral(c) && !NON_ACTION.contains(c))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn repetition_is_not_negation_and_a_character_is_not_an_order() {
        let text = "把数学和英语分别安排在周四和周五";
        let request = serde_json::from_value(serde_json::json!({"from":"2026-12-17","to":"2026-12-19","start_minute":480,"end_minute":1320,"minutes":60,"sessions":2,"preference":"earlier","before_next_exam":false,"subjects":["数学","英语"]})).unwrap();
        let reading:Reading=serde_json::from_value(serde_json::json!({"force":"command","limits":[{"parameter":"subjects","evidence":"分别"}]})).unwrap();
        let actual: crate::study::StudyRequest = request;
        assert!(
            same_phrase(text, Some("分别安排"), Some("安排"))
                && actual.supports(&reading, text, "安排")
        );
        assert!(!actual.supports(&reading, text, "分别"));
        assert!(!direct("有不冲突的博雅课", "冲突"));
        for (prompt, a, b) in [
            ("别安排在周四和周五", "安排", "安排"),
            ("图论是备选项之一", "备选", "选项"),
            ("图论是选项之一", "选", "选"),
            ("图论能选。", "选。", "选。"),
            ("这部分别安排", "安排", "安排"),
            ("帮我", "帮我", "帮我"),
            ("就第二项", "二", "二"),
            ("我指的是第二项", "第二", "第二"),
            ("我指的是第二项", "我指的是", "我指的是"),
            ("请安排两次复习，别安排在周五", "安排", "安排"),
        ] {
            assert!(
                !(same_phrase(prompt, Some(a), Some(b)) && direct(prompt, b)),
                "{prompt}"
            );
        }
    }
}
