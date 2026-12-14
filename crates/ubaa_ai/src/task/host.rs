//! 单任务步进器。模型只能交付查询和提议，宿主只能执行策略签发的当前步骤。
use super::{
    Decision, Limits, ModelTask, ReadQuery, ReadReply, ReadRequest, TaskError, TaskUsage,
    VerifiedReceipt,
    policy::{Access, Policy, ReadSummary, Reply, Step, Stop},
};
use crate::{Assistant, HistoryTurn};
use chrono::NaiveDateTime;
use rig_core::message::Message;

/// 同批初读可以并发。工具结果均按标准 `ReAct` 交回模型完成分析、规划或自然语言回答。
#[derive(Debug, PartialEq, Eq)]
pub enum Dispatch {
    Local(super::local::Command),
    Message(String),
    Read(Vec<ReadRequest>),
    /// 先展示 `TaskHost::delivery` 的最新快照，再用 `TaskHost::next` 继续。
    ReadProgress,
    Action(Step),
}

/// 卡片只含已获准的结构化事实。跨来源的比较以最后一批初读后的策略结论为准。
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct Delivery {
    pub cards: Vec<ReadCard>,
    pub summary: ReadSummary,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct ReadCard {
    pub source: ReadQuery,
    pub data: ReadReply,
}

/// 固定本轮直接输入、校园时间和权限。
pub struct TaskHost {
    pub(super) model: ModelTask,
    pub(super) question: String,
    pub(super) now: NaiveDateTime,
    initial: Access,
    policy: Option<Policy>,
    pub(super) tainted: bool,
    pending: Vec<ReadRequest>,
    delivery: Delivery,
}

impl TaskHost {
    /// # Errors
    /// 模型配置、账号或用户输入不能用于本轮任务。
    pub fn new(
        assistant: &Assistant,
        question: &str,
        now: NaiveDateTime,
        access: Access,
        limits: Limits,
    ) -> Result<Self, TaskError> {
        Self::with_history(assistant, question, now, access, limits, None)
    }

    pub(super) fn with_history(
        assistant: &Assistant,
        question: &str,
        now: NaiveDateTime,
        access: Access,
        limits: Limits,
        history: Option<HistoryTurn>,
    ) -> Result<Self, TaskError> {
        let (model, tainted) =
            ModelTask::with_history(assistant, question, now, limits, history, access.catalog)?;
        Ok(Self {
            model,
            question: question.to_owned(),
            now,
            initial: access,
            policy: None,
            tainted,
            pending: vec![],
            delivery: Delivery::default(),
        })
    }

    pub(super) fn with_prior_messages(
        assistant: &Assistant,
        question: &str,
        now: NaiveDateTime,
        access: Access,
        limits: Limits,
        prior_messages: Vec<Message>,
    ) -> Result<Self, TaskError> {
        let model = ModelTask::with_prior_messages(
            assistant,
            question,
            now,
            limits,
            access.catalog,
            prior_messages,
        )?;
        Ok(Self {
            model,
            question: question.to_owned(),
            now,
            initial: access,
            policy: None,
            tainted: false,
            pending: vec![],
            delivery: Delivery::default(),
        })
    }

    pub fn taint(&mut self) {
        self.tainted = true;
        if let Some(turn) = &mut self.model.history {
            turn.taint();
        }
    }

    pub(super) fn invalidate(&mut self) {
        if let Some(policy) = &mut self.policy {
            policy.invalidate();
        }
    }

    pub(super) fn abort_pending_reads(&mut self) {
        self.pending.clear();
        if let Some(policy) = &mut self.policy {
            policy.abort_reads();
        }
    }

    pub(super) fn abort_pending_action(&mut self) {
        if let Some(policy) = &mut self.policy {
            policy.abort_pending();
        }
    }

    pub fn cancel(&mut self) {
        self.model.cancel();
        self.pending.clear();
        self.delivery = Delivery::default();
        if let Some(policy) = &mut self.policy {
            policy.cancel();
        }
    }

    fn authorized(&mut self, access: Access) -> bool {
        if access.enabled && access == self.initial {
            return true;
        }
        // 账号、接收方或授权切换后，不向新上下文交付原初读卡和回执。
        self.cancel();
        self.policy = None;
        false
    }

    #[must_use]
    pub fn usage(&self) -> TaskUsage {
        self.model.usage()
    }

    #[must_use]
    pub fn receipts(&self) -> &[VerifiedReceipt] {
        self.policy.as_ref().map_or(&[], Policy::receipts)
    }

    /// 每批初读验收后的全部来源卡片，不混入写前复查和订单详情。
    #[must_use]
    pub fn delivery(&self) -> &Delivery {
        &self.delivery
    }

    /// 启动本轮或在展示初读进度后继续。
    ///
    /// # Errors
    /// 模型失败、请求超限，或上次交接还没有结束。
    pub async fn next(&mut self, access: Access) -> Result<Dispatch, TaskError> {
        if !self.authorized(access) {
            return Ok(Dispatch::Action(Step::Stop(Stop::Denied)));
        }
        let decision = self.model.next().await?;
        let policy = self
            .policy
            .get_or_insert_with(|| Policy::new(self.now, self.initial));
        policy.bind(&self.model.plan);
        Ok(match decision {
            Decision::Local(command) => Dispatch::Local(command),
            Decision::Read(batch) => match policy.begin_reads(&batch, access) {
                Ok(()) => {
                    self.pending.clone_from(&batch);
                    Dispatch::Read(batch)
                }
                Err(reason) => Dispatch::Action(Step::Stop(reason)),
            },
            Decision::Propose { proposal, .. } => {
                Dispatch::Action(policy.propose(proposal, access))
            }
            Decision::Answer(message) => Dispatch::Message(message),
        })
    }

    /// 核对本批回复并交付快照，随后交回模型继续分析、规划或回答。
    ///
    /// # Errors
    /// 本批回复无法与已授权查询对应，或模型不能接收本批结果。
    pub fn resume_reads(
        &mut self,
        replies: Vec<ReadReply>,
        access: Access,
    ) -> Result<Dispatch, TaskError> {
        if !self.authorized(access) {
            return Ok(Dispatch::Action(Step::Stop(Stop::Denied)));
        }
        let policy = self.policy.as_mut().ok_or(TaskError::InvalidReply)?;
        if let Err(reason) = policy.finish_reads(&replies, access) {
            self.cancel();
            return Ok(Dispatch::Action(Step::Stop(reason)));
        }
        let cards = self
            .pending
            .drain(..)
            .map(|req| {
                let data = replies
                    .iter()
                    .find(|r| r.id == req.id)
                    .ok_or(TaskError::InvalidReply)?;
                Ok(ReadCard {
                    source: req.query,
                    data: data.clone(),
                })
            })
            .collect::<Result<Vec<_>, TaskError>>()?;
        self.model.resume_reads(replies)?;
        self.delivery.cards.extend(cards);
        self.delivery.summary = policy.summary();
        Ok(Dispatch::ReadProgress)
    }

    /// 换代只允许核对原提交。核对沿用原策略快照，后继许可不交付。
    pub(super) fn verify_original(&mut self, id: u32, reply: Reply) -> Step {
        let step = self.reply(id, reply, self.initial);
        self.cancel();
        step
    }

    /// 选择、确认、复查、提交和查单的回复均绑定本任务当前步骤号。
    #[must_use]
    pub fn reply(&mut self, id: u32, reply: Reply, access: Access) -> Step {
        if self.policy.is_some() && !self.authorized(access) {
            return Step::Stop(Stop::Denied);
        }
        self.policy
            .as_mut()
            .map_or(Step::Ignored, |p| p.reply(id, reply, access))
    }
}
