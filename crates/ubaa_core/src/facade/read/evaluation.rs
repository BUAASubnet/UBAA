//! 评教安全课程投影读取入口。

use crate::domain::{EvaluationCoursesResponse, ReadonlyFeature};

use super::super::client::UbaaClient;
use super::super::types::{Operation, RoutedResult};

impl UbaaClient {
    /// 通过当前评教路线策略查询安全课程投影。
    ///
    /// # Errors
    ///
    /// 路线解析、会话校验、上游请求或响应解析失败时返回错误。
    pub async fn evaluation_all(&self) -> RoutedResult<EvaluationCoursesResponse> {
        let resolution = self
            .resolve_operation(Operation::Feature(ReadonlyFeature::Evaluation))
            .await?;
        let (resolution, result) = crate::facade::routing::read_with_fallback!(
            self,
            resolution,
            crate::features::evaluation::get_all(&mut self.runtime_for(resolution.mode)).await
        );
        self.finish_routed(resolution, result)
    }
}
