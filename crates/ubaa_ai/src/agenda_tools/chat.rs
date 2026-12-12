//! 宿主对同一账号、会话和模型配置保留一个 AgendaChat。只消费本轮直接输入。
use super::record::{AgendaDestination, Destination};
use super::{AgendaHost, AgendaSession, AgendaTool, Change, Permission, Report, Target, ToolError};
use crate::{AiError, Assistant, History};
use chrono::Duration;
use rig_core::tool::{Tool, ToolContext};
use std::sync::Arc;
use ubaa_core::facade::{AgendaContent, AgendaItem, AgendaTime};
use uuid::Uuid;

use super::input::{Command, Subject};

/// 由宿主区分输入来源。不能把附件、引用、通知、历史或模型拼接文本标为 User。
pub enum ChatInput<'a> {
    User(&'a str),
    Reference,
    /// 仅接受本机卡片的原计划和用户选中的编号，不解析模型给出的时段。
    Study {
        plan: Box<crate::study::StudyPlan>,
        numbers: &'a [usize],
    },
}

/// 由宿主从本轮已核实的账号、服务配置和同一 `BridgeAiTurn` 取得，不能来自模型或消息。
#[derive(Clone, Copy)]
pub struct AgendaBinding<'a> {
    pub alias: &'a str,
    pub service: &'a str,
    pub assistant: &'a Assistant,
}

pub struct AgendaChat {
    alias: String,
    service: String,
    session: AgendaSession,
    destination: Option<Destination>,
}
impl AgendaChat {
    /// 每个会话单独构造；只保留账号守卫和身份，不持有模型客户端。切换账号或服务后重新构造。
    /// # Errors
    /// 身份不完整、账号未绑定、共享代次失效或服务已关闭。
    pub fn new(binding: AgendaBinding<'_>, host: Arc<dyn AgendaHost>) -> Result<Self, ToolError> {
        if binding.alias.trim().is_empty() || binding.service.trim().is_empty() {
            return Err(ToolError::Cancelled);
        }
        let guard = binding
            .assistant
            .account
            .clone()
            .ok_or(ToolError::Cancelled)?;
        let session = AgendaSession::new(guard, host);
        session.current(|| ())?;
        Ok(Self {
            alias: binding.alias.into(),
            service: binding.service.into(),
            session,
            destination: None,
        })
    }

    /// 绑定普通会话或临时页面。服务 ID 取自本轮配置，首轮预建时需保留宿主历史句柄。
    /// `handle` 返回的 `Report::message` 即可见回答，无须再向模型提问。
    /// # Errors
    /// 账号或服务失效、无法打开该账号的历史库。
    pub fn with_destination(
        binding: AgendaBinding<'_>,
        host: Arc<dyn AgendaHost>,
        destination: AgendaDestination<'_>,
    ) -> Result<Self, ToolError> {
        let mut chat = Self::new(binding, host)?;
        chat.destination = Some(match destination {
            AgendaDestination::Saved { config_dir, id } => Destination::Saved {
                history: chat
                    .session
                    .current(|| History::open(config_dir, binding.alias))?
                    .map_err(|_| ToolError::History)?,
                service: chat.service.clone(),
                id: id.into(),
            },
            AgendaDestination::Opened { history, id } => Destination::Saved {
                history: history.clone(),
                service: chat.service.clone(),
                id: id.into(),
            },
            AgendaDestination::Temporary(page) => Destination::Temporary(page.clone()),
        });
        Ok(chat)
    }

    /// 只读本轮已发布的收据，重复投递无需再次执行。
    /// # Errors
    /// 账号、服务或会话已失效。
    pub fn receipt(&self, number: u64) -> Result<Option<Report>, ToolError> {
        self.session.current(|| {
            let state = self
                .session
                .state
                .lock()
                .map_err(|_| ToolError::Cancelled)?;
            if state.last_input == state.active.map(|turn| (number, turn)) {
                Ok(state.report.clone())
            } else {
                Ok(None)
            }
        })?
    }

    /// 供宿主点选原条目或逐项确认复习计划，与聊天共用同一轮次和收据。
    #[must_use]
    pub fn session(&self) -> &AgendaSession {
        &self.session
    }

    /// 只撤销指定编号的当前请求，迟到的取消不能关闭新一轮。
    pub fn cancel(&self, number: u64) {
        if let Ok(mut state) = self.session.state.lock()
            && let Some((last, turn)) = state.last_input
            && last == number
            && state.active == Some(turn)
        {
            state.active = None;
            state.created = None;
        }
    }

    /// 每条消息只调用一次，编号由宿主递增，重复投递须沿用原编号。
    /// 返回收据后可直接展示，不再把相同文本交给模型执行。
    /// `ConfirmEach` 由宿主逐项弹窗，`Full` 也只执行可独立核实的明确指令。
    /// 例如 `handle(binding, 1, ConfirmEach, User("明天 16-17 在教室开会，加入日程"), now)`；
    /// 收到成功收据后可用 `handle(next_binding, 2, Full, User("把刚才创建的日程推迟一小时"), now)`。
    /// # Errors
    /// `NotRequested` 交回普通对话，`Clarify` 请用户补充。其他错误均不可重放。
    pub async fn handle(
        &self,
        binding: AgendaBinding<'_>,
        number: u64,
        permission: Permission,
        input: ChatInput<'_>,
        now: AgendaTime,
    ) -> Result<Report, ToolError> {
        if binding.alias != self.alias
            || binding.service != self.service
            || binding.assistant.account.is_none()
            || binding.assistant.check_account().is_err()
        {
            // 新服务可能从相同编号开始。先撤销旧目标、收据及在途确认，再处理本会话的编号。
            self.session.begin(None)?;
            return Err(ToolError::Cancelled);
        }
        let (turn, previous) = self.session.begin(Some(number))?;
        self.session.check_turn(turn)?;
        let text = match input {
            ChatInput::User(text) => text,
            ChatInput::Reference => return Err(ToolError::NotRequested),
            ChatInput::Study { plan, numbers } => {
                let prompt = format!(
                    "把复习计划第 {} 项加入日程",
                    numbers
                        .iter()
                        .map(usize::to_string)
                        .collect::<Vec<_>>()
                        .join("、")
                );
                let recording = self
                    .destination
                    .as_ref()
                    .map(|dest| dest.begin(&prompt))
                    .transpose()?;
                let mut tool = plan
                    .prepare(numbers, |session, changes| {
                        if session.id != self.session.id {
                            return Err(ToolError::Cancelled);
                        }
                        self.session.check_turn(turn)?;
                        AgendaTool::issue(session, turn, permission, changes, None)
                    })
                    .await?;
                tool.recording = recording;
                return tool.execute_selected().await;
            }
        };
        let now = AgendaTime::new(now.datetime);
        let command = Command::parse(text, now.datetime.date_naive())?;
        let recording = self
            .destination
            .as_ref()
            .map(|dest| dest.begin(text))
            .transpose()?;
        let permission = if matches!(command, Command::Notice(_)) {
            // 通知是外部资料，即使开启全部权限也要先核对提取结果。
            Permission::ConfirmEach
        } else {
            permission
        };
        let change = match command {
            Command::Create(details) => {
                let content = self
                    .extract(turn, binding.assistant, details.body, now)
                    .await?;
                Change::Create(details.verify(content)?)
            }
            Command::Notice(body) => {
                Change::Create(self.extract(turn, binding.assistant, body, now).await?)
            }
            Command::Delete(subject) => {
                Change::Delete(self.resolve(turn, previous.as_deref(), subject).await?)
            }
            Command::Shift(subject, delta) => {
                let target = self.resolve(turn, previous.as_deref(), subject).await?;
                let content = shift(&target.item().content, delta)?;
                Change::Edit(target, content)
            }
        };
        let mut tool = AgendaTool::issue(
            self.session.clone(),
            turn,
            permission,
            vec![change],
            previous.as_deref(),
        )?;
        tool.recording = recording;
        let step = tool.steps().pop().ok_or(ToolError::Clarify)?;
        tool.call(&mut ToolContext::new(), step).await
    }

    async fn extract(
        &self,
        turn: Uuid,
        assistant: &Assistant,
        body: &str,
        now: AgendaTime,
    ) -> Result<AgendaContent, ToolError> {
        // 提取器只看到事项正文，模型没有写入工具、目标或决定权限的字段。
        let proposal = assistant.draft(body, now).await;
        self.session.check_turn(turn)?;
        proposal.map_err(|e| match e {
            AiError::Cancelled => ToolError::Cancelled,
            AiError::IncompleteAgenda | AiError::InvalidResponse => ToolError::Clarify,
            AiError::Configuration
            | AiError::Authentication
            | AiError::RateLimited
            | AiError::Unavailable
            | AiError::History => ToolError::Extraction(e),
        })
    }

    async fn resolve(
        &self,
        turn: Uuid,
        previous: Option<&AgendaItem>,
        subject: Subject<'_>,
    ) -> Result<Target, ToolError> {
        let (target, kind) = match subject {
            Subject::Recent { kind, title } => {
                let target = self.session.just_created(turn, previous).await?;
                if kind.is_some_and(|kind| kind != target.item().content.kind)
                    || title.is_some_and(|title| title != target.item().content.title)
                {
                    return Err(ToolError::Clarify);
                }
                return Ok(target);
            }
            Subject::Named { date, title, kind } => {
                let ids = self.session.host.find_local(date, title).await;
                self.session.check_turn(turn)?;
                let [id] = ids.as_slice() else {
                    return Err(ToolError::Clarify);
                };
                let target = self.session.target(*id).await?;
                let content = &target.item().content;
                if content.title != title
                    || content.anchor().map(|t| t.datetime.date_naive()) != Some(date)
                {
                    return Err(ToolError::Clarify);
                }
                (target, kind)
            }
        };
        if target.item().content.kind != kind {
            return Err(ToolError::Clarify);
        }
        Ok(target)
    }
}

fn shift(original: &AgendaContent, delta: Duration) -> Result<AgendaContent, ToolError> {
    let mut content = original.clone();
    if content.all_day || content.anchor().is_none() {
        return Err(ToolError::Clarify);
    }
    for time in [&mut content.start, &mut content.end, &mut content.due]
        .into_iter()
        .flatten()
    {
        *time = AgendaTime::new(
            time.datetime
                .checked_add_signed(delta)
                .ok_or(ToolError::Clarify)?,
        );
    }
    Ok(content)
}
