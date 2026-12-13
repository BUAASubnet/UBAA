//! 只认本轮本人直接提出的操作。引文可提供名称，不能提供动作、日期或查询权限。
mod limits;
mod reads;
pub(super) use reads::calendar_source;
mod time;
use limits::Filters;

use super::Stop;
use crate::{
    records::unquoted,
    task::{AgendaKind, CalendarKind, Declaration, ReadQuery, SchoolKind},
};
use chrono::{NaiveDate, NaiveDateTime, NaiveTime};
use time::Window;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(super) enum Boundary {
    Date(NaiveDate),
    Unverified,
    Next(CalendarKind),
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(super) enum Anchor {
    Start,
    End,
}

impl Anchor {
    pub fn time(self, start: NaiveDateTime, end: NaiveDateTime) -> NaiveDateTime {
        match self {
            Self::Start => start,
            Self::End => end,
        }
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(super) enum Timing {
    Fixed(NaiveDateTime, Option<NaiveDateTime>),
    Slot(Anchor, i32),
    Next(CalendarKind, i32),
    Reservation(Anchor, i32),
    Renewal(i32, NaiveTime),
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub(super) enum Title {
    Exact(String),
    Excerpt(String),
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub(super) struct Agenda {
    pub kind: AgendaKind,
    pub title: Title,
    pub when: Timing,
    pub after_school: bool,
}

/// 只通过本轮输入生成；外部不能按模型选择的对象回填范围。
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Scope {
    pub(super) now: NaiveDateTime,
    pub(super) automatic: Declaration,
    pub(super) school: Option<Result<SchoolKind, Stop>>,
    pub(super) agenda: Option<Result<Agenda, Stop>>,
    pub(super) due_before: Option<Boundary>,
    pub(super) window: Result<Window, Stop>,
    pub(super) choice: bool,
    pub(super) requires_confirmation: bool,
    pub(super) reads: reads::Reads,
    pub(super) filters: Result<Filters, Stop>,
}

// 跳过整段引文并保留边界，避免引文两侧的字符拼成新指令。
fn personal(question: &str) -> (String, Vec<String>) {
    let mut text = String::new();
    let mut names = Vec::new();
    let mut prev = 0;
    for (at, ch) in unquoted(question).chain([(question.len(), ' ')]) {
        if prev < at {
            let raw = &question[prev..at];
            let mut inner = raw.chars();
            inner.next();
            inner.next_back();
            names.push(inner.as_str().trim().to_owned());
            text.push('□');
        }
        text.push(ch);
        prev = at + ch.len_utf8();
    }
    (text, names)
}

const CLAUSE: [char; 9] = ['。', '，', ',', '！', '!', '；', ';', '\n', '、'];
const NEGATION: [char; 4] = ['不', '别', '勿', '莫'];

fn clauses(text: &str) -> impl Iterator<Item = &str> {
    text.split(|ch| CLAUSE.contains(&ch) || matches!(ch, '?' | '？'))
        .map(str::trim)
        .filter(|s| !s.is_empty())
}

fn negated(clause: &str) -> bool {
    clause.match_indices(NEGATION).any(|(i, _)| {
        // 否定的是交集中的冲突，不是否定查询或后续直接委托。
        clause[i..]
            .split_once("冲突")
            .is_none_or(|(prefix, _)| prefix.contains(['查', '读', '建', '约', '借']))
    })
}

// 否定在条件的后件才局部生效。条件本身不授予操作或免确认的权限。
fn conditional_stop(prefix: &str) -> bool {
    prefix
        .rsplit_once(['就', '则', '时'])
        .is_some_and(|(condition, effect)| {
            (condition.contains(['没', '无', '零']) || negated(condition)) && negated(effect)
        })
}

// 同一动作的长短写法共享一次否决。即使已找到直接委托，也要检查后续的拒绝。
fn directive(text: &str, verbs: &[&str]) -> Option<usize> {
    if text.contains("只查") || text.contains("只列") {
        return None;
    }
    let mut grant = None;
    let mut end = 0;
    for (i, _) in text.char_indices() {
        if i < end {
            continue;
        }
        let Some(verb) = verbs.iter().find(|&&v| text[i..].starts_with(v)) else {
            continue;
        };
        end = i + verb.len();
        let before = text[..i].rsplit(CLAUSE).next()?.trim();
        let object = text[end..].split(CLAUSE).next()?.trim();
        if negated(before) {
            if !object.contains('□') && !conditional_stop(before) {
                return None;
            }
            continue;
        }
        // “续”可用于拒绝，单独出现不能授予续借权限。
        if *verb == "续"
            || before.contains(['？', '?', '：', '说'])
            || object.contains(['?', '？', '吗'])
        {
            continue;
        }
        let direct = before.ends_with("帮我")
            || before.ends_with("给我")
            || before.ends_with("后再")
            || matches!(before, "请" | "再" | "请再" | "然后");
        let bare = before.is_empty()
            && (object.is_empty() || object.starts_with(['□', '一']) || object == "日程");
        if direct || bare {
            grant.get_or_insert(i);
        }
    }
    grant
}

fn school_action(text: &str) -> Option<Result<SchoolKind, Stop>> {
    let renew = directive(text, &["续借", "续"]).is_some();
    let reserve = directive(text, &["预约", "约"]).is_some();
    // 单独的否定命令没有可识别的动作或对象时，不能把它当作可确认的委托。
    if clauses(text).any(|s| {
        s.starts_with(NEGATION)
            && negated(s)
            && !conditional_stop(s)
            && !s.contains(['□', '查', '读', '建', '约', '续'])
            && !s.contains("加入")
    }) {
        return None;
    }
    match (renew, reserve) {
        (true, false) => Some(Ok(SchoolKind::Renew)),
        (false, true) => Some(Ok(SchoolKind::Reserve)),
        (true, true) => Some(Err(Stop::Unsupported)),
        (false, false) => None,
    }
}

fn one_day(days: &[NaiveDate]) -> Result<NaiveDate, Stop> {
    if let [day] = days {
        Ok(*day)
    } else {
        Err(Stop::Incomplete)
    }
}

fn next_kind(text: &str) -> Option<CalendarKind> {
    if text.contains("考试") {
        Some(CalendarKind::Exams)
    } else if text.contains("课") {
        Some(CalendarKind::Schedule)
    } else {
        None
    }
}

fn agenda(
    text: &str,
    names: &[String],
    school: Option<SchoolKind>,
    days: &[NaiveDate],
    conditional: bool,
    derived: bool,
) -> Result<Agenda, Stop> {
    let kind = match (text.contains("待办"), text.contains("日程")) {
        (true, false) => AgendaKind::Todo,
        (false, true) => AgendaKind::Event,
        _ => return Err(Stop::Incomplete),
    };
    let title = match names {
        [s] if !s.is_empty() => Title::Exact(s.clone()),
        [] => Title::Excerpt(text.to_owned()),
        _ => return Err(Stop::Incomplete),
    };
    let when = if derived {
        let (anchor, offset) = match kind {
            AgendaKind::Event => (Anchor::Start, 0),
            AgendaKind::Todo => {
                let anchor = match (text.contains("开始"), text.contains("结束")) {
                    (true, false) => Anchor::Start,
                    (false, true) => Anchor::End,
                    _ => return Err(Stop::Incomplete),
                };
                (anchor, time::offset(text)?.unwrap_or(0))
            }
        };
        Timing::Slot(anchor, offset)
    } else if school == Some(SchoolKind::Reserve)
        && (text.contains("预约") || kind == AgendaKind::Event)
    {
        let offset = time::offset(text)?
            .or((kind == AgendaKind::Event).then_some(0))
            .ok_or(Stop::Incomplete)?;
        let anchor = match (text.contains("开始"), text.contains("结束")) {
            (true, false) => Anchor::Start,
            (false, true) if kind == AgendaKind::Todo => Anchor::End,
            (false, false) if kind == AgendaKind::Event => Anchor::Start,
            _ => return Err(Stop::Incomplete),
        };
        Timing::Reservation(anchor, offset)
    } else if school == Some(SchoolKind::Renew) && text.contains("还") {
        let (days, time) = time::renewal(text)?;
        Timing::Renewal(days, time)
    } else if let Some(offset) = time::offset(text)? {
        if text.contains("结束") {
            return Err(Stop::Unsupported);
        }
        Timing::Next(next_kind(text).ok_or(Stop::Incomplete)?, offset)
    } else {
        let (start, end) = time::fixed(text, one_day(days)?)?;
        Timing::Fixed(start, end)
    };
    let after_school = conditional || matches!(when, Timing::Reservation(..) | Timing::Renewal(..));
    Ok(Agenda {
        kind,
        title,
        when,
        after_school,
    })
}

impl Scope {
    #[must_use]
    pub fn from_turn(question: &str, now: NaiveDateTime, declaration: Option<Declaration>) -> Self {
        let direct = question
            .lines()
            .filter(|line| !line.trim_start().starts_with('>'))
            .collect::<Vec<_>>()
            .join("\n");
        let (raw, names) = personal(&direct);
        let text = raw.trim();
        let days = time::dates(text, now.date());
        let requested = school_action(text);
        let school = requested.and_then(Result::ok);
        let reads = reads::Reads::bind(text, &days, now.date());
        let derived = reads.derives_slot(school);
        let agenda_at = directive(text, &["创建", "建", "加入"]);
        let limit = agenda_at.unwrap_or(text.len());
        let head = &text[..limit];
        let count = head.matches('□').count().min(names.len());
        let agenda = agenda_at.map(|i| {
            let source = if school.is_none() && !derived {
                text
            } else {
                &text[i..]
            };
            let conditional = school.is_some()
                && head
                    .trim_end_matches(CLAUSE)
                    .trim_end_matches('再')
                    .trim_end_matches(CLAUSE)
                    .ends_with('后');
            let local = time::dates(source, now.date());
            agenda(
                source,
                &names[count..],
                school,
                if local.is_empty() { &days } else { &local },
                conditional,
                derived,
            )
        });
        let filters = Filters::bind(head, &names[..count]);
        let head_days = time::dates(head, now.date());
        // 借阅只知道应还日，无法比较开考时刻，也不能把无法换算的日期当成无限制。
        let due_before = if head.contains("考试前") || head.contains("课前") {
            next_kind(head).map(Boundary::Next)
        } else if head.contains('前') && head.contains("到期") {
            Some(match head_days.as_slice() {
                [day] if !head.contains("开始前") => Boundary::Date(*day),
                _ => Boundary::Unverified,
            })
        } else {
            None
        };
        let window = if derived && head_days.is_empty() {
            one_day(&days).and_then(|day| Window::parse(text, day))
        } else {
            one_day(&head_days).and_then(|day| Window::parse(head, day))
        };
        let requires_confirmation = derived
            || school.is_some_and(|kind| limits::needs_confirmation(head, kind, agenda.is_some()));
        // 限定候选数量不等于让助手代选；量词须修饰预约的宾语。
        let choice = !head.contains("我选")
            && !clauses(head).any(conditional_stop)
            && (head.contains("代选")
                || head
                    .split_once('约')
                    .is_some_and(|(_, object)| object.trim_start().starts_with("一间")));
        Self {
            now,
            automatic: declaration.unwrap_or_default(),
            school: requested,
            agenda,
            due_before,
            window,
            choice,
            requires_confirmation,
            reads,
            filters,
        }
    }

    pub(super) fn uses_slot(&self) -> bool {
        matches!(&self.agenda, Some(Ok(a)) if matches!(a.when, Timing::Slot(..)))
    }

    pub(super) fn requested_agenda(&self) -> Result<&Agenda, Stop> {
        self.agenda
            .as_ref()
            .ok_or(Stop::Unrelated)?
            .as_ref()
            .map_err(|e| *e)
    }

    pub(super) fn permit(&self, query: &ReadQuery) -> Result<(), Stop> {
        if !self.reads.permits(query) {
            return Err(Stop::Unrelated);
        }
        if let ReadQuery::Venues {
            campus: Some(campus),
            ..
        } = query
            && campus.trim_end_matches("校区") == "杭州"
        {
            return Err(Stop::Unsupported);
        }
        Ok(())
    }
}

fn personal_time(text: &str) -> Option<&'static str> {
    // 可用名额属于场地属性，不构成个人日历读取许可。
    ["占用", "空档", "空闲", "有空", "冲突"]
        .into_iter()
        .find(|word| {
            text.match_indices(word)
                .any(|(i, _)| !text[i + word.len()..].starts_with('位'))
        })
}
