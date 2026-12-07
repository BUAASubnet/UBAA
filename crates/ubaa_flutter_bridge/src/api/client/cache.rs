//! 统一 `BridgeClient` 下的 SQLite v9 缓存管理与 `user_state` 接口（零独立 `BridgeOfflineCache` 句柄）。

use super::client::{
    BridgeBootstrapSnapshot, BridgeClient, BridgeError, BridgeErrorCode, BridgeErrorKind,
    BridgeOpenAccountResult, mappers::map_bootstrap_snapshot,
};
use std::path::PathBuf;
use std::sync::Arc;
use ubaa_core::facade as core;

/// 本地缓存故障不表示学校读取失败。
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum BridgeCacheFailure {
    Unavailable,
    InvalidInput,
    Corrupt,
    UnsupportedVersion,
    Inactive,
    Superseded,
    Capacity,
    Busy,
}

impl From<core::CacheError> for BridgeCacheFailure {
    fn from(error: core::CacheError) -> Self {
        match error {
            core::CacheError::Unavailable => Self::Unavailable,
            core::CacheError::InvalidInput => Self::InvalidInput,
            core::CacheError::Corrupt => Self::Corrupt,
            core::CacheError::UnsupportedVersion => Self::UnsupportedVersion,
            core::CacheError::Inactive => Self::Inactive,
            core::CacheError::Superseded => Self::Superseded,
            core::CacheError::Capacity => Self::Capacity,
            core::CacheError::Busy => Self::Busy,
        }
    }
}

/// 当前账号 SQLite v9 用量（仅数值，不含业务正文或文件路径）。
#[derive(Clone, Debug, Eq, PartialEq)]
pub struct BridgeCacheUsage {
    pub entry_count: u64,
    pub content_bytes: u64,
    pub database_bytes: u64,
    pub reusable_bytes: u64,
    pub soft_limit_bytes: u64,
    pub hard_limit_bytes: u64,
}

pub(crate) fn map_cache_usage(value: core::CacheUsage) -> BridgeCacheUsage {
    BridgeCacheUsage {
        entry_count: value.entry_count,
        content_bytes: value.content_bytes,
        database_bytes: value.database_bytes,
        reusable_bytes: value.reusable_bytes,
        soft_limit_bytes: value.soft_limit_bytes,
        hard_limit_bytes: value.hard_limit_bytes,
    }
}

/// 成绩变化基线单科条目。
#[derive(Clone, Debug, Eq, PartialEq)]
pub struct BridgeGradeScoreEntry {
    pub key: String,
    pub course_name: Option<String>,
    pub course_code: Option<String>,
    pub score: Option<String>,
}

/// 成绩变化基线（持久保存在不可淘汰 `user_state`）。
#[derive(Clone, Debug, Eq, PartialEq)]
pub struct BridgeGradeScoreBaseline {
    pub term_code: String,
    pub term_name: String,
    pub scores: Vec<BridgeGradeScoreEntry>,
}

impl From<BridgeGradeScoreBaseline> for core::CachedGradeScoreBaseline {
    fn from(value: BridgeGradeScoreBaseline) -> Self {
        Self {
            term_code: value.term_code,
            term_name: value.term_name,
            scores: value
                .scores
                .into_iter()
                .map(|entry| core::CachedGradeScoreEntry {
                    key: entry.key,
                    course_name: entry.course_name,
                    course_code: entry.course_code,
                    score: entry.score,
                })
                .collect(),
        }
    }
}

impl From<core::CachedGradeScoreBaseline> for BridgeGradeScoreBaseline {
    fn from(value: core::CachedGradeScoreBaseline) -> Self {
        Self {
            term_code: value.term_code,
            term_name: value.term_name,
            scores: value
                .scores
                .into_iter()
                .map(|entry| BridgeGradeScoreEntry {
                    key: entry.key,
                    course_name: entry.course_name,
                    course_code: entry.course_code,
                    score: entry.score,
                })
                .collect(),
        }
    }
}

// SQLite 工作交给阻塞池，避免文件系统延迟占用网络运行时工作线程。
pub(crate) async fn local_task<T: Send + 'static>(
    operation: impl FnOnce() -> Result<T, BridgeError> + Send + 'static,
) -> Result<T, BridgeError> {
    tokio::task::spawn_blocking(operation)
        .await
        .map_err(|_| cache_error(core::CacheError::Unavailable))?
}

#[track_caller]
pub(crate) fn cache_error(error: core::CacheError) -> BridgeError {
    use BridgeErrorCode as Code;
    use BridgeErrorKind as Kind;
    let (code, kind, reason) = match error {
        core::CacheError::Busy => {
            let mut mapped = BridgeError::from_core(core::UbaaError::cache_busy(), None);
            mapped.cache_failure = Some(BridgeCacheFailure::Busy);
            return mapped;
        }
        core::CacheError::Superseded => {
            (Code::OperationConflict, Kind::Input, "cache_scope_changed")
        }
        core::CacheError::Unavailable => (Code::InternalError, Kind::Internal, "cache_unavailable"),
        core::CacheError::InvalidInput => (Code::InvalidInput, Kind::Input, "cache_input_invalid"),
        core::CacheError::Inactive => (
            Code::AuthenticationRequired,
            Kind::Authentication,
            "cache_inactive",
        ),
        core::CacheError::Corrupt => (Code::InternalError, Kind::Internal, "cache_corrupt"),
        core::CacheError::UnsupportedVersion => (
            Code::InternalError,
            Kind::Internal,
            "cache_version_unsupported",
        ),
        core::CacheError::Capacity => (
            Code::InternalError,
            Kind::Internal,
            "cache_capacity_exceeded",
        ),
    };
    let mut mapped =
        BridgeError::local(code, kind, false, error.to_string()).with_diagnostic("cache", reason);
    mapped.cache_failure = Some(error.into());
    mapped
}

impl BridgeClient {
    pub(crate) fn open_account_impl(
        config_dir: &str,
        app_service: Option<&super::app_service::BridgeAppService>,
        account_id: &str,
        expected_identity: &str,
        mut cache_key: Vec<u8>,
    ) -> Result<BridgeOpenAccountResult, super::initialization::BridgeInitializationError> {
        let bytes = <[u8; 32]>::try_from(cache_key.as_slice());
        cache_key.fill(0);
        let bytes = bytes.map_err(|_| {
            super::initialization::map_cache_init_error(core::CacheError::InvalidInput)
        })?;
        let trimmed_identity = expected_identity.trim();
        if trimmed_identity.is_empty() || trimmed_identity.len() > 128 {
            return Err(super::initialization::map_cache_init_error(
                core::CacheError::InvalidInput,
            ));
        }
        let root = PathBuf::from(config_dir);
        let cache = core::OfflineCache::open(
            &root,
            account_id,
            trimmed_identity,
            core::CacheKey::new(bytes),
            core::CacheLimits::default(),
        )
        .map_err(super::initialization::map_cache_init_error)?;
        let client = super::initialization::open(config_dir)?;
        client.enable_interactive_l0b();
        if let Some(service) = app_service {
            client.bind_app_service(service.core());
        }
        client
            .bind_offline_cache(&cache)
            .map_err(super::initialization::map_cache_init_error)?;
        client.remember_account_username(trimmed_identity);
        let snapshot = client
            .load_bootstrap_snapshot(Some(&root), None)
            .map_err(super::initialization::map_cache_init_error)?;
        if let Some(profile) = snapshot.display_profile.as_ref()
            && !profile_matches_identity(trimmed_identity, &profile.clone().into_profile())
        {
            client.unbind_repository();
            let _ = cache.close();
            return Err(super::initialization::BridgeInitializationError {
                code: BridgeErrorCode::CacheIdentityMismatch,
                failure: super::initialization::BridgeInitializationFailure::Session,
            });
        }
        let snapshot = map_bootstrap_snapshot(snapshot);
        let bridge = Self::from_core_at(root, client);
        *bridge
            .local_cache
            .write()
            .unwrap_or_else(std::sync::PoisonError::into_inner) = Some(cache);
        *bridge
            .expected_identity
            .write()
            .unwrap_or_else(std::sync::PoisonError::into_inner) = Some(trimmed_identity.to_owned());
        Ok(BridgeOpenAccountResult {
            client: bridge,
            snapshot,
        })
    }

    pub(crate) async fn activate_account_impl(
        &self,
        account_id: String,
        expected_identity: String,
        cache_key: Vec<u8>,
    ) -> Result<BridgeBootstrapSnapshot, BridgeError> {
        self.bind_account_cache_impl(account_id, expected_identity, cache_key, true)
            .await
    }

    pub(crate) async fn attach_account_cache_impl(
        &self,
        account_id: String,
        expected_identity: String,
        cache_key: Vec<u8>,
    ) -> Result<(), BridgeError> {
        self.bind_account_cache_impl(account_id, expected_identity, cache_key, false)
            .await
            .map(|_| ())
    }

    async fn bind_account_cache_impl(
        &self,
        account_id: String,
        expected_identity: String,
        mut cache_key: Vec<u8>,
        activate: bool,
    ) -> Result<BridgeBootstrapSnapshot, BridgeError> {
        let bytes = <[u8; 32]>::try_from(cache_key.as_slice());
        cache_key.fill(0);
        let bytes = bytes.map_err(|_| cache_error(core::CacheError::InvalidInput))?;
        let trimmed_identity = expected_identity.trim().to_owned();
        if trimmed_identity.is_empty() || trimmed_identity.len() > 128 {
            return Err(cache_error(core::CacheError::InvalidInput));
        }
        let client = self.current_client()?;
        let config_dir = self.config_dir.clone();
        let local_cache_slot = Arc::clone(&self.local_cache);
        let expected_slot = Arc::clone(&self.expected_identity);
        local_task(move || {
            let cache = core::OfflineCache::open(
                &config_dir,
                &account_id,
                &trimmed_identity,
                core::CacheKey::new(bytes),
                core::CacheLimits::default(),
            )
            .map_err(cache_error)?;
            if activate {
                cache.activate().map_err(cache_error)?;
            }
            client.bind_offline_cache(&cache).map_err(cache_error)?;
            client.remember_account_username(&trimmed_identity);
            let snapshot = client
                .load_bootstrap_snapshot(Some(&config_dir), None)
                .map_err(cache_error)?;
            if let Some(profile) = snapshot.display_profile.as_ref()
                && !profile_matches_identity(&trimmed_identity, &profile.clone().into_profile())
            {
                client.unbind_repository();
                let _ = cache.close();
                return Err(BridgeError::local(
                    BridgeErrorCode::CacheIdentityMismatch,
                    BridgeErrorKind::Authentication,
                    false,
                    "当前账号与本机内容不一致，请重新登录",
                ));
            }
            let previous = local_cache_slot
                .write()
                .unwrap_or_else(std::sync::PoisonError::into_inner)
                .replace(cache);
            if let Some(prev) = previous {
                let _ = prev.close();
            }
            *expected_slot
                .write()
                .unwrap_or_else(std::sync::PoisonError::into_inner) = Some(trimmed_identity);
            Ok(map_bootstrap_snapshot(snapshot))
        })
        .await
    }

    /// 读取当前账号 SQLite v9 用量（通过统一 `UbaaClient` 仓储）。
    ///
    /// # Errors
    /// 客户端已销毁、未绑定仓储、共享代次撤销或存储损坏时返回稳定缓存错误。
    pub async fn cache_usage(&self) -> Result<BridgeCacheUsage, BridgeError> {
        let client = self.current_client()?;
        if let Some(guard) = client.shared_account_guard()
            && guard.check().is_err()
        {
            return Err(cache_error(core::CacheError::Superseded));
        }
        local_task(move || {
            client
                .cache_usage()
                .map(map_cache_usage)
                .map_err(cache_error)
        })
        .await
    }

    /// 清理可淘汰业务缓存（保留 `user_state`：导入课表、成绩基线、希冀覆盖）。
    ///
    /// # Errors
    /// 客户端已销毁、未绑定仓储、共享代次撤销或存储错误时返回稳定缓存错误。
    pub async fn clear_cache(&self) -> Result<(), BridgeError> {
        let client = self.current_client()?;
        if let Some(guard) = client.shared_account_guard()
            && guard.check().is_err()
        {
            return Err(cache_error(core::CacheError::Superseded));
        }
        local_task(move || client.clear_cache().map_err(cache_error)).await
    }

    /// 读取本账号本学期取消关联的希冀课程编号。
    ///
    /// # Errors
    /// 未绑定仓储、学期无效或账号退出时返回缓存错误。
    pub async fn read_judge_overrides(&self, term: String) -> Result<Vec<String>, BridgeError> {
        let client = self.current_client()?;
        let cache = self.local_cache()?;
        local_task(move || {
            if let Some(cache) = cache {
                return cache.read_judge_overrides(&term).map_err(cache_error);
            }
            let record = client
                .read_cached_query(core::CacheQuery::JudgeLinkOverrides { term })
                .map_err(cache_error)?;
            match record.map(|entry| entry.payload) {
                None => Ok(Vec::new()),
                Some(core::CachePayload::JudgeLinkOverrides { unlinked, .. }) => {
                    Ok(unlinked.into_iter().collect())
                }
                Some(_) => Err(cache_error(core::CacheError::Corrupt)),
            }
        })
        .await
    }

    /// 更新当前账号的希冀课程关联覆盖集合（持久保存在 `user_state`）。
    ///
    /// # Errors
    /// 未绑定账号仓储、参数非法或账号退出时返回缓存错误。
    pub async fn set_judge_link(
        &self,
        term: String,
        course_id: String,
        linked: bool,
    ) -> Result<(), BridgeError> {
        let cache = self
            .local_cache()?
            .ok_or_else(|| cache_error(core::CacheError::Unavailable))?;
        local_task(move || {
            cache
                .set_judge_link(&term, &course_id, linked)
                .map_err(cache_error)
        })
        .await
    }

    /// 读取当前账号指定学期的成绩变化基线。
    ///
    /// # Errors
    /// 未绑定仓储、学期非法或账号退出时返回缓存错误。
    pub async fn read_grade_score_baseline(
        &self,
        term: String,
    ) -> Result<Option<BridgeGradeScoreBaseline>, BridgeError> {
        let client = self.current_client()?;
        let cache = self.local_cache()?;
        local_task(move || {
            if let Some(cache) = cache {
                return cache
                    .read_grade_score_baseline(core::ConnectionMode::Direct, &term)
                    .map(|value| value.map(Into::into))
                    .map_err(cache_error);
            }
            let record = client
                .read_cached_query(core::CacheQuery::GradeScoreBaseline { term })
                .map_err(cache_error)?;
            match record.map(|entry| entry.payload) {
                None => Ok(None),
                Some(core::CachePayload::GradeScoreBaseline(value)) => Ok(Some(value.into())),
                Some(_) => Err(cache_error(core::CacheError::Corrupt)),
            }
        })
        .await
    }

    /// 更新当前账号指定学期的成绩变化基线（持久保存在 `user_state`）。
    ///
    /// # Errors
    /// 未绑定仓储、输入非法或账号退出时返回缓存错误。
    pub async fn update_grade_score_baseline(
        &self,
        latest: BridgeGradeScoreBaseline,
        legacy: Option<BridgeGradeScoreBaseline>,
    ) -> Result<Option<BridgeGradeScoreBaseline>, BridgeError> {
        let cache = self
            .local_cache()?
            .ok_or_else(|| cache_error(core::CacheError::Unavailable))?;
        local_task(move || {
            cache
                .update_grade_score_baseline(
                    core::ConnectionMode::Direct,
                    latest.into(),
                    legacy.map(Into::into),
                )
                .map(|value| value.map(Into::into))
                .map_err(cache_error)
        })
        .await
    }
}

pub(crate) fn profile_matches_identity(expected: &str, profile: &core::UserProfile) -> bool {
    let expected = expected.trim();
    let identities: Vec<&str> = [profile.username.as_deref(), profile.school_id.as_deref()]
        .into_iter()
        .flatten()
        .map(str::trim)
        .filter(|value| !value.is_empty())
        .collect();
    identities.is_empty() || identities.contains(&expected)
}

pub(crate) fn verify_profile_identity(
    expected: &str,
    profile: &core::UserProfile,
) -> Result<(), BridgeError> {
    if profile_matches_identity(expected, profile) {
        return Ok(());
    }
    Err(BridgeError::local(
        BridgeErrorCode::CacheIdentityMismatch,
        BridgeErrorKind::Authentication,
        false,
        "当前账号与本机内容不一致，请重新登录",
    ))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[tokio::test]
    async fn 缓存用量与清理独立于网络写锁且保留用户状态() {
        let root =
            ubaa_test_support::test_temp_dir("ubaa-bridge-cache-usage-clear").expect("temp dir");
        let account = "0123456789abcdef0123456789abcdef".to_owned();
        let raw_key = [8u8; 32];
        let mut repo = core::OfflineRepository::open(
            &root,
            &account,
            core::CacheKey::new(raw_key),
            core::CacheLimits::default(),
        )
        .unwrap();
        let ticket = repo
            .begin_read(core::CacheScope {
                route: core::ConnectionMode::Direct,
                query: core::CacheQuery::ScheduleTerms,
            })
            .unwrap();
        let _ = repo
            .publish(
                &ticket,
                core::CachePayload::Terms(vec![core::Term {
                    item_code: "2026-2027-1".into(),
                    item_name: "2026秋".into(),
                    selected: true,
                    item_index: 1,
                }]),
                1000,
                core::CacheCompleteness::Complete,
            )
            .unwrap();
        drop(repo);

        let opened = BridgeClient::open_account(
            root.to_string_lossy().into_owned(),
            account,
            "synthetic".into(),
            raw_key.to_vec(),
        )
        .unwrap();
        let client = opened.client;

        let baseline = BridgeGradeScoreBaseline {
            term_code: "2026-2027-1".into(),
            term_name: "2026秋".into(),
            scores: vec![BridgeGradeScoreEntry {
                key: "code:synthetic".into(),
                course_name: None,
                course_code: Some("synthetic".into()),
                score: Some("89".into()),
            }],
        };
        assert!(
            tokio::time::timeout(
                crate::TEST_HANG_TIMEOUT,
                client.update_grade_score_baseline(baseline.clone(), None),
            )
            .await
            .expect("user_state write must not wait on network write lock")
            .unwrap()
            .is_none()
        );
        client
            .set_judge_link("2026-2027-1".into(), "course-1".into(), false)
            .await
            .unwrap();
        assert_eq!(
            client
                .read_judge_overrides("2026-2027-1".into())
                .await
                .unwrap(),
            vec!["course-1".to_owned()]
        );

        let usage_before = client.cache_usage().await.unwrap();
        assert_eq!(usage_before.entry_count, 1);

        tokio::time::timeout(crate::TEST_HANG_TIMEOUT, client.clear_cache())
            .await
            .expect("clear_cache must not wait on network lock")
            .unwrap();

        let usage_after = client.cache_usage().await.unwrap();
        assert_eq!(usage_after.entry_count, 0);
        assert_eq!(
            client
                .read_grade_score_baseline("2026-2027-1".into())
                .await
                .unwrap()
                .unwrap()
                .scores[0]
                .score
                .as_deref(),
            Some("89")
        );
        assert_eq!(
            client
                .read_judge_overrides("2026-2027-1".into())
                .await
                .unwrap(),
            vec!["course-1".to_owned()]
        );

        client.dispose().await.unwrap();
        std::fs::remove_dir_all(root).unwrap();
    }
}
