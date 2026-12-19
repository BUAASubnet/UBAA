use super::unique;
use crate::agent::protocol::{CoverageState, ErrorCode, Status, ToolError, ToolOutput};

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum ToolStepState {
    Running,
    Done,
    Failed,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct ToolStep {
    pub step_id: u64,
    pub title: String,
    pub summary: Option<String>,
    pub state: ToolStepState,
    pub detail: Option<String>,
}

impl ToolStep {
    pub(super) fn running(title: &str, summary: Option<String>) -> Self {
        Self {
            step_id: unique(),
            title: title.into(),
            summary,
            state: ToolStepState::Running,
            detail: None,
        }
    }

    pub(super) fn finish(&mut self, result: &Result<ToolOutput, ToolError>) {
        self.state = ToolStepState::Failed;
        self.detail = Some(match result {
            Err(error) => match error.code {
                ErrorCode::InvalidArgs => "请检查查询条件",
                ErrorCode::StaleRef => "对象已失效，请重新查询",
                ErrorCode::AuthRequired => "请重新登录",
                ErrorCode::Ineligible => "当前无法办理",
                ErrorCode::Unsupported => "暂不支持此操作",
                ErrorCode::Unavailable => "暂时无法获取结果",
            }
            .into(),
            Ok(output) => match output.status {
                Status::Ok => {
                    self.state = ToolStepState::Done;
                    overview(output)
                }
                Status::PendingApproval => {
                    self.state = ToolStepState::Done;
                    "等待审批".into()
                }
                Status::Unknown => "结果未知，请核对回执".into(),
                Status::Declined => "已取消".into(),
                Status::Error => "操作未完成".into(),
            },
        });
    }
}

fn overview(output: &ToolOutput) -> String {
    let mut parts = Vec::new();
    if let Some(coverage) = &output.coverage {
        match coverage.state {
            CoverageState::Empty => parts.push("没有符合条件的结果".into()),
            CoverageState::Partial => parts.push("仅显示部分结果".into()),
            CoverageState::Complete => (),
        }
        if coverage.stale {
            parts.push("缓存已过期".into());
        }
    }
    if let Some(items) = output
        .data
        .as_ref()
        .and_then(|data| data["items"].as_array())
        && !items.is_empty()
    {
        parts.push(format!("返回 {} 条结果", items.len()));
    }
    if parts.is_empty() {
        "已完成".into()
    } else {
        parts.join("，")
    }
}
