//! 只从同一会话实际写入并完整回读的一批收据中选择目标。这里不按聊天历史查找事项。
use super::{Action, Clarify, Kind, Missing, Proposal, Source, ToolError};
use crate::business::review::personal_evidence;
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
    /// 仅 position 填写。按实际回执的展示顺序从 1 开始，不是事项 ID。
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
    const DIGITS: &str = "一二三四五六七八九";
    let digit = |value: &str| {
        DIGITS
            .chars()
            .position(|c| value.starts_with(c) && value.len() == c.len_utf8())
            .map(|i| i + 1)
    };
    let (_, suffix) = evidence.split_once('第')?;
    let value = suffix
        .trim_start()
        .split(|c: char| !c.is_ascii_digit() && !DIGITS.contains(c) && c != '十')
        .next()?;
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

impl Proposal {
    fn choice(&self, text: &str, count: usize) -> Result<Choice, ToolError> {
        if matches!(self.missing, Some(Missing::Target | Missing::Selection)) {
            return Ok(Choice::Unresolved);
        }
        let Some(s) = &self.selection else {
            return Ok(if self.batch && !excludes_whole(text) {
                Choice::Whole
            } else {
                Choice::Unresolved
            });
        };
        if !personal_evidence(text, &s.evidence) {
            return Err(Clarify);
        }
        match (s.range, s.number) {
            (Range::Whole, None) if !excludes_whole(text) => Ok(Choice::Whole),
            (Range::Position, Some(n)) if !self.batch && (1..=count).contains(&n) => {
                let position = ordinal(&s.evidence).or_else(|| text.trim().parse().ok());
                match position {
                    Some(value) if value == n && text.matches('第').count() <= 1 => {
                        Ok(Choice::Position(n - 1))
                    }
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
        } else if personal_evidence(text, "待办") {
            Some(Kind::Task)
        } else if personal_evidence(text, "日程") || personal_evidence(text, "事件") {
            Some(Kind::Event)
        } else {
            prior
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
        ask: bool,
    ) -> Result<(), ToolError> {
        if self.source == Source::PreviousNotice || verified.source == Source::PreviousNotice {
            return Err(Clarify);
        }
        if let Some(prior) = pending {
            if prior.missing == Some(Missing::Selection) {
                if count < 2 {
                    return Err(Clarify);
                }
                self.bind_selection(prior)?;
                verified.bind_selection(prior)?;
            }
            return Ok(());
        }
        // 本轮引用已完成的事项，不代表在补答。单独的范围引文不能代替本人要求的动作。
        let mut scoped = false;
        for selection in [&self.selection, &verified.selection].into_iter().flatten() {
            let without_scope = text.replacen(selection.evidence.trim(), "", 1);
            if !without_scope.chars().any(char::is_alphanumeric) {
                return Err(Clarify);
            }
            scoped = true;
        }
        // 缺少待补动作且只有批量标记，没有范围原话时，不能把补答当成整批新指令。
        // 两次判断的范围不一致时仍可追问，此时不会执行任何写入。
        if !ask
            && (self.batch || verified.batch)
            && !scoped
            && (self.source == Source::Continuation || verified.source == Source::Continuation)
        {
            return Err(Clarify);
        }
        self.source = Source::Current;
        verified.source = Source::Current;
        Ok(())
    }

    /// 先解释两个独立判断的选择范围，再由 `checked_against` 核对操作及全部写入参数。
    /// 默认 batch=false 不能否决明确的整批引文，也不能单独授权整批。
    pub(in crate::agenda_tools) fn reconcile_receipts(
        &mut self,
        verified: &mut Self,
        text: &str,
        pending: Option<&Self>,
        items: &mut Vec<Arc<AgendaItem>>,
    ) -> Result<(), ToolError> {
        if !self.recent
            || !verified.recent
            || !matches!(self.operation, Action::Move | Action::Cancel)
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
