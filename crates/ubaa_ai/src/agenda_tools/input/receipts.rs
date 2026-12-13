//! 只从同一会话实际写入并完整回读的一批收据中选择目标。这里不按聊天历史查找事项。
use super::{Clarify, Kind, Missing, Proposal, Source, ToolError};
use crate::business::review::{Parameter, personal_evidence, same_phrase, span};
use schemars::JsonSchema;
use serde::{Deserialize, Serialize};
use std::sync::Arc;
use ubaa_core::facade::AgendaItem;

#[derive(Clone, Copy, Deserialize, Serialize, JsonSchema, PartialEq, Eq)]
#[serde(rename_all = "snake_case")]
enum Range {
    Whole,
    Position,
}

#[derive(Clone, Deserialize, Serialize, JsonSchema, PartialEq, Eq)]
#[serde(deny_unknown_fields)]
pub(super) struct Selection {
    /// whole 指上一批实际办理的所有事项，position 指用户指定的一项。
    range: Range,
    /// 用户亲自指明范围或序号的连续原话，不能取自材料或历史。
    evidence: String,
    /// 仅 position 填写。始终填从 1 开始的正向展示序号，倒数按实际回执总数换算。
    number: Option<usize>,
}

#[derive(PartialEq, Eq)]
enum Choice {
    Whole,
    Position(usize),
    Unresolved,
}

// 只核对回执序号，不从用户原话推断操作。数量“一项”没有指明第一项。
fn ordinal(evidence: &str) -> Option<usize> {
    let (_, suffix) = evidence.split_once('第')?;
    let value = suffix
        .trim_start()
        .split(|c| !crate::business::review::numeral(c))
        .next()?;
    quantity(value)
}

// 摘录可能从“第”才开始。方向以本人原话为准，两个模型都须给出同一个正向展示序号。
fn display_position(text: &str, evidence: &str, count: usize) -> Result<Option<usize>, ToolError> {
    let Some((prefix, _)) = text.split_once('第') else {
        return Ok(text.trim().parse().ok());
    };
    let n = ordinal(text).ok_or(Clarify)?;
    if text.matches('第').count() != 1 || ordinal(evidence) != Some(n) || !(1..=count).contains(&n)
    {
        return Err(Clarify);
    }
    let lead: String = prefix.chars().filter(|c| !c.is_whitespace()).collect();
    if lead.ends_with("倒数") {
        Ok(Some(count - n + 1))
    } else if lead.contains("倒数") {
        Err(Clarify)
    } else {
        Ok(Some(n))
    }
}

fn quantity(value: &str) -> Option<usize> {
    const DIGITS: &str = "一二三四五六七八九";
    if value == "两" {
        return Some(2);
    }
    let digit = |value: &str| {
        DIGITS
            .chars()
            .position(|c| value.starts_with(c) && value.len() == c.len_utf8())
            .map(|i| i + 1)
    };
    if let Some((tens, units)) = value.split_once('十') {
        let high = if tens.is_empty() { 1 } else { digit(tens)? };
        let low = if units.is_empty() { 0 } else { digit(units)? };
        return Some(10 * high + low);
    }
    value.parse().ok().or_else(|| digit(value))
}

// 单数限定和序号只用于否决整批，不能据此选择某一项。“一个小时”等时长不指事项。
fn excludes_whole(text: &str) -> bool {
    ordinal(text).is_some()
        || text
            .match_indices(['一', '1', '这', '那', '某'])
            .any(|(at, word)| {
                let tail = &text[at + word.len()..];
                tail.starts_with(['条', '项', '件'])
                    || tail.strip_prefix('个').is_some_and(|unit| {
                        unit.chars().next().is_none_or(|c| !c.is_alphanumeric())
                            || ["事项", "待办", "日程", "时段"]
                                .iter()
                                .any(|noun| unit.starts_with(noun))
                    })
            })
}

// 范围语义由两轮独立提取。这里只否决截取的数量、与收据总数不同的数量、序号和时长。
fn consistent_count(text: &str, raw: &str, count: usize) -> bool {
    let Some(at) = span(text, raw) else {
        return false;
    };
    let raw = &text[at.clone()];
    if text[..at.start].ends_with(crate::business::review::numeral) || ordinal(text).is_some() {
        return false;
    }
    let tail = &text[at.end..];
    if tail.starts_with("小时") || Kind::stated(raw).is_some() && raw.chars().count() == 2 {
        return false;
    }
    let amount = raw
        .split(|c| !crate::business::review::numeral(c))
        .find(|n| !n.is_empty());
    amount.is_none_or(|n| quantity(n) == Some(count))
}

impl Kind {
    pub(in crate::agenda_tools) fn stated(text: &str) -> Option<Self> {
        if personal_evidence(text, "待办") {
            Some(Self::Task)
        } else if personal_evidence(text, "日程") || personal_evidence(text, "事件") {
            Some(Self::Event)
        } else {
            None
        }
    }
}

impl Proposal {
    fn choice(&self, text: &str, count: usize) -> Result<Choice, ToolError> {
        if matches!(self.missing, Some(Missing::Target | Missing::Selection)) {
            return Ok(Choice::Unresolved);
        }
        let Some(s) = &self.selection else {
            return Ok(Choice::Unresolved);
        };
        if span(text, &s.evidence).is_none() {
            return Err(Clarify);
        }
        match (s.range, s.number) {
            (Range::Whole, None)
                if !excludes_whole(text) && consistent_count(text, &s.evidence, count) =>
            {
                Ok(Choice::Whole)
            }
            (Range::Position, Some(n)) if !self.batch && (1..=count).contains(&n) => {
                match display_position(text, &s.evidence, count)? {
                    Some(value) if value == n => Ok(Choice::Position(n - 1)),
                    Some(_) => Err(Clarify),
                    None => Ok(Choice::Unresolved),
                }
            }
            (Range::Whole, None) => Ok(Choice::Unresolved),
            _ => Err(Clarify),
        }
    }

    // kind 是创建参数。指代已写入的事项时，只有用户说出的类别才是选择条件。
    // 不能用模型补写的类别把已排好的时间段改成截止待办，反之亦然。
    fn receipt_kind(&mut self, text: &str, pending: Option<&Self>) -> Result<(), ToolError> {
        let prior = pending
            .filter(|_| self.source == Source::Continuation)
            .and_then(|p| p.kind);
        let kind = if let Some(evidence) = &self.kind_evidence {
            if !personal_evidence(text, evidence) {
                return Err(Clarify);
            }
            Some(self.kind.ok_or(Clarify)?)
        } else {
            Kind::stated(text).or(prior)
        };
        if prior.is_some() && kind != prior {
            return Err(Clarify);
        }
        self.kind = kind;
        self.kind_evidence = None;
        Ok(())
    }

    // 只承认规划器实际写入的“活动 · 课程名”结构。不能用标题包含关系选中其它日程。
    fn normalize_activity(&mut self, text: &str, items: &[Arc<AgendaItem>]) {
        if let Some(label) = self.title.as_deref()
            && personal_evidence(text, label)
            && items.iter().all(|item| {
                let c = &item.content;
                c.course_name
                    .as_deref()
                    .is_some_and(|name| c.title == format!("{label} · {name}"))
            })
        {
            self.title = None;
        }
    }

    // 只有本机追问能够保留一批收据和它们的原操作。补答不能借 current 绕开原条件。
    fn bind_selection(&mut self, prior: &Self) -> Result<(), ToolError> {
        if !prior.recent
            || self.operation != prior.operation
            || self.scope.is_some()
            || self.repeat.is_some()
            || !matches!(
                self.missing,
                None | Some(Missing::Selection | Missing::Target)
            )
            || !self.same_edits(prior)
        {
            return Err(Clarify);
        }
        self.source = Source::Continuation;
        Ok(())
    }

    fn bind_receipt_source(
        &mut self,
        verified: &mut Self,
        text: &str,
        pending: Option<&Self>,
        count: usize,
        asking: bool,
    ) -> Result<(), ToolError> {
        if self.source == Source::PreviousNotice || verified.source == Source::PreviousNotice {
            return Err(Clarify);
        }
        let choosing = pending.is_some_and(|p| p.missing == Some(Missing::Selection));
        let reading = self.reading.as_deref().ok_or(Clarify)?;
        if !reading.agrees(verified.reading.as_deref().ok_or(Clarify)?) {
            return Err(Clarify);
        }
        for p in [&*self, &*verified] {
            let action = if choosing {
                None
            } else {
                p.directive.as_deref()
            };
            let position = p.selection.as_ref().filter(|s| s.range == Range::Position);
            if choosing && let Some(s) = p.selection.as_ref().filter(|s| s.range == Range::Whole) {
                let at = span(text, &s.evidence).ok_or(Clarify)?;
                // 仅答范围时不把夹在其他对象内部的一段修饰语当作完整选择。
                if text.contains(['只', '仅'])
                    || (text[..at.start].ends_with(char::is_alphanumeric)
                        && text[at.end..].starts_with(char::is_alphanumeric)
                        && !text
                            .split(|c| !crate::business::review::numeral(c))
                            .any(|n| quantity(n) == Some(count)))
                {
                    return Err(Clarify);
                }
            }
            if !p
                .reading
                .as_deref()
                .ok_or(Clarify)?
                .matches(text, action, true, |param, raw| {
                    param == Parameter::Position
                        && position.is_some()
                        && action.is_none_or(|verb| !raw.contains(verb))
                        && ordinal(raw).is_none()
                })
            {
                return Err(Clarify);
            }
        }
        if let Some(prior) = pending.filter(|_| choosing) {
            if count < 2 {
                return Err(Clarify);
            }
            self.bind_selection(prior)?;
            verified.bind_selection(prior)?;
            return Ok(());
        }
        if !same_phrase(
            text,
            self.directive.as_deref(),
            verified.directive.as_deref(),
        ) {
            return Err(Clarify);
        }
        // 原话可以覆盖整个指令，但仅在追问范围且另一侧独立摘出了动作时接受。
        let full = text.trim_matches(|c: char| !c.is_alphanumeric());
        let mut has_excerpt = false;
        for p in [&*self, &*verified] {
            let verb = p.directive.as_deref().ok_or(Clarify)?.trim();
            let whole = verb.trim_matches(|c: char| !c.is_alphanumeric()) == full;
            has_excerpt |= !whole;
            if ordinal(verb).is_some()
                || (!asking && whole)
                || p.selection
                    .as_ref()
                    .is_some_and(|s| !text.replacen(s.evidence.trim(), "", 1).contains(verb))
            {
                return Err(Clarify);
            }
        }
        if !has_excerpt {
            return Err(Clarify);
        }
        if let Some(prior) = pending
            && self.source == Source::Continuation
            && verified.source == Source::Continuation
            && prior.recent
            && prior.operation == self.operation
        {
            return Ok(());
        }
        self.source = Source::Current;
        verified.source = Source::Current;
        Ok(())
    }

    /// 先解释两个独立判断的选择范围，再由 `checked_against` 核对操作及全部写入参数。
    /// 整批只来自两次独立核实的范围，模型提交的 batch 不是授权依据。
    pub(in crate::agenda_tools) fn reconcile_receipts(
        &mut self,
        verified: &mut Self,
        text: &str,
        pending: Option<&Self>,
        items: &mut Vec<Arc<AgendaItem>>,
    ) -> Result<(), ToolError> {
        if !self.recent
            || !verified.recent
            || !self.operation.receipt_action()
            || self.operation != verified.operation
        {
            if self.selection.is_some() || verified.selection.is_some() {
                return Err(Clarify);
            }
            return Ok(());
        }
        if items.is_empty() {
            return Err(Clarify);
        }
        let count = items.len();
        let first = self.choice(text, count)?;
        let second = verified.choice(text, count)?;
        let mut ask = false;
        let batch = if count == 1 {
            // 仅一项时也须核实本人给出的正向或倒数序号。
            if (ordinal(text).is_some() || text.contains("倒数"))
                && (first != Choice::Position(0) || second != Choice::Position(0))
            {
                return Err(Clarify);
            }
            false
        } else if first != second || first == Choice::Unresolved {
            ask = true;
            false
        } else if let Choice::Position(i) = first {
            let selected = Arc::clone(&items[i]);
            items.clear();
            items.push(selected);
            false
        } else {
            true
        };
        self.bind_receipt_source(verified, text, pending, count, ask)?;
        for p in [self, verified] {
            p.receipt_kind(text, pending)?;
            p.normalize_activity(text, items);
            p.directive = None;
            p.reading = None;
            p.selection = None;
            p.batch = batch;
            if ask {
                if !matches!(p.missing, None | Some(Missing::Target | Missing::Selection))
                    || p.scope.is_some()
                    || p.title.is_some()
                {
                    return Err(Clarify);
                }
                p.missing = Some(Missing::Selection);
            }
        }
        Ok(())
    }
}
