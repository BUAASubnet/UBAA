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

    pub(super) fn finish(&mut self, result: Result<&ToolOutput, &ToolError>) {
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
        if !coverage.missing_sources.is_empty() {
            parts.push("部分来源暂不可用".into());
        } else if coverage.state == CoverageState::Empty {
            parts.push("没有符合条件的结果".into());
        }
        if coverage.stale {
            parts.push("使用旧缓存".into());
        }
    }
    if let Some(data) = &output.data
        && let Some(items) = data["items"].as_array()
        && !items.is_empty()
    {
        let count = items.len();
        parts.push(match data["total_count"].as_u64() {
            Some(total) if total > count as u64 => format!("返回 {count} 条（共 {total} 条）"),
            _ if output.coverage.as_ref().is_some_and(|info| info.has_more) => {
                format!("返回 {count} 条，还有更多")
            }
            _ => format!("返回 {count} 条"),
        });
    }
    if parts.is_empty() {
        "已完成".into()
    } else {
        parts.join("，")
    }
}

#[test]
fn pagination_is_not_a_source_failure() {
    use crate::agent::protocol::Coverage;
    let mut output = ToolOutput::ok(serde_json::json!({"items":[1,2],"total_count":5}));
    output.coverage = Some(Coverage {
        state: CoverageState::Partial,
        missing_sources: vec![],
        stale: false,
        truncated: true,
        has_more: true,
        next_page: std::num::NonZeroU32::new(2),
    });
    assert_eq!(overview(&output), "返回 2 条（共 5 条）");
    output.data = Some(serde_json::json!({"items":[1,2]}));
    assert_eq!(overview(&output), "返回 2 条，还有更多");
    output.data = Some(serde_json::json!({"items":[1,2],"total_count":5}));
    let info = output.coverage.as_mut().unwrap();
    info.missing_sources.push("courses".into());
    info.stale = true;
    assert_eq!(
        overview(&output),
        "部分来源暂不可用，使用旧缓存，返回 2 条（共 5 条）"
    );
}
