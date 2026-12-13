//! 从实际操作和回读状态生成本机回执。
use super::{Change, Status};
use std::fmt::Write;
use ubaa_core::facade::AgendaKind;
impl Change {
    pub(super) fn message(&self, status: Status) -> String {
        let (verb, content) = match self {
            Self::Series(s) => match (&s.before, &s.after) {
                (None, Some(c)) => ("创建", c),
                (Some(_), Some(c)) => ("修改", c),
                (Some(c), None) => ("删除", c),
                (None, None) => return "日程结果需核对。".into(),
            },
            Self::Completion(mark) => {
                let action = mark.action();
                return match status {
                    Status::Applied => format!("已{action}。"),
                    Status::Declined => "已拒绝更改完成标记，未执行。".into(),
                    Status::Partial => "完成标记仅部分更新。".into(),
                    Status::Failed => "完成标记更改失败。".into(),
                    Status::Unknown => "完成标记结果未知，请先核对，勿重复操作。".into(),
                };
            }
            Self::Create(content) => ("创建", content),
            Self::Edit(_, content) => ("修改", content),
            Self::Delete(target) => ("删除", &target.item().content),
        };
        let kind = match content.kind {
            AgendaKind::Task => "待办",
            AgendaKind::Event => "日程",
        };
        let mut action = format!("{verb}{kind}「{}」", content.title);
        if let Self::Series(s) = self {
            let _ = write!(action, "（{}）", s.summary);
        }
        match status {
            Status::Applied => {
                let time = match (content.anchor(), content.end) {
                    (Some(start), Some(end)) => format!(
                        "（北京时间 {} 至 {}）",
                        start.datetime.format("%Y-%m-%d %H:%M"),
                        end.datetime.format("%Y-%m-%d %H:%M")
                    ),
                    (Some(due), None) => format!(
                        "（北京时间 {} 截止）",
                        due.datetime.format("%Y-%m-%d %H:%M")
                    ),
                    _ => String::new(),
                };
                format!("已{action}{time}。")
            }
            Status::Declined => format!("已拒绝{action}，未执行。"),
            Status::Partial => format!("{action}仅部分完成。"),
            Status::Failed => format!("{action}失败。"),
            Status::Unknown => format!("{action}结果未知，请先核对，勿重复操作。"),
        }
    }
}
