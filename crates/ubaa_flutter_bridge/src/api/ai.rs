//! 每轮模型请求固定账号代次和接收方，取消信号独立于请求。
pub mod actions;
pub mod business;
pub mod campus;
pub mod cards;
pub mod guide;
pub mod history;
pub mod memory;
pub mod probe;
pub mod recording;
pub mod records;
pub mod sync;
pub mod task;
use super::agenda::models::{BridgeAgendaContent, BridgeAgendaTime};
use super::shared_account::BridgeSharedAccount;
use history::{BridgeAiConversation, Conversation};
use tokio::sync::watch;
use ubaa_ai::{AiError, Assistant};

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum BridgeAiFailure {
    Configuration,
    Authentication,
    SensitiveInput,
    RateLimited,
    Unavailable,
    InvalidResponse,
    IncompleteAgenda,
    AgendaClarify,
    AgendaNotPending,
    AgendaHistory,
    Cancelled,
    History,
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum BridgeAiActivity {
    Campus,
    Classrooms,
    Study,
    Records,
    Guide,
    Memory,
}
impl From<ubaa_ai::Activity> for BridgeAiActivity {
    fn from(value: ubaa_ai::Activity) -> Self {
        match value {
            ubaa_ai::Activity::Campus => Self::Campus,
            ubaa_ai::Activity::Classrooms => Self::Classrooms,
            ubaa_ai::Activity::Study => Self::Study,
            ubaa_ai::Activity::Records => Self::Records,
            ubaa_ai::Activity::Guide => Self::Guide,
            ubaa_ai::Activity::Memory => Self::Memory,
        }
    }
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum BridgeAiPhase {
    Started,
    Completed,
    Failed,
    Saved,
    Forgotten,
    Recalled,
    Skipped,
}
impl From<ubaa_ai::Phase> for BridgeAiPhase {
    fn from(value: ubaa_ai::Phase) -> Self {
        match value {
            ubaa_ai::Phase::Started => Self::Started,
            ubaa_ai::Phase::Completed => Self::Completed,
            ubaa_ai::Phase::Failed => Self::Failed,
            ubaa_ai::Phase::Saved => Self::Saved,
            ubaa_ai::Phase::Forgotten => Self::Forgotten,
            ubaa_ai::Phase::Recalled => Self::Recalled,
            ubaa_ai::Phase::Skipped => Self::Skipped,
        }
    }
}

/// 不发送模型生成的名称、参数、调用标识或结果正文。
#[derive(Debug)]
pub struct BridgeAiEvent {
    pub activity: BridgeAiActivity,
    pub phase: BridgeAiPhase,
}

#[derive(Debug)]
pub struct BridgeAiChunk {
    pub event: Option<BridgeAiEvent>,
    pub text: String,
    pub failure: Option<BridgeAiFailure>,
    pub card: Option<cards::BridgeAiCard>,
}

#[derive(Debug)]
pub struct BridgeAiError {
    pub failure: BridgeAiFailure,
}
impl std::fmt::Display for BridgeAiError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(f, "助手请求未完成：{:?}", self.failure)
    }
}
impl std::error::Error for BridgeAiError {}
impl From<AiError> for BridgeAiError {
    fn from(value: AiError) -> Self {
        Self {
            failure: match value {
                AiError::SensitiveInput => BridgeAiFailure::SensitiveInput,
                AiError::Configuration => BridgeAiFailure::Configuration,
                AiError::Authentication => BridgeAiFailure::Authentication,
                AiError::RateLimited => BridgeAiFailure::RateLimited,
                AiError::Unavailable => BridgeAiFailure::Unavailable,
                AiError::InvalidResponse => BridgeAiFailure::InvalidResponse,
                AiError::IncompleteAgenda => BridgeAiFailure::IncompleteAgenda,
                AiError::History => BridgeAiFailure::History,
                AiError::Cancelled => BridgeAiFailure::Cancelled,
            },
        }
    }
}

#[flutter_rust_bridge::frb(opaque)]
pub struct BridgeAiTurn {
    assistant: Assistant,
    recipient: (String, String, probe::BridgeAiDialect),
    task: std::sync::Mutex<task::Slot>,
    guard: ubaa_core::facade::SharedAccountGuard,
    campus: std::sync::Mutex<Option<campus::PendingCampus>>,
    rooms: std::sync::Mutex<Option<ubaa_ai::ClassroomTool>>,
    memory: std::sync::Mutex<Option<memory::PendingMemory>>,
    record: std::sync::Mutex<Option<ubaa_ai::RecordTool>>,
    actions: std::sync::Mutex<Option<actions::Pending>>,
    business: std::sync::Mutex<Option<business::Proposal>>,
    business_history: std::sync::Mutex<Option<actions::Pending>>,
    cancelled: watch::Sender<bool>,
}

impl BridgeAiTurn {
    /// 创建时绑定已核实的共享账号代次，后续请求不能更换身份。
    /// # Errors
    /// 配置不合法或无法创建模型客户端。
    pub fn open(
        scope: &BridgeSharedAccount,
        base_url: String,
        model: String,
        api_key: String,
        options: Option<probe::BridgeAiProviderOptions>,
    ) -> Result<Self, BridgeAiError> {
        let options = options.unwrap_or_default();
        let mut assistant = Assistant::with_options(&base_url, &model, api_key, options.into())?;
        assistant.bind_account(scope.guard.clone());
        Ok(Self {
            assistant,
            recipient: (base_url, model, options.dialect),
            task: std::sync::Mutex::new(task::Slot::empty()),
            guard: scope.guard.clone(),
            campus: std::sync::Mutex::new(None),
            rooms: std::sync::Mutex::new(None),
            memory: std::sync::Mutex::new(None),
            record: std::sync::Mutex::new(None),
            actions: std::sync::Mutex::new(None),
            business: std::sync::Mutex::new(None),
            business_history: std::sync::Mutex::new(None),
            cancelled: watch::channel(false).0,
        })
    }

    #[flutter_rust_bridge::frb(sync)]
    pub fn cancel(&self) {
        self.cancelled.send_replace(true);
        if let Ok(mut task) = self.task.lock() {
            task.cancel();
        }
        if let Some(tool) = self.rooms.lock().ok().and_then(|mut slot| slot.take()) {
            tool.cancel();
        }
    }

    async fn while_active<T>(
        &self,
        task: impl Future<Output = Result<T, AiError>>,
    ) -> Result<T, BridgeAiError> {
        let mut cancelled = self.cancelled.subscribe();
        tokio::select! {
            biased;
            _ = cancelled.wait_for(|stop| *stop) => Err(AiError::Cancelled.into()),
            result = task => result.map_err(Into::into),
        }
    }

    /// # Errors
    /// 任务被取消、服务不可用或通知未能确定唯一有效的事项。
    pub async fn draft(
        &self,
        notice: String,
        now: BridgeAgendaTime,
    ) -> Result<BridgeAgendaContent, BridgeAiError> {
        let now = now.try_into().map_err(|_| AiError::IncompleteAgenda)?;
        self.while_active(self.assistant.draft(&notice, now))
            .await
            .map(Into::into)
    }

    /// 文本和失败通过同一订阅交付。FRB 的流方法返回值不进入 Dart 消息流。
    pub async fn chat(
        &self,
        prompt: String,
        conversation: &BridgeAiConversation,
        sink: crate::frb_generated::StreamSink<BridgeAiChunk>,
    ) {
        let sink = std::sync::Arc::new(sink);
        let fail = |error: BridgeAiError| {
            let _ = sink.add(BridgeAiChunk {
                event: None,
                text: String::new(),
                failure: Some(error.failure),
                card: None,
            });
        };
        if let Err(error) = self.legacy() {
            return fail(error);
        }
        let agenda = conversation.agenda.try_lock().ok();
        let study = agenda
            .as_deref()
            .and_then(Option::as_ref)
            .map(|session| session.receiver(sink.clone()));
        let campus = self.campus_tool(sink.clone(), study);
        let base = campus.as_ref().unwrap_or(&self.assistant);
        let records = self
            .record
            .lock()
            .ok()
            .and_then(|mut slot| slot.take())
            .map(|tool| base.with_record(tool));
        let base = records.as_ref().unwrap_or(base);
        let actions = self.actions.lock().ok().and_then(|mut slot| {
            slot.as_mut()
                .map(|pending| pending.start(&prompt, agenda.as_deref().and_then(Option::as_ref)))
        });
        let actions = match actions.transpose() {
            Ok(actions) => actions.map(|gate| base.with_actions(gate)),
            Err(error) => return fail(error),
        };
        let events = sink.clone();
        let cancelled = self.cancelled.clone();
        let observed = actions
            .as_ref()
            .unwrap_or(base)
            .with_events(move |activity, phase| {
                !*cancelled.borrow()
                    && events
                        .add(BridgeAiChunk {
                            event: Some(BridgeAiEvent {
                                activity: activity.into(),
                                phase: phase.into(),
                            }),
                            text: String::new(),
                            failure: None,
                            card: None,
                        })
                        .is_ok()
            });
        let assistant = &observed;
        let receive = |text: &str| {
            sink.add(BridgeAiChunk {
                event: None,
                text: text.to_owned(),
                failure: None,
                card: None,
            })
            .is_ok()
        };
        let result = self
            .while_active(async {
                match &conversation.inner {
                    Conversation::Temporary(page) => {
                        assistant.stream_temporary(page, &prompt, receive).await
                    }
                    Conversation::Saved {
                        history,
                        service,
                        id,
                    } => {
                        let memory = self.memory_tool(assistant, &prompt);
                        memory
                            .as_ref()
                            .unwrap_or(assistant)
                            .stream_with_history(history, service, id, &prompt, receive)
                            .await
                    }
                }
            })
            .await;
        if let Err(error) = result {
            fail(error);
        } else if let Some(card) = self.delegated_card() {
            let _ = sink.add(BridgeAiChunk {
                event: None,
                text: String::new(),
                failure: None,
                card: Some(card),
            });
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[tokio::test]
    async fn cancelled_notice_does_not_start_a_model_request() {
        let scope = BridgeSharedAccount::capture(
            std::env::temp_dir().to_string_lossy().into_owned(),
            1,
            false,
        )
        .unwrap();
        let turn = BridgeAiTurn::open(
            &scope,
            "https://example.invalid".into(),
            "示例".into(),
            "demo".into(),
            None,
        )
        .unwrap();
        turn.cancel();
        let result: Result<(), _> = turn
            .while_active(async { panic!("撤销后不应再向模型发送内容") })
            .await;
        assert_eq!(result.unwrap_err().failure, BridgeAiFailure::Cancelled);
    }
}
