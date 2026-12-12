//! 每轮订阅只交付封闭枚举，不交付模型指定的工具名、调用编号、入参或输出。
use crate::{AiError, Assistant, tools::TurnGuard};
use std::sync::Arc;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Activity {
    Campus,
    Classrooms,
    Study,
    Records,
    Guide,
    Memory,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Phase {
    Started,
    /// Rig 已收到结果，不表示业务提交或记忆写入成功。
    Completed,
    Failed,
    Saved,
    Forgotten,
    Recalled,
    Skipped,
}

pub(crate) type Events = Arc<dyn Fn(Activity, Phase) -> bool + Send + Sync>;

impl Assistant {
    /// 监听当前聊天订阅，接收方离开后停止调用。
    #[must_use]
    pub fn with_events(
        &self,
        receive: impl Fn(Activity, Phase) -> bool + Send + Sync + 'static,
    ) -> Self {
        Self {
            events: Some(Arc::new(receive)),
            ..self.clone()
        }
    }
}

impl TurnGuard {
    pub(crate) fn tool_event(&self, name: &str, phase: Phase) -> Result<(), AiError> {
        use rig_core::tool::Tool;
        let tool = match name {
            crate::CampusTool::NAME => Activity::Campus,
            crate::ClassroomTool::NAME => Activity::Classrooms,
            crate::study::StudyTool::NAME => Activity::Study,
            crate::RecordTool::NAME => Activity::Records,
            crate::records::guide::NAME => Activity::Guide,
            crate::memory_tools::NAME => Activity::Memory,
            _ => return self.check(),
        };
        self.event(tool, phase)
    }
    pub(crate) fn event(&self, tool: Activity, phase: Phase) -> Result<(), AiError> {
        self.check()?;
        if self.events.as_ref().is_some_and(|send| !send(tool, phase)) {
            return Err(AiError::Cancelled);
        }
        Ok(())
    }
}
