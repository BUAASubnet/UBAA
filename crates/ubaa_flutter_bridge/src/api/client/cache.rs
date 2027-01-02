//! 统一 `BridgeClient` 下的 SQLite 缓存、成绩基线与账号目录清理接口。

use super::client::{
    BridgeBootstrapSnapshot, BridgeClient, BridgeError, BridgeErrorCode,
    mappers::map_bootstrap_snapshot,
};
use crate::api::mirrors::{
    ConnectionMode, ErrorKind, GradeBaselineDegree, GradeComparison, GradeData, GradeOverview,
    GradeScoreBaseline, GradeScoreNotice, InitializationFailure, SeededGradeBaseline,
};
use std::path::PathBuf;
use std::sync::{Arc, atomic::Ordering};
use ubaa_core::{
    account::{AccountId, AccountPaths, clear_account_directory},
    crypto::AccountKey,
    facade as core,
};

/// 当前账号缓存用量（仅数值，不含业务正文或文件路径）。
#[derive(Clone, Debug, Eq, PartialEq)]
pub struct BridgeCacheUsage {
    pub entry_count: i64,
    pub content_bytes: i64,
    pub database_bytes: i64,
    pub reusable_bytes: i64,
    pub soft_limit_bytes: i64,
    pub hard_limit_bytes: i64,
}

pub(crate) fn map_cache_usage(value: core::CacheUsage) -> BridgeCacheUsage {
    BridgeCacheUsage {
        entry_count: i64::try_from(value.entry_count).unwrap_or(i64::MAX),
        content_bytes: i64::try_from(value.content_bytes).unwrap_or(i64::MAX),
        database_bytes: i64::try_from(value.database_bytes).unwrap_or(i64::MAX),
        reusable_bytes: i64::try_from(value.reusable_bytes).unwrap_or(i64::MAX),
        soft_limit_bytes: i64::try_from(value.soft_limit_bytes).unwrap_or(i64::MAX),
        hard_limit_bytes: i64::try_from(value.hard_limit_bytes).unwrap_or(i64::MAX),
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
    use ErrorKind as Kind;
    let (code, kind, reason) = match error {
        core::CacheError::Busy => {
            return BridgeError::from_core(core::UbaaError::cache_busy(), None);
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
    mapped.cache_failure = Some(error);
    mapped
}

pub(crate) fn decode_account_key(mut raw: Vec<u8>) -> Result<AccountKey, core::CacheError> {
    let key = AccountKey::from_slice(&raw);
    zeroize::Zeroize::zeroize(&mut raw);
    key.map_err(|_| core::CacheError::InvalidInput)
}

fn unbind_and_close(client: &core::UbaaClient, cache: Option<&core::OfflineCache>) {
    client.unbind_repository();
    if let Some(cache) = cache {
        let _ = cache.close();
    }
}

/// 关闭指定账号的 AI 历史池句柄并彻底删除 `accounts/<account_id>/` 目录。
///
/// 调用方应先停用并关闭当前客户端、日程与用户库句柄，避免文件锁阻止删除。
///
/// # Errors
/// 账号标识非法、目录路径不安全或文件系统删除失败时返回稳定错误。
pub async fn clear_account_data(config_dir: String, account_id: String) -> Result<(), BridgeError> {
    let id =
        AccountId::parse(&account_id).map_err(|_| cache_error(core::CacheError::InvalidInput))?;
    let paths = AccountPaths::new(&config_dir, id);
    local_task(move || {
        ubaa_ai::History::close_account(&paths)
            .map_err(|_| cache_error(core::CacheError::Unavailable))?;
        ubaa_core::notifications::revoke_notification_storage(
            config_dir.as_ref(),
            paths.account_id(),
        )
        .map_err(cache_error)?;
        clear_account_directory(&paths).map_err(|error| BridgeError::from_core(error, None))
    })
    .await
}

impl BridgeClient {
    pub(crate) fn detach_cache(&self, client: &core::UbaaClient) {
        let cache = self
            .local_cache
            .write()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
            .take();
        unbind_and_close(client, cache.as_ref());
    }

    pub(crate) fn open_account_impl(
        config_dir: &str,
        account_id: &str,
        expected_identity: &str,
        account_key: Vec<u8>,
    ) -> Result<
        (BridgeClient, BridgeBootstrapSnapshot),
        super::initialization::BridgeInitializationError,
    > {
        let key =
            decode_account_key(account_key).map_err(super::initialization::map_cache_init_error)?;
        let trimmed_identity = expected_identity.trim();
        if trimmed_identity.is_empty() || trimmed_identity.len() > 128 {
            return Err(super::initialization::map_cache_init_error(
                core::CacheError::InvalidInput,
            ));
        }
        let id = AccountId::parse(account_id).map_err(|_| {
            super::initialization::map_cache_init_error(core::CacheError::InvalidInput)
        })?;
        let root = PathBuf::from(config_dir);
        let cache = core::OfflineCache::open(
            &root,
            account_id,
            trimmed_identity,
            &key,
            core::CacheLimits::default(),
        )
        .map_err(super::initialization::map_cache_init_error)?;
        let client = super::initialization::open(config_dir, Some((id, &key)))?;
        client.enable_interactive_l0b();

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
            unbind_and_close(&client, Some(&cache));
            return Err(super::initialization::BridgeInitializationError {
                code: BridgeErrorCode::CacheIdentityMismatch,
                failure: InitializationFailure::Session,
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
        Ok((bridge, snapshot))
    }

    pub(crate) async fn activate_account_impl(
        &self,
        account_id: String,
        expected_identity: String,
        account_key: Vec<u8>,
    ) -> Result<BridgeBootstrapSnapshot, BridgeError> {
        let key = decode_account_key(account_key).map_err(cache_error)?;
        let id = AccountId::parse(&account_id)
            .map_err(|_| cache_error(core::CacheError::InvalidInput))?;
        let trimmed_identity = expected_identity.trim().to_owned();
        if trimmed_identity.is_empty() || trimmed_identity.len() > 128 {
            return Err(cache_error(core::CacheError::InvalidInput));
        }
        let client = self.current_client()?;
        let login_client = Arc::clone(&client);
        let config_dir = self.config_dir.clone();
        let local_cache_slot = Arc::clone(&self.local_cache);
        let expected_slot = Arc::clone(&self.expected_identity);
        let ephemeral_slot = Arc::clone(&self.ephemeral);
        let snapshot = local_task(move || {
            let limits = core::CacheLimits::default();
            let cache = if let Some(guard) = client.account_fence() {
                core::OfflineCache::open_shared(
                    &config_dir,
                    &account_id,
                    &trimmed_identity,
                    &key,
                    limits,
                    guard,
                )
            } else {
                core::OfflineCache::open(&config_dir, &account_id, &trimmed_identity, &key, limits)
            }
            .map_err(cache_error)?;
            cache.activate().map_err(cache_error)?;
            client.bind_offline_cache(&cache).map_err(cache_error)?;
            client.remember_account_username(&trimmed_identity);
            let snapshot = client
                .load_bootstrap_snapshot(Some(&config_dir), None)
                .map_err(cache_error)?;
            if let Some(profile) = snapshot.display_profile.as_ref()
                && !profile_matches_identity(&trimmed_identity, &profile.clone().into_profile())
            {
                unbind_and_close(&client, Some(&cache));
                return Err(BridgeError::local(
                    BridgeErrorCode::CacheIdentityMismatch,
                    ErrorKind::Authentication,
                    false,
                    "当前账号与本机内容不一致，请重新登录",
                ));
            }
            let paths = AccountPaths::new(&config_dir, id);
            if client.account_fence().is_none_or(|f| f.retains_session()) {
                if let Err(error) = ubaa_core::session::EncryptedFileSessionStore::new(&paths, &key)
                    .and_then(|store| client.activate_account(store))
                {
                    unbind_and_close(&client, Some(&cache));
                    return Err(BridgeError::from_core(error, None));
                }
            } else if let Err(error) = ubaa_core::session::EncryptedFileSessionStore::delete(&paths)
            {
                unbind_and_close(&client, Some(&cache));
                return Err(BridgeError::from_core(error, None));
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
            ephemeral_slot.store(false, Ordering::SeqCst);
            Ok(map_bootstrap_snapshot(snapshot))
        })
        .await?;
        login_client
            .confirm_pending_login_diagnostics(expected_identity.trim())
            .await;
        Ok(snapshot)
    }

    pub(crate) async fn activate_ephemeral_account_impl(
        &self,
        expected_identity: String,
    ) -> Result<BridgeBootstrapSnapshot, BridgeError> {
        let trimmed_identity = expected_identity.trim().to_owned();
        if trimmed_identity.is_empty() || trimmed_identity.len() > 128 {
            return Err(cache_error(core::CacheError::InvalidInput));
        }
        let client = self.current_client()?;
        if let Some(fence) = client.account_fence() {
            fence
                .check()
                .map_err(|error| BridgeError::from_core(error, None))?;
        }
        self.detach_cache(&client);
        client.remember_account_username(&trimmed_identity);
        *self
            .expected_identity
            .write()
            .unwrap_or_else(std::sync::PoisonError::into_inner) = Some(trimmed_identity.clone());
        self.ephemeral.store(true, Ordering::SeqCst);
        client
            .confirm_pending_login_diagnostics(&trimmed_identity)
            .await;
        Ok(BridgeBootstrapSnapshot::default())
    }

    /// 读取当前账号缓存用量（通过统一 `UbaaClient` 仓储）。
    ///
    /// # Errors
    /// 客户端已销毁、未绑定仓储、账号代次撤销或存储损坏时返回稳定缓存错误。
    pub async fn cache_usage(&self) -> Result<BridgeCacheUsage, BridgeError> {
        let client = self.current_client()?;
        local_task(move || {
            client
                .cache_usage()
                .map(map_cache_usage)
                .map_err(cache_error)
        })
        .await
    }

    /// 清理可淘汰业务缓存（仅清理 `cache.sqlite`，不接触 `user.sqlite` 或 `ai.sqlite`）。
    ///
    /// # Errors
    /// 客户端已销毁、账号代次撤销或存储错误时返回稳定缓存错误。
    pub async fn clear_cache(&self, include_business_session: bool) -> Result<(), BridgeError> {
        let client = self.current_client()?;
        if include_business_session {
            client.clear_business_session_cache();
            self.hangzhou_challenges.clear();
        }
        if self.is_ephemeral() {
            return Ok(());
        }
        local_task(move || client.clear_cache().map_err(cache_error)).await
    }

    /// 读取本账号本学期取消关联的希冀课程编号。
    ///
    /// # Errors
    /// 未绑定仓储、学期无效或账号退出时返回缓存错误。
    pub async fn read_judge_overrides(&self, term: String) -> Result<Vec<String>, BridgeError> {
        let client = self.current_client()?;
        local_task(move || client.read_judge_overrides(&term).map_err(cache_error)).await
    }

    /// 更新当前账号的希冀课程关联覆盖集合（持久保存在 `user.sqlite`）。
    ///
    /// # Errors
    /// 未绑定账号仓储、参数非法或账号退出时返回缓存错误。
    pub async fn set_judge_link(
        &self,
        term: String,
        course_id: String,
        linked: bool,
    ) -> Result<(), BridgeError> {
        let client = self.current_client()?;
        local_task(move || {
            client
                .set_judge_link(&term, &course_id, linked)
                .map_err(cache_error)
        })
        .await
    }

    /// 读取当前账号的成绩基线，供前台同步通知授权。
    /// # Errors
    /// 账号未绑定、已退出或存储不可用。
    pub async fn list_grade_score_baselines(
        &self,
    ) -> Result<Vec<SeededGradeBaseline>, BridgeError> {
        let cache = self
            .local_cache()?
            .ok_or_else(|| cache_error(core::CacheError::Inactive))?;
        local_task(move || {
            cache
                .user_db()
                .and_then(|user| user.list_grade_baselines())
                .map_err(cache_error)
        })
        .await
    }

    /// 合并当前账号的后台成绩事件，返回尚未向应用内交付的变化。
    /// # Errors
    /// 目录或账号不匹配、密钥无效或存储不可用。
    pub async fn consume_background_grade_events(
        &self,
        config_dir: String,
        account_id: String,
        notifications_db_key: Vec<u8>,
    ) -> Result<Vec<GradeScoreNotice>, BridgeError> {
        let key = decode_account_key(notifications_db_key).map_err(cache_error)?;
        let id = AccountId::parse(&account_id)
            .map_err(|_| cache_error(core::CacheError::InvalidInput))?;
        let root = PathBuf::from(config_dir);
        if root != self.config_dir {
            return Err(cache_error(core::CacheError::Superseded));
        }
        let cache = self
            .local_cache()?
            .ok_or_else(|| cache_error(core::CacheError::Inactive))?;
        local_task(move || {
            let user = cache.user_db().map_err(cache_error)?;
            ubaa_core::notifications::consume_background_grade_events(
                &root,
                &id,
                key.as_bytes(),
                &user,
            )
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
        degree: Option<GradeBaselineDegree>,
    ) -> Result<Option<GradeScoreBaseline>, BridgeError> {
        let client = self.current_client()?;
        local_task(move || {
            client
                .read_grade_score_baseline(ConnectionMode::Direct, &term, degree)
                .map_err(cache_error)
        })
        .await
    }

    /// 更新当前账号指定学期的成绩变化基线（持久保存在 `user.sqlite`）。
    ///
    /// # Errors
    /// 未绑定仓储、输入非法或账号退出时返回缓存错误。
    pub async fn update_grade_score_baseline(
        &self,
        latest: GradeScoreBaseline,
        degree: Option<GradeBaselineDegree>,
    ) -> Result<Option<GradeScoreBaseline>, BridgeError> {
        let client = self.current_client()?;
        local_task(move || {
            client
                .update_grade_score_baseline(ConnectionMode::Direct, &latest, degree)
                .map_err(cache_error)
        })
        .await
    }

    /// 使用 Core 权威成绩比对规则比较并更新当前学期的成绩基线。
    ///
    /// # Errors
    /// 未绑定仓储、基线非法或账号退出时返回缓存错误。
    pub async fn compare_and_update_grade_baseline(
        &self,
        route: ConnectionMode,
        baseline: GradeScoreBaseline,
        degree: GradeBaselineDegree,
    ) -> Result<GradeComparison, BridgeError> {
        let client = self.current_client()?;
        local_task(move || {
            client
                .compare_and_update_grade_baseline(route, baseline, degree)
                .map_err(cache_error)
        })
        .await
    }

    /// 从本科完整学期成绩构建基线并执行 Core 比对与更新。
    ///
    /// # Errors
    /// 学期不匹配、未绑定仓储或账号退出时返回缓存错误。
    pub async fn compare_and_update_undergraduate_grade_baseline(
        &self,
        route: ConnectionMode,
        term_code: String,
        term_name: String,
        data: GradeData,
    ) -> Result<GradeComparison, BridgeError> {
        let client = self.current_client()?;
        local_task(move || {
            let baseline = GradeScoreBaseline::undergraduate(&term_code, &term_name, &data)
                .map_err(cache_error)?;
            client
                .compare_and_update_grade_baseline(
                    route,
                    baseline,
                    GradeBaselineDegree::Undergraduate,
                )
                .map_err(cache_error)
        })
        .await
    }

    /// 从研究生成绩总览按学期拆分构建基线并执行 Core 比对与更新。
    ///
    /// # Errors
    /// 未绑定仓储或账号退出时返回缓存错误。
    pub async fn compare_and_update_graduate_grade_baselines(
        &self,
        route: ConnectionMode,
        data: GradeOverview,
    ) -> Result<Vec<GradeComparison>, BridgeError> {
        let client = self.current_client()?;
        local_task(move || {
            let baselines = GradeScoreBaseline::graduate_terms(&data);
            baselines
                .into_iter()
                .map(|baseline| {
                    client
                        .compare_and_update_grade_baseline(
                            route,
                            baseline,
                            GradeBaselineDegree::Graduate,
                        )
                        .map_err(cache_error)
                })
                .collect()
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
        ErrorKind::Authentication,
        false,
        "当前账号与本机内容不一致，请重新登录",
    ))
}

/// 加锁撤销后台通知授权并删除账号的通知库。
/// # Errors
/// 账号标识无效、锁超时或本地删除失败。
pub async fn revoke_notification_storage(
    config_dir: String,
    account_id: String,
) -> Result<(), BridgeError> {
    let id =
        AccountId::parse(&account_id).map_err(|_| cache_error(core::CacheError::InvalidInput))?;
    local_task(move || {
        ubaa_core::notifications::revoke_notification_storage(
            std::path::Path::new(&config_dir),
            &id,
        )
        .map_err(cache_error)
    })
    .await
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::api::mirrors::{GradeScoreEntry, ValueDomain};

    fn seed_cache_and_user_db(root: &std::path::Path, account: &str, key: &AccountKey) {
        let mut repo =
            core::OfflineRepository::open(root, account, key, core::CacheLimits::default())
                .unwrap();
        let fence = repo.begin_fence().unwrap();
        let _ = repo
            .commit_with_fence(
                &fence,
                &core::CacheScope {
                    route: core::ConnectionMode::Direct,
                    query: core::CacheQuery::ScheduleTerms,
                },
                core::CachePayload::Terms(vec![core::Term {
                    item_code: "2026-2027-1".into(),
                    item_name: "2026秋".into(),
                    selected: true,
                    item_index: 1,
                }]),
                ubaa_core::facade::CacheObservation {
                    source_at: 1000,
                    attempted_at: 1000,
                },
                ubaa_core::facade::CacheWriteMode::ReplaceComplete,
            )
            .unwrap();
        drop(repo);
        let user_db = core::UserDb::open(root, account, key).unwrap();
        user_db
            .write_value(
                ValueDomain::Preferences,
                "campus_preference",
                &serde_json::json!("hangzhou"),
                1000,
            )
            .unwrap();
        let _ = user_db.close();
    }

    #[tokio::test]
    async fn 缓存用量与清理独立于网络写锁且保留用户库与历史库() {
        let root =
            ubaa_test_support::test_temp_dir("ubaa-bridge-cache-usage-clear").expect("temp dir");
        let account = "0123456789abcdef0123456789abcdef".to_owned();
        let raw_key = [8u8; 32];
        let key = AccountKey::from_bytes(raw_key);
        seed_cache_and_user_db(&root, &account, &key);

        // 同时打开 ai.sqlite，确认 clear_cache 不触碰 ai.sqlite 与 user.sqlite。
        let history = ubaa_ai::History::open(&root, &account, &key).unwrap();
        let conv_id = history.create("svc-1", "保留对话").unwrap();
        assert_ne!(conv_id, "");

        let (client, snapshot) = BridgeClient::open_account(
            root.to_string_lossy().into_owned(),
            account.clone(),
            "synthetic".into(),
            raw_key.to_vec(),
        )
        .unwrap();
        assert_eq!(
            snapshot
                .initial_prefs
                .get("campus_preference")
                .map(String::as_str),
            Some("\"hangzhou\"")
        );

        let baseline = GradeScoreBaseline {
            term_code: "2026-2027-1".into(),
            term_name: "2026秋".into(),
            scores: vec![GradeScoreEntry {
                key: "code:synthetic".into(),
                course_name: Some("高等数学".into()),
                course_code: Some("synthetic".into()),
                score: Some("89".into()),
            }],
        };
        let first = tokio::time::timeout(
            crate::TEST_HANG_TIMEOUT,
            client.compare_and_update_grade_baseline(
                ConnectionMode::Direct,
                baseline,
                GradeBaselineDegree::Undergraduate,
            ),
        )
        .await
        .expect("grade baseline write must not wait on network write lock")
        .unwrap();
        assert!(first.notice.is_none());

        client
            .set_judge_link("2026-2027-1".into(), "course-1".into(), false)
            .await
            .unwrap();
        assert_eq!(client.cache_usage().await.unwrap().entry_count, 1);
        tokio::time::timeout(crate::TEST_HANG_TIMEOUT, client.clear_cache(false))
            .await
            .expect("clear_cache must not wait on network lock")
            .unwrap();

        assert_eq!(client.cache_usage().await.unwrap().entry_count, 0);
        assert_eq!(
            client
                .read_grade_score_baseline(
                    "2026-2027-1".into(),
                    Some(GradeBaselineDegree::Undergraduate),
                )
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
        let user_db = core::UserDb::open(&root, &account, &key).unwrap();
        assert_eq!(
            user_db
                .read_value(ValueDomain::Preferences, "campus_preference")
                .unwrap(),
            Some(serde_json::json!("hangzhou"))
        );
        let _ = user_db.close();
        drop(history);
        let paths = AccountPaths::new(&root, AccountId::parse(&account).unwrap());
        assert!(paths.ai_db().exists());

        client.dispose().await.unwrap();
        clear_account_data(root.to_string_lossy().into_owned(), account)
            .await
            .unwrap();
        assert!(!paths.account_dir().exists());
    }

    #[tokio::test]
    async fn 成绩基线比较往返检测分数变化() {
        let root = ubaa_test_support::test_temp_dir("ubaa-bridge-grade-compare").expect("temp dir");
        let account = "0123456789abcdef0123456789abcdef".to_owned();
        let raw_key = [0x11u8; 32];
        let (client, _) = BridgeClient::open_account(
            root.to_string_lossy().into_owned(),
            account.clone(),
            "synthetic".into(),
            raw_key.to_vec(),
        )
        .unwrap();
        let make = |score: &str| GradeScoreBaseline {
            term_code: "2026-2027-1".into(),
            term_name: "2026秋".into(),
            scores: vec![GradeScoreEntry {
                key: "code:synthetic".into(),
                course_name: Some("高等数学".into()),
                course_code: Some("synthetic".into()),
                score: Some(score.into()),
            }],
        };
        let empty = client
            .compare_and_update_undergraduate_grade_baseline(
                ConnectionMode::Direct,
                "2026-2027-1".into(),
                "2026秋".into(),
                GradeData {
                    term_code: "2026-2027-1".into(),
                    ..Default::default()
                },
            )
            .await
            .unwrap();
        assert!(empty.notice.is_none() && empty.baseline.scores.is_empty());
        let first = client
            .compare_and_update_grade_baseline(
                ConnectionMode::Direct,
                make("89"),
                GradeBaselineDegree::Undergraduate,
            )
            .await
            .unwrap();
        assert_eq!(first.changes().len(), 1);

        let second = client
            .compare_and_update_grade_baseline(
                ConnectionMode::Direct,
                make("95"),
                GradeBaselineDegree::Undergraduate,
            )
            .await
            .unwrap();
        let notice = second.notice.expect("score change should emit notice");
        assert_eq!(notice.changes.len(), 1);
        assert_eq!(notice.changes[0].course_name, "高等数学");
        assert_eq!(notice.changes[0].old_score.as_deref(), Some("89"));
        assert_eq!(notice.changes[0].new_score.as_deref(), Some("95"));
        assert_eq!(
            client.list_grade_score_baselines().await.unwrap(),
            [SeededGradeBaseline {
                degree: GradeBaselineDegree::Undergraduate,
                baseline: make("95")
            }]
        );
        let directory = root.to_string_lossy().into_owned();
        let events = client
            .consume_background_grade_events(directory.clone(), account.clone(), vec![7; 32])
            .await
            .unwrap();
        assert_eq!(events, Vec::<GradeScoreNotice>::new());
        for (id, key) in [
            (account, vec![7; 31]),
            ("abcde0123456789abcdef0123456789a".into(), vec![7; 32]),
        ] {
            assert!(
                client
                    .consume_background_grade_events(directory.clone(), id, key)
                    .await
                    .is_err()
            );
        }
        client.dispose().await.unwrap();
    }

    #[tokio::test]
    async fn 临时模式不在accounts目录下创建任何文件() {
        let root = ubaa_test_support::test_temp_dir("ubaa-bridge-ephemeral").expect("temp dir");
        let client = BridgeClient::open_ephemeral(root.to_string_lossy().into_owned()).unwrap();
        assert!(client.is_ephemeral());
        client
            .bind_account_generation(1, false, Some("student-ephemeral".into()))
            .unwrap();
        let snapshot = client
            .activate_ephemeral_account("student-ephemeral".into())
            .await
            .unwrap();
        assert!(snapshot.initial_prefs.is_empty());
        assert!(client.is_ephemeral());
        client.clear_cache(true).await.unwrap();
        assert!(!root.join("accounts").exists());
        client.logout().await.unwrap();
        client.dispose().await.unwrap();
        assert!(!root.join("accounts").exists());
    }

    #[tokio::test]
    async fn 彻底清除账号目录关闭全部句柄且不留_wal_残留() {
        let root = ubaa_test_support::test_temp_dir("ubaa-bridge-clear-account").expect("temp dir");
        let account = "0123456789abcdef0123456789abcdef".to_owned();
        let raw_key = [0x55u8; 32];
        let (client, _) = BridgeClient::open_account(
            root.to_string_lossy().into_owned(),
            account.clone(),
            "synthetic".into(),
            raw_key.to_vec(),
        )
        .unwrap();
        client
            .bind_account_generation(1, true, Some("synthetic".into()))
            .unwrap();
        let sync_store = crate::api::cloud_sync::BridgeSyncStore::open(
            root.to_string_lossy().into_owned(),
            account.clone(),
            raw_key.to_vec(),
        )
        .await
        .unwrap();
        sync_store
            .write_value(
                ValueDomain::Preferences,
                "campus_preference".into(),
                "\"beijing\"".into(),
                100,
            )
            .await
            .unwrap();
        let agenda = crate::api::agenda::BridgeAgendaStore::open(
            root.to_string_lossy().into_owned(),
            account.clone(),
        )
        .await
        .unwrap();
        let ai_history = crate::api::ai::history::BridgeAiHistory::open(
            root.to_string_lossy().into_owned(),
            account.clone(),
            raw_key.to_vec(),
        )
        .await
        .unwrap();
        let _ = ai_history.list().await.unwrap();

        let account_dir =
            AccountPaths::new(&root, AccountId::parse(&account).unwrap()).account_dir();
        assert!(account_dir.exists());

        // 关闭客户端、同步库与日程句柄；AI 池句柄由 clear_account_data 统一关闭。
        sync_store.close().await.unwrap();
        agenda.close().await.unwrap();
        client.logout().await.unwrap();
        client.dispose().await.unwrap();

        clear_account_data(root.to_string_lossy().into_owned(), account)
            .await
            .unwrap();
        assert!(!account_dir.exists());
        assert!(ai_history.list().await.is_err());
    }
}
