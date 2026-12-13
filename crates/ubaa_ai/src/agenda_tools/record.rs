//! 只记用户可见的一问一答，不把日程对象、工具参数或收据编号写入上下文。
use super::{Change, Report, Status, ToolError};
use crate::{AiError, History, TemporaryConversation};
use rig_core::message::Message;
use std::{fmt::Write, path::Path};
use ubaa_core::facade::AgendaKind;

/// 与当前会话固定绑定。普通会话从已核实的账号别名打开同一历史库；临时会话复用本页内存。
#[derive(Clone, Copy)]
pub enum AgendaDestination<'a> {
    Saved {
        config_dir: &'a Path,
        id: &'a str,
    },
    /// 宿主已经打开本账号的历史库时直接复用，保留首轮草稿。
    Opened {
        history: &'a History,
        id: &'a str,
    },
    Temporary(&'a TemporaryConversation),
}

#[derive(Clone)]
pub(super) enum Destination {
    Saved {
        history: History,
        service: String,
        id: String,
    },
    Temporary(TemporaryConversation),
}

#[derive(Clone)]
pub(super) struct Recording {
    destination: Destination,
    revision: i64,
    prompt: String,
    pub(super) calls: usize,
}

impl Destination {
    fn revision(&self) -> Result<i64, ToolError> {
        match self {
            Self::Saved {
                history,
                service,
                id,
            } => history
                .begin(id, service)
                .map(|(revision, _)| revision)
                .map_err(|_| ToolError::History),
            Self::Temporary(_) => Ok(0),
        }
    }

    pub(super) fn begin(&self, prompt: &str) -> Result<Recording, ToolError> {
        Ok(Recording {
            destination: self.clone(),
            revision: self.revision()?,
            prompt: prompt.into(),
            calls: 0,
        })
    }
}

impl Recording {
    // 提取、选目标或等待确认期间可能删除会话，或切换服务再切回。
    pub(super) fn check(&self) -> Result<(), ToolError> {
        if let Destination::Saved {
            history,
            service,
            id,
        } = &self.destination
        {
            history
                .check_turn(id, service, self.revision)
                .map_err(|_| ToolError::History)?;
        }
        Ok(())
    }

    pub(super) fn append(&self, report: &Report) -> Result<(), AiError> {
        self.append_message(&report.message)
    }

    pub(super) fn append_message(&self, message: &str) -> Result<(), AiError> {
        match &self.destination {
            Destination::Saved {
                history,
                service,
                id,
            } => history.append(
                id,
                service,
                self.revision,
                &self.prompt,
                message,
                self.calls,
            ),
            Destination::Temporary(page) => {
                let mut conversation =
                    rig_memory::load(page, "assistant").map_err(|_| AiError::History)?;
                conversation.extend([
                    Message::user(self.prompt.as_str()),
                    Message::assistant(message),
                ]);
                rig_memory::save(page, "assistant", &mut conversation).map_err(|_| AiError::History)
            }
        }
    }
}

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
            Status::Failed => format!("{action}失败。"),
            Status::Unknown => format!("{action}结果未知，请先核对，勿重复操作。"),
        }
    }
}
