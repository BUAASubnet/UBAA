//! 以本机真实系列和原始 RECURRENCE-ID 约束写入。原始规则和实例标识不属于模型参数。
mod rule;
use super::{
    Change, Operation, Target, ToolError,
    ToolError::Clarify,
    input::{Action, Proposal},
};
use chrono::{Duration, NaiveDate};
pub(crate) use rule::Repeat;
use schemars::JsonSchema;
use serde::{Deserialize, Serialize};
use ubaa_core::facade::{AgendaContent, AgendaEditScope, AgendaItem, AgendaTime, expand_agenda};

#[derive(Clone, Copy, Deserialize, Serialize, JsonSchema, PartialEq, Eq)]
#[serde(rename_all = "snake_case")]
pub(super) enum Scope {
    This,
    ThisAndFuture,
    All,
}

// 仅用于阻止模型遗漏明确的重复要求，不据此生成规则或决定写入。
pub(crate) fn has_repeat_request(text: &str) -> bool {
    let text = text.replace("不重复", "").replace("不要重复", "");
    text.contains('每')
        || text.contains("重复")
        || text.contains("工作日")
        || text.contains("隔周")
        || text.contains("教学周")
}

impl Scope {
    // 只核对已经提取的授权片段。仅“取消”或“改期”不构成扩大到整个系列的授权。
    pub(super) fn explicit(self, prompt: &str, evidence: &str) -> bool {
        if !crate::business::review::personal_evidence(prompt, evidence) {
            return false;
        }
        let contains = |terms: &[&str]| terms.iter().any(|word| evidence.contains(word));
        let future = contains(&[
            "以后",
            "之后",
            "往后",
            "起的",
            "从此",
            "后续",
            "接下来",
            "开始的",
            "及后",
            "未来",
        ]);
        let all = contains(&[
            "全部",
            "所有",
            "整组",
            "整个",
            "整条",
            "整套",
            "整系列",
            "整批",
            "整项",
            "每一次",
            "每次",
            "全都",
        ]);
        match self {
            Self::All => all && !future,
            Self::ThisAndFuture => future,
            Self::This => {
                !future
                    && !all
                    && contains(&[
                        "次", "当天", "当日", "那天", "今天", "这天", "单个", "仅", "只",
                    ])
            }
        }
    }
}

/// 由当前会话生成。只有本机宿主可读取规则、例外和预览，不作为模型工具返回。
#[derive(Clone, PartialEq, Eq)]
pub struct SeriesChange {
    pub(super) target: Option<Target>,
    // 具名选择在等待确认后还要复查唯一性；凭实际回执指代的目标不依赖名称。
    pub(super) lookup: Option<(NaiveDate, String)>,
    pub before: Option<AgendaContent>,
    pub after: Option<AgendaContent>,
    pub scope: AgendaEditScope,
    pub at: Option<AgendaTime>,
    pub rule: String,
    pub skips: Vec<AgendaTime>,
    pub summary: String,
    pub preview: Vec<AgendaContent>,
    pub incomplete: bool,
    expected: Option<AgendaItem>,
}
impl SeriesChange {
    #[must_use]
    pub fn original(&self) -> Option<&AgendaItem> {
        self.target.as_ref().map(Target::item)
    }
    pub(super) fn operation(&self) -> Operation {
        if self.target.is_none() {
            Operation::Create
        } else if self.after.is_none() {
            Operation::Delete
        } else {
            Operation::Edit
        }
    }
    pub(super) fn matches(&self, item: &AgendaItem) -> bool {
        self.expected.as_ref().is_some_and(|expected| {
            item.deleted_at.is_none()
                && item.content == expected.content
                && item.rrule == expected.rrule
                && item.exdates == expected.exdates
                && item.overrides == expected.overrides
                && item.completions == expected.completions
        })
    }
    fn create(item: AgendaItem, summary: String) -> Result<Change, ToolError> {
        Self {
            target: None,
            lookup: None,
            before: None,
            after: Some(item.content.clone()),
            scope: AgendaEditScope::All,
            at: None,
            rule: item.rrule.clone().ok_or(Clarify)?,
            skips: item.exdates.iter().copied().collect(),
            summary,
            preview: vec![],
            incomplete: false,
            expected: Some(item),
        }
        .finish()
    }
    fn finish(mut self) -> Result<Change, ToolError> {
        if let Some(item) = &self.expected {
            if self.scope == AgendaEditScope::This {
                self.preview.extend(self.after.clone());
            } else {
                // 无限系列的冲突提示必须标记未覆盖部分，不能把预览末尾当作系列结束日。
                let first = item.content.anchor().ok_or(Clarify)?.datetime.date_naive();
                let to = first
                    .checked_add_signed(Duration::days(366))
                    .ok_or(Clarify)?;
                let (rows, more) = item.preview_series(to).map_err(|_| Clarify)?;
                if rows.is_empty() && !more {
                    return Err(Clarify);
                }
                // 不能让带固定星期的规则把挪到周末的首次安排悄悄顺延到下周。
                let anchor = item.content.anchor().ok_or(Clarify)?;
                let first_id = anchor.recurrence_id();
                if !item.exdates.contains(&anchor)
                    && !rows.iter().any(|r| r.recurrence_id == first_id)
                {
                    return Err(Clarify);
                }
                self.preview = rows.into_iter().map(|row| row.content).collect();
                self.incomplete = more;
            }
        }
        Ok(Change::Series(Box::new(self)))
    }
}

pub(super) fn occurrence(
    item: &AgendaItem,
    date: NaiveDate,
    title: Option<&str>,
) -> Result<(AgendaTime, AgendaContent), ToolError> {
    let rows = expand_agenda(item, date, date.succ_opt().ok_or(Clarify)?).map_err(|_| Clarify)?;
    let mut matches = rows.into_iter().filter(|row| {
        row.content
            .anchor()
            .is_some_and(|t| t.datetime.date_naive() == date)
            && title.is_none_or(|t| t == row.content.title)
    });
    let row = matches.next().ok_or(Clarify)?;
    if matches.next().is_some() {
        return Err(Clarify);
    }
    let at = AgendaTime::new(row.recurrence_id.parse().map_err(|_| Clarify)?);
    Ok((at, row.content))
}

impl Proposal {
    pub(super) fn series_change(&self, target: Target) -> Result<Change, ToolError> {
        let item = target.item();
        let (scope, label) = match self.scope.ok_or(Clarify)? {
            Scope::This => (AgendaEditScope::This, "仅此次"),
            Scope::ThisAndFuture => (AgendaEditScope::ThisAndFuture, "此次及以后"),
            Scope::All => (AgendaEditScope::All, "整个系列"),
        };
        let date = self
            .date
            .as_deref()
            .map(|d| d.parse().map_err(|_| Clarify))
            .transpose()?;
        let (at, selected) = if let Some(date) = date {
            let (at, selected) = occurrence(item, date, self.title.as_deref())?;
            (Some(at), selected)
        } else if self.recent && scope == AgendaEditScope::All {
            (None, item.content.clone())
        } else {
            return Err(Clarify);
        };
        self.check_target(&selected)?;
        let all = scope == AgendaEditScope::All;
        let before = if all {
            item.content.clone()
        } else {
            selected.clone()
        };
        let at = if all { None } else { at };
        let after = if self.operation == Action::Cancel {
            None
        } else {
            let mut updated = self.reschedule(&before)?;
            if all && self.absolute_move() {
                let delta = before.anchor().ok_or(Clarify)?.datetime.date_naive()
                    - selected.anchor().ok_or(Clarify)?.datetime.date_naive();
                for v in [&mut updated.start, &mut updated.end, &mut updated.due]
                    .into_iter()
                    .flatten()
                {
                    *v = AgendaTime::new(v.datetime.checked_add_signed(delta).ok_or(Clarify)?);
                }
            }
            if !updated.valid() || before == updated {
                return Err(Clarify);
            }
            Some(updated)
        };
        let expected = after
            .clone()
            .map(|content| item.preview_edit(scope, at, content).map_err(|_| Clarify))
            .transpose()?;
        let rule = item.rrule.clone().ok_or(Clarify)?;
        let summary = if let Some(date) = date {
            if all {
                format!("按 {date} 定位 · {label}，下方时间为系列起点")
            } else {
                format!("{date} · {label}")
            }
        } else {
            label.to_owned()
        };
        SeriesChange {
            lookup: if self.recent {
                None
            } else {
                date.zip(self.title.clone())
            },
            target: Some(target),
            before: Some(before),
            after,
            scope,
            at,
            rule,
            skips: vec![],
            summary,
            preview: vec![],
            incomplete: false,
            expected,
        }
        .finish()
    }
}
