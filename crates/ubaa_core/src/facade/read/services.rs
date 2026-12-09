//! 用户、博雅、研讨室、评教、图书馆与阳光打卡只读入口。

use crate::facade::routing::read_with_fallback;

use crate::cache::{
    CacheCompleteness, CacheObservation, CachePayload, CacheQuery, CacheScope, CacheWriteMode,
    CachedBykcChosen, CachedDisplayProfile, CachedMaskedProfile, CachedYgdkOverview,
};
use crate::domain::{
    BykcChosenCourse, BykcCourse, BykcCoursePage, BykcStatistics, BykcUserProfile, CgyyDayInfo,
    CgyyLockCode, CgyyOrder, CgyyOrdersPage, CgyyPurposeSource, CgyyPurposeType, CgyyPurposeTypes,
    CgyyVenueSite, ConnectionMode, LibBookArea, LibBookAreaDetail, LibBookAreaSchedule,
    LibBookBookingsPage, LibBookLibrary, LibBookSeat, ReadonlyFeature, UserProfile, YgdkOverview,
    YgdkRecordsPage,
};
use crate::features::user;

use super::super::client::UbaaClient;
use super::super::home_cache::ygdk;
use super::super::routing::{invalid_input, routed_error};
use super::super::types::{CallerPinned, Operation, RoutedResult};

fn confirms_cgyy_purposes(
    result: &crate::error::Result<(Vec<CgyyPurposeType>, CgyyPurposeSource)>,
) -> bool {
    result
        .as_ref()
        .is_ok_and(|(_, source)| *source == CgyyPurposeSource::Upstream)
}

impl UbaaClient {
    /// 通过默认路线策略获取用户中心资料。
    ///
    /// # Errors
    ///
    /// 路线解析、会话校验、上游请求或响应解析失败时返回错误。
    pub async fn get_user_info(&self) -> RoutedResult<UserProfile> {
        let resolution = self.resolve_operation(Operation::User).await?;
        let fence = self.repository.begin_fence().ok().flatten();
        let (resolution, result) = crate::facade::routing::read_with_fallback!(self, resolution, {
            let mut runtime = self.runtime_for(resolution.mode);
            let mut clear_workflow = || ();
            user::get_user_info(&mut runtime, &mut clear_workflow).await
        });
        let routed = self.finish_routed(resolution, result)?;
        self.persist_read_cache(
            fence.as_ref(),
            routed.resolution.mode,
            CacheQuery::DisplayProfile,
            CachePayload::DisplayProfile(CachedDisplayProfile::from_profile(&routed.data)),
            CacheCompleteness::Complete,
        );
        self.persist_read_cache(
            fence.as_ref(),
            routed.resolution.mode,
            CacheQuery::MaskedProfile,
            CachePayload::MaskedProfile(CachedMaskedProfile::from_profile(&routed.data)),
            CacheCompleteness::Complete,
        );
        Ok(routed)
    }

    /// 查询博雅用户资料。
    ///
    /// # Errors
    ///
    /// 路线解析、会话校验、上游请求或响应解析失败时返回错误。
    pub async fn bykc_profile(&self) -> RoutedResult<BykcUserProfile> {
        let resolution = self
            .resolve_operation(Operation::Feature(ReadonlyFeature::Bykc))
            .await?;
        let fence = self.repository.begin_fence().ok().flatten();
        let (resolution, result) = crate::facade::routing::read_with_fallback!(
            self,
            resolution,
            crate::features::bykc::get_profile(&mut self.runtime_for(resolution.mode)).await
        );
        let routed = self.finish_routed(resolution, result)?;
        self.persist_read_cache(
            fence.as_ref(),
            routed.resolution.mode,
            CacheQuery::BykcProfile,
            CachePayload::BykcProfile(routed.data.clone()),
            CacheCompleteness::Complete,
        );
        Ok(routed)
    }

    /// 查询博雅课程分页。
    ///
    /// # Errors
    ///
    /// 参数无效，或路线解析、会话校验、上游请求或响应解析失败时返回错误。
    pub async fn bykc_courses(
        &self,
        page: i32,
        size: i32,
        all: bool,
    ) -> RoutedResult<BykcCoursePage> {
        let resolution = self
            .resolve_operation(Operation::Feature(ReadonlyFeature::Bykc))
            .await?;
        if page <= 0 || size <= 0 {
            return Err(routed_error(
                invalid_input("页码和每页数量必须为正数"),
                resolution,
            ));
        }
        let fence = self.repository.begin_fence().ok().flatten();
        let (resolution, result) = crate::facade::routing::read_with_fallback!(
            self,
            resolution,
            crate::features::bykc::get_courses(
                &mut self.runtime_for(resolution.mode),
                page,
                size,
                all
            )
            .await
        );
        let routed = self.finish_routed(resolution, result)?;
        self.persist_read_cache(
            fence.as_ref(),
            routed.resolution.mode,
            CacheQuery::BykcCourses { page, size, all },
            CachePayload::BykcCourses(routed.data.clone().into()),
            if routed.data.complete {
                CacheCompleteness::Complete
            } else {
                CacheCompleteness::Partial
            },
        );
        Ok(routed)
    }

    /// 查询博雅课程详情。
    ///
    /// # Errors
    ///
    /// 参数无效，或路线解析、会话校验、上游请求或响应解析失败时返回错误。
    pub async fn bykc_course_detail(&self, id: i64) -> RoutedResult<BykcCourse> {
        let resolution = self
            .resolve_operation(Operation::Feature(ReadonlyFeature::Bykc))
            .await?;
        if id <= 0 {
            return Err(routed_error(
                invalid_input("课程标识必须为正数"),
                resolution,
            ));
        }
        let fence = self.repository.begin_fence().ok().flatten();
        let (resolution, result) = crate::facade::routing::read_with_fallback!(
            self,
            resolution,
            crate::features::bykc::get_course_detail(&mut self.runtime_for(resolution.mode), id)
                .await
        );
        let routed = self.finish_routed(resolution, result)?;
        if let Some(fence) = &fence {
            let now = chrono::Utc::now().timestamp();
            let _ = self.repository.modify_with_fence(
                fence,
                &CacheScope {
                    route: routed.resolution.mode,
                    query: CacheQuery::BykcDetail { course_id: id },
                },
                CacheObservation { source_at: now, attempted_at: now },
                CacheWriteMode::ReplaceComplete,
                |previous| {
                    let has_supplement = previous.is_some_and(|record| {
                        matches!(&record.payload, CachePayload::BykcDetail(detail) if detail.supplement.is_some())
                    });
                    Ok((!has_supplement).then(|| CachePayload::BykcDetail(routed.data.clone().into())))
                },
            );
        }
        Ok(routed)
    }

    /// 查询博雅已选课程。
    ///
    /// # Errors
    ///
    /// 路线解析、会话校验、上游请求或响应解析失败时返回错误。
    pub async fn bykc_chosen_courses(&self) -> RoutedResult<Vec<BykcChosenCourse>> {
        let resolution = self
            .resolve_operation(Operation::Feature(ReadonlyFeature::Bykc))
            .await?;
        let fence = self.repository.begin_fence().ok().flatten();
        let (resolution, result) = crate::facade::routing::read_with_fallback!(
            self,
            resolution,
            crate::features::bykc::get_chosen_courses_observed(
                &mut self.runtime_for(resolution.mode)
            )
            .await
        );
        let routed = self.finish_routed(resolution, result)?;
        let (semester_start, semester_end, courses) = routed.data;
        if !semester_start.trim().is_empty() && !semester_end.trim().is_empty() {
            self.persist_read_cache(
                fence.as_ref(),
                routed.resolution.mode,
                CacheQuery::BykcChosen,
                CachePayload::BykcChosen(CachedBykcChosen {
                    semester_start,
                    semester_end,
                    courses: courses.iter().cloned().map(Into::into).collect(),
                }),
                CacheCompleteness::Complete,
            );
        }
        Ok(super::super::types::Routed {
            data: courses,
            resolution: routed.resolution,
        })
    }

    /// 查询博雅修读统计。
    ///
    /// # Errors
    ///
    /// 路线解析、会话校验、上游请求或响应解析失败时返回错误。
    pub async fn bykc_statistics(&self) -> RoutedResult<BykcStatistics> {
        let resolution = self
            .resolve_operation(Operation::Feature(ReadonlyFeature::Bykc))
            .await?;
        let fence = self.repository.begin_fence().ok().flatten();
        let (resolution, result) = crate::facade::routing::read_with_fallback!(
            self,
            resolution,
            crate::features::bykc::get_statistics(&mut self.runtime_for(resolution.mode)).await
        );
        let routed = self.finish_routed(resolution, result)?;
        self.persist_read_cache(
            fence.as_ref(),
            routed.resolution.mode,
            CacheQuery::BykcStatistics,
            CachePayload::BykcStatistics(routed.data.clone()),
            CacheCompleteness::Complete,
        );
        Ok(routed)
    }

    /// 查询研讨室站点。
    ///
    /// # Errors
    ///
    /// 路线解析、会话校验、上游请求或响应解析失败时返回错误。
    pub async fn cgyy_sites(&self) -> RoutedResult<Vec<CgyyVenueSite>> {
        self.cgyy_sites_observed()
            .await
            .map(|routed| super::super::types::Routed {
                data: routed.data.0,
                resolution: routed.resolution,
            })
    }

    /// 返回研讨室场地及列表是否完整。
    ///
    /// # Errors
    /// 路线、认证或列表结构无效时返回原读取错误。
    pub async fn cgyy_sites_observed(&self) -> RoutedResult<(Vec<CgyyVenueSite>, bool)> {
        let resolution = self
            .resolve_operation(Operation::Feature(ReadonlyFeature::Cgyy))
            .await?;
        Self::log_cgyy_route(resolution, "sites.list");
        let fence = self.repository.begin_fence().ok().flatten();
        let (resolution, result) = crate::facade::routing::read_with_fallback!(
            self,
            resolution,
            crate::features::cgyy::get_sites_observed(&mut self.runtime_for(resolution.mode)).await
        );
        let (data, complete) = self.finish_routed(resolution, result)?.data;
        let routed = super::super::types::Routed { data, resolution };
        self.persist_read_cache(
            fence.as_ref(),
            routed.resolution.mode,
            CacheQuery::CgyySites,
            CachePayload::CgyySites(routed.data.clone()),
            if complete {
                CacheCompleteness::Complete
            } else {
                CacheCompleteness::Partial
            },
        );
        Ok(super::super::types::Routed {
            data: (routed.data, complete),
            resolution,
        })
    }

    /// 查询研讨室用途类型。
    ///
    /// # Errors
    ///
    /// 路线解析、会话校验、上游请求或响应解析失败时返回错误。
    pub async fn cgyy_purpose_types(&self) -> RoutedResult<Vec<CgyyPurposeType>> {
        self.cgyy_purpose_types_diagnostics()
            .await
            .map(|routed| super::super::types::Routed {
                data: routed.data.items,
                resolution: routed.resolution,
            })
    }

    /// 查询研讨室用途并保留上游或静态回退来源诊断。
    ///
    /// # Errors
    ///
    /// 路线解析、会话校验、上游请求或响应解析失败时返回错误。
    pub async fn cgyy_purpose_types_diagnostics(&self) -> RoutedResult<CgyyPurposeTypes> {
        let resolution = self
            .resolve_operation(Operation::Feature(ReadonlyFeature::Cgyy))
            .await?;
        Self::log_cgyy_route(resolution, "purposes.list");
        let fence = self.repository.begin_fence().ok().flatten();
        let (resolution, result) = crate::facade::routing::read_with_fallback!(
            self,
            resolution,
            confirms_cgyy_purposes,
            crate::features::cgyy::get_purpose_types_with_source(
                &mut self.runtime_for(resolution.mode)
            )
            .await
        );
        let routed = self.finish_routed(
            resolution,
            result.map(|(items, source)| CgyyPurposeTypes { items, source }),
        )?;
        let completeness = if routed.data.source == CgyyPurposeSource::Upstream {
            CacheCompleteness::Complete
        } else {
            CacheCompleteness::Partial
        };
        self.persist_read_cache(
            fence.as_ref(),
            routed.resolution.mode,
            CacheQuery::CgyyPurposes,
            CachePayload::CgyyPurposes(routed.data.clone()),
            completeness,
        );
        Ok(routed)
    }

    /// 查询研讨室日期可用性。
    ///
    /// # Errors
    ///
    /// 参数无效，或路线解析、会话校验、上游请求或响应解析失败时返回错误。
    pub async fn cgyy_day_info(&self, site_id: i32, date: &str) -> RoutedResult<CgyyDayInfo> {
        let resolution = self
            .resolve_operation(Operation::Feature(ReadonlyFeature::Cgyy))
            .await?;
        Self::log_cgyy_route(resolution, "day.info");
        if site_id <= 0 || date.trim().is_empty() {
            return Err(routed_error(
                invalid_input("研讨室站点和日期不能为空"),
                resolution,
            ));
        }
        let (resolution, result) = crate::facade::routing::read_with_fallback!(
            self,
            resolution,
            crate::features::cgyy::get_day_info(
                &mut self.runtime_for(resolution.mode),
                site_id,
                date
            )
            .await
        );
        self.finish_routed(resolution, result)
    }

    /// 查询我的研讨室订单。
    ///
    /// # Errors
    ///
    /// 参数无效，或路线解析、会话校验、上游请求或响应解析失败时返回错误。
    pub async fn cgyy_orders(&self, page: i32, size: i32) -> RoutedResult<CgyyOrdersPage> {
        let resolution = self
            .resolve_operation(Operation::Feature(ReadonlyFeature::Cgyy))
            .await?;
        Self::log_cgyy_route(resolution, "orders.list");
        if page < 0 || size <= 0 {
            return Err(routed_error(invalid_input("分页参数无效"), resolution));
        }
        let fence = self.repository.begin_fence().ok().flatten();
        let (resolution, result) = crate::facade::routing::read_with_fallback!(
            self,
            resolution,
            crate::features::cgyy::get_orders_observed(
                &mut self.runtime_for(resolution.mode),
                page,
                size
            )
            .await
        );
        let (data, observed) = self.finish_routed(resolution, result)?.data;
        let completeness = if observed {
            CacheCompleteness::Complete
        } else {
            CacheCompleteness::Partial
        };
        let routed = super::super::types::Routed { data, resolution };
        self.persist_read_cache(
            fence.as_ref(),
            routed.resolution.mode,
            CacheQuery::CgyyOrders { page, size },
            CachePayload::CgyyOrders(routed.data.clone().into()),
            completeness,
        );
        Ok(routed)
    }

    /// 查询杭州校区空间预约（hzsm）场馆站点。
    ///
    /// 复用研讨室的路线策略；杭州主机暂只验证直连，`WebVPN` 路线由 feature 直接返回
    /// `unsupported` 且不发请求，因此不走 Auto 回退，避免把杭州失败记到北航 `WebVPN` 健康度上。
    ///
    /// # Errors
    ///
    /// 路线解析、非直连路线、会话校验、上游请求或响应解析失败时返回错误。
    pub async fn hangzhou_cgyy_sites(&self) -> RoutedResult<Vec<CgyyVenueSite>> {
        let resolution = self.resolve_operation(Operation::HangzhouCgyy).await?;
        Self::log_cgyy_route(resolution, "hangzhou.sites.list");
        let (resolution, result) = read_with_fallback!(
            self,
            resolution,
            Operation::HangzhouCgyy => crate::features::cgyy::get_hangzhou_sites(&mut self.runtime_for(resolution.mode)).await
        );
        self.finish_routed(resolution, result)
    }

    /// 查询杭州校区空间预约（hzsm）我的预约；路线语义同 [`Self::hangzhou_cgyy_sites`]。
    ///
    /// # Errors
    ///
    /// 路线解析、参数无效、非直连路线、会话校验、上游请求或响应解析失败时返回错误。
    pub async fn hangzhou_cgyy_orders(&self, page: i32, size: i32) -> RoutedResult<CgyyOrdersPage> {
        let resolution = self.resolve_operation(Operation::HangzhouCgyy).await?;
        Self::log_cgyy_route(resolution, "hangzhou.orders.list");
        if page < 0 || size <= 0 {
            return Err(routed_error(invalid_input("分页参数无效"), resolution));
        }
        let (resolution, result) = read_with_fallback!(
            self,
            resolution,
            Operation::HangzhouCgyy => crate::features::cgyy::get_hangzhou_orders(
                &mut self.runtime_for(resolution.mode),
                page,
                size,
            )
            .await
        );
        self.finish_routed(resolution, result)
    }

    /// 在调用方显式固定的已认证路线查询我的研讨室订单，不执行策略解析或 Auto 回退。
    ///
    /// # Errors
    ///
    /// 会话所有权失效、指定路线未认证、参数无效或上游请求失败时返回错误。
    pub async fn cgyy_orders_on_route(
        &self,
        route: ConnectionMode,
        page: i32,
        size: i32,
    ) -> crate::error::Result<CallerPinned<CgyyOrdersPage>> {
        self.guard_caller_pinned_route(route)?;
        Self::log_cgyy_pinned_route(route, "orders.list");
        if page < 0 || size <= 0 {
            return Err(invalid_input("分页参数无效"));
        }
        Box::pin(self.read_on_pinned_route(route, async |runtime| {
            crate::features::cgyy::get_orders(runtime, page, size).await
        }))
        .await
    }

    /// 在调用方显式固定的已认证路线查询杭州校区空间预约我的预约，不执行策略解析或 Auto 回退。
    ///
    /// # Errors
    ///
    /// 会话所有权失效、指定路线未认证、非直连路线、参数无效或上游请求失败时返回错误。
    pub async fn hangzhou_cgyy_orders_on_route(
        &self,
        route: ConnectionMode,
        page: i32,
        size: i32,
    ) -> crate::error::Result<CallerPinned<CgyyOrdersPage>> {
        self.guard_caller_pinned_route(route)?;
        Self::log_cgyy_pinned_route(route, "hangzhou.orders.list");
        if page < 0 || size <= 0 {
            return Err(invalid_input("分页参数无效"));
        }
        Box::pin(self.read_on_pinned_route(route, async |runtime| {
            crate::features::cgyy::get_hangzhou_orders(runtime, page, size)
                .await
                .map_err(crate::error::UbaaError::for_facade)
        }))
        .await
    }

    /// 查询研讨室订单详情。
    ///
    /// # Errors
    ///
    /// 参数无效，或路线解析、会话校验、上游请求或响应解析失败时返回错误。
    pub async fn cgyy_order_detail(&self, id: i32) -> RoutedResult<CgyyOrder> {
        let resolution = self
            .resolve_operation(Operation::Feature(ReadonlyFeature::Cgyy))
            .await?;
        Self::log_cgyy_route(resolution, "orders.detail");
        if id <= 0 {
            return Err(routed_error(
                invalid_input("订单标识必须为正数"),
                resolution,
            ));
        }
        let fence = self.repository.begin_fence().ok().flatten();
        let (resolution, result) = crate::facade::routing::read_with_fallback!(
            self,
            resolution,
            crate::features::cgyy::get_order_detail(&mut self.runtime_for(resolution.mode), id)
                .await
        );
        let routed = self.finish_routed(resolution, result)?;
        self.persist_read_cache(
            fence.as_ref(),
            routed.resolution.mode,
            CacheQuery::CgyyDetail { order_id: id },
            CachePayload::CgyyDetail(routed.data.clone().into()),
            CacheCompleteness::Complete,
        );
        Ok(routed)
    }

    /// 在调用方显式固定的已认证路线查询研讨室订单详情，不执行策略解析或 Auto 回退。
    ///
    /// # Errors
    ///
    /// 会话所有权失效、指定路线未认证、参数无效或上游请求失败时返回错误。
    pub async fn cgyy_order_detail_on_route(
        &self,
        route: ConnectionMode,
        id: i32,
    ) -> crate::error::Result<CallerPinned<CgyyOrder>> {
        self.guard_caller_pinned_route(route)?;
        Self::log_cgyy_pinned_route(route, "orders.detail");
        if id <= 0 {
            return Err(invalid_input("订单标识必须为正数"));
        }
        Box::pin(self.read_on_pinned_route(route, async |runtime| {
            crate::features::cgyy::get_order_detail(runtime, id).await
        }))
        .await
    }

    /// 查询研讨室订单锁码。
    ///
    /// # Errors
    ///
    /// 路线解析、会话校验、上游请求或响应解析失败时返回错误。
    pub async fn cgyy_lock_code(&self) -> RoutedResult<CgyyLockCode> {
        let resolution = self
            .resolve_operation(Operation::Feature(ReadonlyFeature::Cgyy))
            .await?;
        Self::log_cgyy_route(resolution, "orders.lock_code");
        let (resolution, result) = crate::facade::routing::read_with_fallback!(
            self,
            resolution,
            crate::features::cgyy::get_lock_code(&mut self.runtime_for(resolution.mode)).await
        );
        self.finish_routed(resolution, result)
    }

    /// 查询图书馆楼馆列表。
    ///
    /// # Errors
    ///
    /// 路线解析、会话校验、上游请求或响应解析失败时返回错误。
    pub async fn libbook_libraries(&self, day: &str) -> RoutedResult<Vec<LibBookLibrary>> {
        let resolution = self
            .resolve_operation(Operation::Feature(ReadonlyFeature::LibBook))
            .await?;
        let (resolution, result) = crate::facade::routing::read_with_fallback!(
            self,
            resolution,
            crate::features::libbook::get_libraries(&mut self.runtime_for(resolution.mode), day)
                .await
        );
        self.finish_routed(resolution, result)
    }

    /// 查询图书馆分区列表。
    ///
    /// # Errors
    ///
    /// 路线解析、会话校验、上游请求或响应解析失败时返回错误。
    pub async fn libbook_areas(
        &self,
        premises_id: &str,
        storey_id: Option<&str>,
        day: &str,
    ) -> RoutedResult<Vec<LibBookArea>> {
        let resolution = self
            .resolve_operation(Operation::Feature(ReadonlyFeature::LibBook))
            .await?;
        let (resolution, result) = crate::facade::routing::read_with_fallback!(
            self,
            resolution,
            crate::features::libbook::get_areas(
                &mut self.runtime_for(resolution.mode),
                premises_id,
                storey_id,
                day,
            )
            .await
        );
        self.finish_routed(resolution, result)
    }

    /// 查询图书馆分区详情。
    ///
    /// # Errors
    ///
    /// 路线解析、会话校验、上游请求或响应解析失败时返回错误。
    pub async fn libbook_area_detail(&self, area_id: &str) -> RoutedResult<LibBookAreaDetail> {
        let resolution = self
            .resolve_operation(Operation::Feature(ReadonlyFeature::LibBook))
            .await?;
        let (resolution, result) = crate::facade::routing::read_with_fallback!(
            self,
            resolution,
            crate::features::libbook::get_area_detail(
                &mut self.runtime_for(resolution.mode),
                area_id
            )
            .await
        );
        self.finish_routed(resolution, result)
    }

    /// 查询图书馆分区逐日日程。
    ///
    /// # Errors
    ///
    /// 路线解析、会话校验、上游请求或响应解析失败时返回错误。
    pub async fn libbook_area_schedule(&self, area_id: &str) -> RoutedResult<LibBookAreaSchedule> {
        let resolution = self
            .resolve_operation(Operation::Feature(ReadonlyFeature::LibBook))
            .await?;
        let (resolution, result) = crate::facade::routing::read_with_fallback!(
            self,
            resolution,
            crate::features::libbook::get_area_schedule(
                &mut self.runtime_for(resolution.mode),
                area_id
            )
            .await
        );
        self.finish_routed(resolution, result)
    }

    /// 查询图书馆座位列表。
    ///
    /// # Errors
    ///
    /// 路线解析、会话校验、上游请求或响应解析失败时返回错误。
    pub async fn libbook_seats(
        &self,
        area_id: &str,
        day: &str,
        start_time: &str,
        end_time: &str,
    ) -> RoutedResult<Vec<LibBookSeat>> {
        let resolution = self
            .resolve_operation(Operation::Feature(ReadonlyFeature::LibBook))
            .await?;
        let (resolution, result) = crate::facade::routing::read_with_fallback!(
            self,
            resolution,
            crate::features::libbook::get_seats(
                &mut self.runtime_for(resolution.mode),
                area_id,
                day,
                start_time,
                end_time,
            )
            .await
        );
        self.finish_routed(resolution, result)
    }

    /// 查询当前用户的图书馆预约记录。
    ///
    /// # Errors
    ///
    /// 路线解析、会话校验、上游请求或响应解析失败时返回错误。
    pub async fn libbook_bookings(
        &self,
        page: i32,
        limit: i32,
    ) -> RoutedResult<LibBookBookingsPage> {
        let resolution = self
            .resolve_operation(Operation::Feature(ReadonlyFeature::LibBook))
            .await?;
        let fence = self.repository.begin_fence().ok().flatten();
        let (resolution, result) = crate::facade::routing::read_with_fallback!(
            self,
            resolution,
            crate::features::libbook::get_bookings_observed(
                &mut self.runtime_for(resolution.mode),
                page,
                limit
            )
            .await
        );
        let (data, observed) = self.finish_routed(resolution, result)?.data;
        let complete = observed && data.page == page && data.limit == limit;
        let completeness = if complete {
            CacheCompleteness::Complete
        } else {
            CacheCompleteness::Partial
        };
        let routed = super::super::types::Routed { data, resolution };
        self.persist_read_cache(
            fence.as_ref(),
            routed.resolution.mode,
            CacheQuery::LibBookBookings { page, limit },
            CachePayload::LibBookBookings(routed.data.clone().into()),
            completeness,
        );
        Ok(routed)
    }

    /// 查询阳光打卡概览。
    ///
    /// # Errors
    ///
    /// 路线解析、会话校验、上游请求或响应解析失败时返回错误。
    pub async fn ygdk_overview(&self) -> RoutedResult<YgdkOverview> {
        let resolution = self
            .resolve_operation(Operation::Feature(ReadonlyFeature::Ygdk))
            .await?;
        let began_at = chrono::Utc::now().timestamp();
        let fence = self.repository.begin_fence().ok().flatten();
        let (resolution, result) = crate::facade::routing::read_with_fallback!(
            self,
            resolution,
            crate::features::ygdk::get_overview_observed(&mut self.runtime_for(resolution.mode))
                .await
        );
        let (mut data, _) = self.finish_routed(resolution, result)?.data;
        let now = chrono::Utc::now().timestamp();
        if let Some(fence) = &fence
            && let Ok(selection) = ygdk::selection_scope(resolution.mode, began_at)
            && let Ok(scope) = ygdk::period_scope(&selection, &data.clone().into())
        {
            let _ = self.repository.with_sqlite(|repo| {
                let previous = repo.read_with_fence(fence, &scope, now)?;
                ygdk::merge_counts(&mut data, previous, now)?;
                let cached = CachedYgdkOverview::from(data.clone());
                let mode = if data.complete {
                    CacheWriteMode::ReplaceComplete
                } else {
                    CacheWriteMode::PreservePreviousIfIncomplete
                };
                let observation = CacheObservation {
                    source_at: now,
                    attempted_at: now,
                };
                let _ = repo.commit_with_fence(
                    fence,
                    &scope,
                    CachePayload::YgdkOverview(cached),
                    observation,
                    mode.clone(),
                )?;
                let _ = repo.commit_with_fence(
                    fence,
                    &selection,
                    CachePayload::YgdkOverviewSelection {
                        classify_id: data.classify_id,
                        term_id: data.summary.term_id,
                    },
                    observation,
                    mode,
                )?;
                Ok(())
            });
        }
        let routed = super::super::types::Routed { data, resolution };
        Ok(routed)
    }

    /// 在调用方固定的已认证路线查询阳光打卡概览，不执行 Auto 探测或回退。
    ///
    /// # Errors
    ///
    /// 会话所有权失效、指定路线未认证或上游读取失败时返回错误。
    pub async fn ygdk_overview_on_route(
        &self,
        route: ConnectionMode,
    ) -> crate::error::Result<CallerPinned<YgdkOverview>> {
        self.guard_caller_pinned_route(route)?;
        Box::pin(self.read_on_pinned_route(route, async |runtime| {
            crate::features::ygdk::get_overview(runtime).await
        }))
        .await
    }

    /// 查询阳光打卡历史记录。
    ///
    /// # Errors
    ///
    /// 路线解析、会话校验、上游请求或响应解析失败时返回错误。
    pub async fn ygdk_records(
        &self,
        page: i32,
        size: i32,
        classify_id: Option<i32>,
    ) -> RoutedResult<YgdkRecordsPage> {
        let resolution = self
            .resolve_operation(Operation::Feature(ReadonlyFeature::Ygdk))
            .await?;
        let (resolution, result) = crate::facade::routing::read_with_fallback!(
            self,
            resolution,
            crate::features::ygdk::get_records(
                &mut self.runtime_for(resolution.mode),
                page,
                size,
                classify_id
            )
            .await
        );
        self.finish_routed(resolution, result)
    }

    /// 在调用方固定的已认证路线查询阳光打卡记录，不执行 Auto 探测或回退。
    ///
    /// # Errors
    ///
    /// 会话所有权失效、指定路线未认证、分页无效或上游读取失败时返回错误。
    pub async fn ygdk_records_on_route(
        &self,
        route: ConnectionMode,
        page: i32,
        size: i32,
    ) -> crate::error::Result<CallerPinned<YgdkRecordsPage>> {
        self.guard_caller_pinned_route(route)?;
        Box::pin(self.read_on_pinned_route(route, async |runtime| {
            crate::features::ygdk::get_records(runtime, page, size, None).await
        }))
        .await
    }
}
