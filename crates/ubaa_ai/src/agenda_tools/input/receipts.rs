//! 只从同一会话实际写入并完整回读的一批收据中选择目标。这里不按聊天历史查找事项。
use super::{Action, Clarify, Kind, Missing, Proposal, Source, ToolError};
use crate::business::review::{Parameter, numeral, personal_evidence, same_phrase, span};
use chrono::{Datelike, NaiveDate};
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
pub(in crate::agenda_tools) struct Selection {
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
    let value = suffix.trim_start().split(|c| !numeral(c)).next()?;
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

pub(super) fn quantity(value: &str) -> Option<usize> {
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

// 数字后的“个”默认计数，只有明确的时长单位才排除。指示词后的“个”仍需核实指向的名词。
fn item_unit(tail: &str, counted: bool) -> bool {
    let tail = tail.trim_start();
    tail.starts_with(['条', '项', '件'])
        || tail.strip_prefix('个').is_some_and(|unit| {
            let unit = unit.trim_start();
            if counted {
                let duration = unit.strip_prefix('半').unwrap_or(unit).trim_start();
                return !["小时", "钟头", "分钟", "星期", "礼拜", "月", "工作日"]
                    .iter()
                    .any(|name| duration.starts_with(name));
            }
            unit.chars().next().is_none_or(|c| !c.is_alphanumeric())
                || ["事项", "待办", "日程", "时段"]
                    .iter()
                    .any(|noun| unit.starts_with(noun))
        })
}

// 即使两次核对均未摘录范围，也不能用唯一收据覆盖本人明示的事项数量。
fn count_conflicts(text: &str, count: usize) -> bool {
    crate::records::unquoted(text).any(|(at, c)| {
        if !numeral(c) || text[..at].ends_with(numeral) {
            return false;
        }
        let raw = &text[at..];
        let tail = raw.trim_start_matches(numeral);
        item_unit(tail, true) && quantity(&raw[..raw.len() - tail.len()]) != Some(count)
    })
}

// 单数限定和序号只用于否决整批，不能据此选择某一项。
fn excludes_whole(text: &str) -> bool {
    ordinal(text).is_some()
        || text
            .match_indices(['一', '1', '这', '那', '某'])
            .any(|(at, word)| item_unit(&text[at + word.len()..], word.starts_with(numeral)))
}

// 范围语义由两轮独立提取。这里只否决截取的数量、与收据总数不同的数量、序号和时长。
fn consistent_count(text: &str, raw: &str, count: usize) -> bool {
    let Some(at) = span(text, raw) else {
        return false;
    };
    let raw = &text[at.clone()];
    if text[..at.start].ends_with(numeral) || ordinal(text).is_some() {
        return false;
    }
    let tail = &text[at.end..];
    if tail.starts_with("小时") || Kind::stated(raw).is_some() && raw.chars().count() == 2 {
        return false;
    }
    let amount = raw.split(|c| !numeral(c)).find(|n| !n.is_empty());
    amount.is_none_or(|n| quantity(n) == Some(count))
}

// 本人写出的绝对日期只能落在原收据或两侧独立给出的新起止时间上。
// 不从日期推断改期、不用日期另查目标；系列的发生日期由系列编辑处理。
fn explicit_dates(text: &str, year: i32) -> impl Iterator<Item = NaiveDate> + '_ {
    crate::records::unquoted(text).filter_map(move |(at, ch)| {
        if !ch.is_ascii_digit() || text[..at].ends_with(|c: char| c.is_ascii_digit() || c == '年')
        {
            return None;
        }
        let raw = &text[at..];
        for fmt in ["%Y-%m-%d", "%Y/%m/%d", "%Y年%m月%d日", "%Y年%m月%d号"] {
            if let Ok((day, _)) = NaiveDate::parse_and_remainder(raw, fmt) {
                return Some(day);
            }
        }
        let (month, rest) = raw.split_once('月')?;
        let (day, _) = rest.split_once(['日', '号'])?;
        NaiveDate::from_ymd_opt(year, month.parse().ok()?, day.parse().ok()?)
    })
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
    fn bind_original_date(&mut self, text: &str, item: &AgendaItem) -> Result<(), ToolError> {
        if item.rrule.is_some() || !matches!(self.operation, Action::Move | Action::Cancel) {
            return Ok(());
        }
        let original = item.content.anchor().map(|t| t.datetime.date_naive());
        if let Some(raw) = self.date.take()
            && Some(raw.parse::<NaiveDate>().map_err(|_| Clarify)?) != original
        {
            return Err(Clarify);
        }
        for day in explicit_dates(text, original.map_or(0, |d| d.year())) {
            if Some(day) != original
                && ![&self.start, &self.end, &self.due].into_iter().any(|new| {
                    new.as_deref()
                        .is_some_and(|s| s.starts_with(&day.to_string()))
                })
            {
                return Err(Clarify);
            }
        }
        Ok(())
    }

    fn choice(&self, text: &str, count: usize) -> Result<Choice, ToolError> {
        if count > 1 && matches!(self.missing, Some(Missing::Target | Missing::Selection)) {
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
        // 补答只决定范围。改期量和编辑内容已在原轮双重核实；若再次给出，必须和原值一致。
        self.minutes = self.minutes.or(prior.minutes);
        if self.title.is_none() {
            self.title.clone_from(&prior.title);
        }
        for (value, original) in [
            (&mut self.start, &prior.start),
            (&mut self.end, &prior.end),
            (&mut self.due, &prior.due),
            (&mut self.new_title, &prior.new_title),
            (&mut self.new_location, &prior.new_location),
        ] {
            if value.is_none() {
                value.clone_from(original);
            }
        }
        if !prior.recent
            || self.operation != prior.operation
            || self.title != prior.title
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

    // 两侧均摘整句时，不能由指代成分补出动作。仅对已有的双侧肯定委托，
    // 核对独立于原标题的删除动作，或用户写出的改期量。单独摘出的动词不受此限制。
    fn whole_instruction(&self, text: &str, items: &[Arc<AgendaItem>]) -> bool {
        let [item] = items else { return false };
        let clause = text.replace(&item.content.title, " ");
        match self.operation {
            Action::Cancel => {
                let predicate = |root: &str| {
                    clause.split_once(root).is_some_and(|(before, after)| {
                        // 修饰原事项的已发生动作不构成当前指令。
                        !before.ends_with(['已', '的'])
                            && !after.starts_with(['了', '过', '的'])
                            && (!after.contains('的')
                                || !same_phrase(text, Some(before), Some(before)))
                    })
                };
                predicate("取消") || predicate("删") || predicate("撤")
            }
            Action::Move => self.minutes.is_some_and(|minutes| {
                let raw = clause.trim();
                let (head, unit) = if let Some(head) = raw.strip_suffix("小时") {
                    (head.trim_end().trim_end_matches('个'), 60)
                } else if let Some(head) = raw.strip_suffix("分钟") {
                    (head, 1)
                } else {
                    return false;
                };
                let head = head.trim_end();
                let action = head.trim_end_matches(numeral);
                // 收据名称或数量之后必须仍有独立的动作，不能把时长描述当作改期。
                let predicate = action
                    .trim_end()
                    .rsplit(|c: char| {
                        !c.is_alphanumeric() || matches!(c, '条' | '项' | '件' | '个' | '的')
                    })
                    .next()
                    .unwrap_or_default();
                same_phrase(text, Some(predicate), Some(predicate))
                    && Kind::stated(predicate).is_none_or(|_| predicate.chars().count() > 2)
                    && quantity(&head[action.len()..]).and_then(|n| n.checked_mul(unit))
                        == usize::try_from(minutes.unsigned_abs()).ok()
            }),
            Action::Create | Action::Complete | Action::Restore | Action::None => false,
        }
    }

    fn bind_receipt_source(
        &mut self,
        verified: &mut Self,
        text: &str,
        pending: Option<&Self>,
        items: &[Arc<AgendaItem>],
    ) -> Result<(), ToolError> {
        if self.source == Source::PreviousNotice || verified.source == Source::PreviousNotice {
            return Err(Clarify);
        }
        let count = items.len();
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
                            .split(|c| !numeral(c))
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
        // 两侧各自证明本人动作，短摘录必须完整落在长摘录内，且与本轮范围证据分开。
        let a = self.directive.as_deref().ok_or(Clarify)?.trim();
        let b = verified.directive.as_deref().ok_or(Clarify)?.trim();
        let trim = |c: char| !c.is_alphanumeric();
        let verb = if a.len() <= b.len() { a } else { b }.trim_matches(trim);
        if !same_phrase(text, Some(a), Some(b))
            || verb == text.trim_matches(trim) && !self.whole_instruction(verb, items)
            || ordinal(verb).is_some()
            || verb.chars().count() == 2 && Kind::stated(verb).is_some()
            || items.iter().any(|item| item.content.title.contains(verb))
            || [self.selection.as_ref(), verified.selection.as_ref()]
                .into_iter()
                .flatten()
                .any(|s| !text.replacen(s.evidence.trim(), "", 1).contains(verb))
        {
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
        self.bind_receipt_source(verified, text, pending, items)?;
        let mut ask = false;
        let batch = if count == 1 {
            self.bind_original_date(text, &items[0])?;
            verified.bind_original_date(text, &items[0])?;
            // 仅一项时也须核实本人给出的正向或倒数序号。
            if count_conflicts(text, count)
                || (ordinal(text).is_some() || text.contains("倒数"))
                    && (first != Choice::Position(0) || second != Choice::Position(0))
                || self.selection.is_some() && first == Choice::Unresolved
                || verified.selection.is_some() && second == Choice::Unresolved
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
        for p in [&mut *self, &mut *verified] {
            p.receipt_kind(text, pending)?;
            p.normalize_activity(text, items);
            p.directive = None;
            p.reading = None;
            p.selection = None;
            p.batch = batch;
            // 只有同一会话唯一、非系列的已读回目标可补足改撤指代。后续仍按原 ID 和版本复查。
            if count == 1
                && items[0].rrule.is_none()
                && matches!(p.operation, super::Action::Move | super::Action::Cancel)
                && p.missing == Some(Missing::Target)
            {
                p.missing = None;
            }
            if ask {
                if !matches!(p.missing, None | Some(Missing::Target | Missing::Selection))
                    || p.scope.is_some()
                {
                    return Err(Clarify);
                }
                p.missing = Some(Missing::Selection);
            }
        }
        if ask {
            // 追问只解决范围分歧。两个目标限定至少有一条共同候选，补答时也不能丢失任一侧的限定。
            if !items.iter().any(|item| {
                self.check_target(&item.content).is_ok()
                    && verified.check_target(&item.content).is_ok()
            }) {
                return Err(Clarify);
            }
            if verified.title.is_none() {
                verified.title.clone_from(&self.title);
            }
            verified.kind = verified.kind.or(self.kind);
        }
        Ok(())
    }
}
