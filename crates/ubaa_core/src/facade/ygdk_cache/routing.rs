//! 切换路线时重新取得阳光打卡的分类和凭据。
use super::UbaaClient;
use crate::connection::RouteResolution;
use crate::domain::YgdkRecordsPage;
use crate::error::{Result, UbaaError};
use crate::features::ygdk::{self, YgdkOverviewContext};

impl UbaaClient {
    pub(super) async fn ygdk_records_context(
        &self,
        resolution: crate::connection::RouteResolution,
    ) -> (
        crate::connection::RouteResolution,
        crate::error::Result<crate::features::ygdk::YgdkOverviewContext>,
    ) {
        crate::facade::routing::read_with_fallback!(
            self,
            resolution,
            ygdk::get_overview_context(&mut self.runtime_for(resolution.mode)).await
        )
    }
    pub(super) async fn ygdk_records_page(
        &self,
        resolution: RouteResolution,
        context: &YgdkOverviewContext,
        page: i32,
        size: i32,
    ) -> (RouteResolution, Result<(YgdkRecordsPage, bool)>) {
        let initial_route = resolution.mode;
        crate::facade::routing::read_with_fallback!(self, resolution, {
            let mut runtime = self.runtime_for(resolution.mode);
            if resolution.mode == initial_route {
                ygdk::get_records_in_context(&mut runtime, context, page, size).await
            } else {
                match ygdk::get_overview_context(&mut runtime).await {
                    Ok(next) if next.overview.classify_id == context.overview.classify_id => {
                        ygdk::get_records_in_context(&mut runtime, &next, page, size).await
                    }
                    Ok(_) => Err(UbaaError::upstream_changed(
                        "阳光打卡分类已变化，请刷新概览",
                    )),
                    Err(error) => Err(error),
                }
            }
        })
    }
}
