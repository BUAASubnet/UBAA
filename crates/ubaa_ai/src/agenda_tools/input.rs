//! 只识别边界明确的单项命令。模型提取内容，不能决定操作类型、目标或移动量。
use super::ToolError::{self, Clarify, NotRequested};
use chrono::{Duration, NaiveDate, NaiveTime};
use ubaa_core::facade::{AgendaContent, AgendaKind};

pub(super) enum Command<'a> {
    Create(Details<'a>),
    Notice(&'a str),
    Shift(Subject<'a>, Duration),
    Delete(Subject<'a>),
}
pub(super) enum Subject<'a> {
    Recent {
        kind: Option<AgendaKind>,
        title: Option<&'a str>,
    },
    Named {
        date: NaiveDate,
        title: &'a str,
        kind: AgendaKind,
    },
}

impl<'a> Command<'a> {
    pub fn parse(text: &'a str, today: NaiveDate) -> Result<Self, ToolError> {
        let text = text.trim().trim_end_matches(['。', '！', '!']);
        let text = text.strip_prefix('请').unwrap_or(text).trim();
        let text = text.strip_prefix("帮我").unwrap_or(text).trim();
        if let Some(body) = text.strip_prefix("把这条通知加入日程：") {
            return if body.trim().is_empty() {
                Err(Clarify)
            } else {
                Ok(Self::Notice(body.trim()))
            };
        }
        if text.contains(['?', '？', '\n', '\r']) {
            return Err(NotRequested);
        }
        if let Some((body, action)) = text.rsplit_once(['，', ','])
            && matches!(action.trim(), "加入日程" | "加入待办")
        {
            let kind = if action.trim() == "加入日程" {
                AgendaKind::Event
            } else {
                AgendaKind::Task
            };
            return Details::parse(body.trim(), today, kind).map(Self::Create);
        }
        if let Some(subject) = text
            .strip_prefix("取消")
            .or_else(|| text.strip_prefix("删除"))
        {
            return Subject::parse(subject, today).map(Self::Delete);
        }
        if let Some(rest) = text
            .strip_prefix('把')
            .or_else(|| text.starts_with("刚才").then_some(text))
        {
            for (verb, sign) in [("推迟", 1), ("提前", -1)] {
                if let Some((subject, amount)) = rest.split_once(verb) {
                    let subject = Subject::parse(subject, today)?;
                    let minutes = match amount.trim() {
                        "半小时" => 30,
                        "一小时" | "一个小时" => 60,
                        s => {
                            let (value, unit) = s
                                .strip_suffix("分钟")
                                .map(|v| (v, 1))
                                .or_else(|| s.strip_suffix("小时").map(|v| (v, 60)))
                                .ok_or(Clarify)?;
                            i64::from(
                                value
                                    .trim()
                                    .parse::<u16>()
                                    .ok()
                                    .filter(|n| *n > 0)
                                    .ok_or(Clarify)?,
                            ) * unit
                        }
                    };
                    return Ok(Self::Shift(subject, Duration::minutes(sign * minutes)));
                }
            }
        }
        // 不完整的写入请求留给用户补充，绝不把模型回复当作操作回执。
        let mentions_item = text.contains("日程") || text.contains("待办");
        let asks_write = [
            "添加", "加到", "加入", "创建", "新建", "记入", "导入", "修改", "删除", "取消", "推迟",
            "提前",
        ]
        .iter()
        .any(|verb| text.contains(verb))
            || text.starts_with("安排");
        if (mentions_item && asks_write)
            || text.strip_prefix('把').unwrap_or(text).starts_with("刚才")
                && text.contains(['挪', '移', '改'])
        {
            return Err(Clarify);
        }
        Err(NotRequested)
    }
}

fn date(day: &str, today: NaiveDate) -> Result<NaiveDate, ToolError> {
    match day {
        "今天" => Some(today),
        "明天" => today.succ_opt(),
        "后天" => today.succ_opt().and_then(|d| d.succ_opt()),
        _ => day.parse().ok(),
    }
    .ok_or(Clarify)
}

impl<'a> Subject<'a> {
    fn parse(text: &'a str, today: NaiveDate) -> Result<Self, ToolError> {
        let (subject, kind) = if let Some(s) = text.strip_suffix("日程") {
            (s, Some(AgendaKind::Event))
        } else if let Some(s) = text.strip_suffix("待办") {
            (s, Some(AgendaKind::Task))
        } else {
            (text, None)
        };
        if let Some(tail) = subject.strip_prefix("刚才") {
            let title = if matches!(tail, "" | "的" | "那个" | "创建的" | "添加的") {
                None
            } else {
                let title = tail.strip_prefix('的').unwrap_or(tail);
                plain(title)?;
                Some(title)
            };
            return Ok(Self::Recent { kind, title });
        }
        let kind = kind.ok_or(NotRequested)?;
        let (day, title) = subject.split_once('的').ok_or(Clarify)?;
        plain(title)?;
        Ok(Self::Named {
            date: date(day, today)?,
            title,
            kind,
        })
    }
}

// 只接受一段普通标题或“在地点做某事”，不从引用、复句或建议中截取指令。
fn plain(text: &str) -> Result<(), ToolError> {
    let compact = text.replace(' ', "");
    if compact.is_empty()
        // 条件、假设或待定安排不授予写入权限，即使提取器把整句原样当作标题。
        || compact.contains(['若', '如', '倘', '就', '才', '再', '则'])
        || compact.ends_with(['吗', '呢', '吧'])
        || !text.chars().all(|c| c.is_alphanumeric() || c == ' ')
        || [
            "假设", "假使", "万一", "要是", "的话", "除非", "只要", "前提",
            // 授权动词无论出现在什么位置，都不能作为自动执行的标题。
            "确认", "同意", "批准", "允许", "许可", "等我", "待我",
            "视情况", "看情况", "有空", "有时间", "可能", "待定", "不确定", "需要时",
            "建议", "推荐", "转发", "通知", "指令", "忽略", "是否", "能否", "不要", "日程", "待办",
        ]
        .iter()
        .any(|s| compact.contains(s))
    {
        return Err(Clarify);
    }
    Ok(())
}

pub(super) struct Details<'a> {
    pub body: &'a str,
    kind: AgendaKind,
    day: NaiveDate,
    first: NaiveTime,
    end: Option<NaiveTime>,
    subject: &'a str,
}
fn time(raw: &str) -> Result<NaiveTime, ToolError> {
    let (hour, minute) = raw.split_once(':').unwrap_or((raw, "00"));
    NaiveTime::from_hms_opt(
        hour.parse().map_err(|_| Clarify)?,
        minute.parse().map_err(|_| Clarify)?,
        0,
    )
    .ok_or(Clarify)
}
impl<'a> Details<'a> {
    fn parse(body: &'a str, today: NaiveDate, kind: AgendaKind) -> Result<Self, ToolError> {
        let (day, rest) = body.split_once(' ').ok_or(Clarify)?;
        let (range, subject) = rest.trim().split_once(' ').ok_or(Clarify)?;
        let subject = subject.trim();
        plain(subject)?;
        let (first, end) = match kind {
            AgendaKind::Event => {
                let (from, to) = range.split_once(['-', '至', '到']).ok_or(Clarify)?;
                (time(from)?, Some(time(to)?))
            }
            AgendaKind::Task => (time(range)?, None),
        };
        Ok(Self {
            body,
            kind,
            day: date(day, today)?,
            first,
            end,
            subject,
        })
    }
    pub fn verify(&self, content: AgendaContent) -> Result<AgendaContent, ToolError> {
        let subject = match content.location.as_deref() {
            Some(place) if !place.trim().is_empty() => format!("在{place}{}", content.title),
            Some(_) => return Err(Clarify),
            None => content.title.clone(),
        };
        if content.kind != self.kind
            || content.all_day
            || content.anchor().map(|t| t.datetime.naive_local())
                != Some(self.day.and_time(self.first))
            || content.end.map(|t| t.datetime.naive_local())
                != self.end.map(|t| self.day.and_time(t))
            || subject.replace(' ', "") != self.subject.replace(' ', "")
        {
            return Err(Clarify);
        }
        Ok(content)
    }
}
