//! 空教室搜索。校区由宿主根据用户明确选择绑定，不使用模型猜测的校区编号。
pub use ubaa_tools::classrooms::{
    Answer, Campus, Continuity, Day, QueryError, Room, Section, StudyRequest,
};

use futures_util::{
    FutureExt,
    future::{AbortHandle, Abortable, Either, Shared, select},
};
use rig_core::{
    completion::ToolAnnotations,
    tool::{Tool, ToolContext, ToolExecutionError},
};
use std::future::{Pending, pending};
use std::sync::Arc;
use ubaa_core::facade::{
    AgendaTime, SharedAccountGuard, UbaaClient, UbaaError, with_operation_control,
};

/// 仅供本轮注册。克隆共享同一撤销信号，不关闭宿主的学校客户端。
#[derive(Clone)]
pub struct ClassroomTool {
    client: Arc<UbaaClient>,
    account: SharedAccountGuard,
    campus: Option<Campus>,
    now: AgendaTime,
    card: Option<Arc<dyn Fn(Answer) -> bool + Send + Sync>>,
    stop: AbortHandle,
    cancelled: Shared<Abortable<Pending<()>>>,
}
impl ClassroomTool {
    /// 校区只接受本轮明确选择或宿主已有的合法选择。无选择传 `None`。
    ///
    /// # Errors
    /// 客户端尚未绑定共享账号时拒绝注册。
    pub fn new(
        client: Arc<UbaaClient>,
        campus: Option<Campus>,
        now: AgendaTime,
    ) -> Result<Self, QueryError> {
        let account = client.shared_account_guard().ok_or(QueryError::Cancelled)?;
        let (stop, registration) = AbortHandle::new_pair();
        Ok(Self {
            client,
            account,
            campus,
            now,
            card: None,
            stop,
            cancelled: Abortable::new(pending(), registration).shared(),
        })
    }
    /// 在本轮账号仍有效时同步投递精简的空教室卡片。接收方关闭即停止本轮。
    #[must_use]
    pub fn with_card(mut self, receive: impl Fn(Answer) -> bool + Send + Sync + 'static) -> Self {
        self.card = Some(Arc::new(receive));
        self
    }

    /// 立即停止等待，并阻止本轮后续读取。
    pub fn cancel(&self) {
        self.stop.abort();
    }

    pub(super) fn is_cancelled(&self) -> bool {
        self.stop.is_aborted()
    }

    pub(super) fn check(&self) -> Result<(), QueryError> {
        if self.is_cancelled() {
            return Err(QueryError::Cancelled);
        }
        self.account.check().map_err(|_| QueryError::Cancelled)
    }

    /// 仅向 Core 查询一个校区的一天，按节次在本地筛选。
    ///
    /// # Errors
    /// 日期或时段无效、账号失效、操作已取消或 Core 未提供成功结果。
    pub async fn search(&self, request: StudyRequest) -> Result<Answer, QueryError> {
        self.check()?;
        let Some(campus) = self.campus else {
            return Ok(Answer::NeedCampus);
        };
        let stop = self.stop.clone();
        let read = with_operation_control(
            move || {
                if stop.is_aborted() {
                    Err(UbaaError::invalid_input("查询已撤销"))
                } else {
                    Ok(())
                }
            },
            ubaa_tools::classrooms::search(&self.client, campus, self.now, request),
        );
        let Either::Right((result, _)) = select(self.cancelled.clone(), std::pin::pin!(read)).await
        else {
            return Err(QueryError::Cancelled);
        };
        self.check()?;
        result
    }
}
impl Tool for ClassroomTool {
    const NAME: &'static str = "find_study_classrooms";
    type Args = StudyRequest;
    type Output = Answer;
    type Error = QueryError;
    fn parameters(&self) -> serde_json::Value {
        schemars::schema_for!(StudyRequest).to_value()
    }
    fn annotations(&self) -> ToolAnnotations {
        ToolAnnotations::default().with_read_only(true)
    }
    fn description(&self) -> String {
        let scope = match self.campus {
            None => "未选校区，请先询问用户选择学院路、沙河或杭州",
            Some(Campus::Xueyuanlu) => "已选学院路",
            Some(Campus::Shahe) => "已选沙河",
            Some(Campus::Hangzhou) => "已选杭州",
        };
        format!(
            "按北京时间查指定日期自习空教室。{scope}。校区不符时请用户切换。\
             下周三用 next_week=3，下午可按第6至10节（840至1095分钟）查询。\
             仅引用返回的节次，课间开放未知，不可把候选说成连续可用。\
             partial 表示部分记录缺失或无法按校历解释，more 表示还有匹配教室。"
        )
    }
    fn map_error(&self, error: QueryError) -> ToolExecutionError {
        match error {
            QueryError::Cancelled => ToolExecutionError::cancelled(error.to_string()),
            QueryError::InvalidRequest => ToolExecutionError::invalid_args(error.to_string()),
            QueryError::Unavailable => ToolExecutionError::other(error.to_string()),
        }
    }
    async fn call(&self, _: &mut ToolContext, args: StudyRequest) -> Result<Answer, QueryError> {
        let answer = self.search(args).await?;
        if let Some(card) = &self.card {
            let delivered = self
                .account
                .with_current(|| !self.stop.is_aborted() && card(answer.clone()))
                .map_err(|_| QueryError::Cancelled)?;
            if !delivered {
                return Err(QueryError::Cancelled);
            }
            self.check()?;
        }
        Ok(answer)
    }
}
