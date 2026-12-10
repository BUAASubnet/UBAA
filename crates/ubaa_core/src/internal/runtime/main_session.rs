//! 保存已核验的主会话及处理主会话槽撤销。

use std::sync::Arc;

use crate::error::Result;
use crate::session::business_cache::Invalidation;
use crate::session::{SessionMutation, SessionSnapshot};

use super::{ClientRuntime, now_seconds_at, session_conflict};

const SESSION_ACTIVITY_SAVE_INTERVAL_SECS: i64 = 60;

pub(crate) struct AuthCookieRollback<'a> {
    pub(crate) runtime: &'a mut ClientRuntime,
    original: Option<crate::session::CookieJar>,
    generation: uuid::Uuid,
}

impl AuthCookieRollback<'_> {
    pub(crate) fn commit(mut self) {
        self.original = None;
    }
}

impl Drop for AuthCookieRollback<'_> {
    fn drop(&mut self) {
        if self.runtime.authentication_generation() == self.generation
            && let Some(original) = self.original.take()
        {
            self.runtime.with_jar_write(|jar| *jar = original);
        }
    }
}

impl ClientRuntime {
    pub(crate) fn begin_auth_cookie_rollback(&mut self) -> AuthCookieRollback<'_> {
        let snapshot = self.with_jar_read(Clone::clone);
        AuthCookieRollback {
            original: Some(snapshot),
            generation: self.authentication_generation(),
            runtime: self,
        }
    }

    pub(crate) fn refresh_authentication(
        &mut self,
        clear_workflow: &mut (dyn FnMut() + Send),
    ) -> Result<(i64, i64)> {
        let revocation = {
            self.shared
                .meta
                .read()
                .unwrap_or_else(std::sync::PoisonError::into_inner)
                .persisted_authentication
                .is_none()
        }
        .then_some(Invalidation::AccountChanged);
        self.refresh_main_session(clear_workflow, revocation)
    }

    pub(crate) fn refresh_authentication_for_login(
        &mut self,
        clear_workflow: &mut (dyn FnMut() + Send),
        verified_account: Option<&str>,
    ) -> Result<(i64, i64)> {
        let times = self.refresh_main_session(
            clear_workflow,
            Some(self.login_revocation(verified_account)),
        )?;
        self.adopt_interactive_login_cookies();
        Ok(times)
    }

    fn refresh_main_session(
        &mut self,
        clear_workflow: &mut (dyn FnMut() + Send),
        revocation: Option<Invalidation>,
    ) -> Result<(i64, i64)> {
        self.check_authentication_scope()?;
        let now = now_seconds_at(self.now())?;
        let (authenticated_at, persisted_snapshot) = {
            let mut meta = self
                .shared
                .meta
                .write()
                .unwrap_or_else(std::sync::PoisonError::into_inner);
            let authenticated_at = meta.authenticated_at.unwrap_or(now);
            meta.authenticated_at = Some(authenticated_at);
            meta.last_activity = Some(now);
            (authenticated_at, meta.persisted_authentication.clone())
        };
        if self.readonly_generation.is_some() || self.is_primary_lane {
            self.ensure_session_revision()?;
            return Ok((authenticated_at, now));
        }
        let matches_persisted = persisted_snapshot.as_ref().is_some_and(|saved| {
            authenticated_at == saved.authenticated_at
                && now.saturating_sub(saved.last_activity) < SESSION_ACTIVITY_SAVE_INTERVAL_SECS
                && self.with_jar_read(|jar| {
                    cookies_match_persisted(&persistable_cookies(jar), &saved.cookies)
                })
        });
        if matches_persisted {
            #[cfg(test)]
            if let Some(before_revocation) = self
                .shared
                .before_login_revocation
                .lock()
                .unwrap_or_else(std::sync::PoisonError::into_inner)
                .take()
            {
                before_revocation();
            }
            if let Err(error) = self.check_revision_without_save(revocation) {
                self.clear_memory();
                clear_workflow();
                return Err(error);
            }
            let meta = self
                .shared
                .meta
                .read()
                .unwrap_or_else(std::sync::PoisonError::into_inner);
            self.authentication_generation = meta.authentication_generation;
            self.authentication_revoked = Arc::clone(&meta.authentication_revoked);
            return Ok((authenticated_at, now));
        }
        self.persist_main_session_cas(clear_workflow, revocation, authenticated_at, now)
    }

    fn persist_main_session_cas(
        &mut self,
        clear_workflow: &mut (dyn FnMut() + Send),
        revocation: Option<Invalidation>,
        authenticated_at: i64,
        now: i64,
    ) -> Result<(i64, i64)> {
        let cookies = self.with_jar_read(persistable_cookies);
        let snapshot = SessionSnapshot {
            mode: self.mode(),
            cookies,
            authenticated_at,
            last_activity: now,
        };
        let shared_account = self
            .shared
            .shared_account
            .read()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
            .clone();
        let _permit = shared_account
            .as_ref()
            .map(crate::facade::SharedAccountGuard::acquire)
            .transpose()?;
        let mutation = {
            let _store_guard = self
                .shared
                .session_store_lock
                .lock()
                .unwrap_or_else(std::sync::PoisonError::into_inner);
            let revision = self.current_session_revision();
            let result = match &self.shared.coordinated_store {
                Some(store) => {
                    store.compare_exchange_with_revocation(revision, Some(&snapshot), revocation)
                }
                None => self
                    .shared
                    .store
                    .compare_exchange(revision, Some(&snapshot)),
            };
            if let Ok(SessionMutation::Applied { revision: next }) = &result {
                self.shared.set_session_revision(*next);
            }
            result
        };
        let mutation = match mutation {
            Ok(mutation) => mutation,
            Err(error) => {
                self.clear_memory();
                clear_workflow();
                return Err(error);
            }
        };
        match mutation {
            SessionMutation::Applied { .. } => {
                let mut meta = self
                    .shared
                    .meta
                    .write()
                    .unwrap_or_else(std::sync::PoisonError::into_inner);
                meta.persisted_authentication = Some(Arc::new(snapshot));
                self.authentication_generation = meta.authentication_generation;
                self.authentication_revoked = Arc::clone(&meta.authentication_revoked);
                Ok((authenticated_at, now))
            }
            SessionMutation::Conflict => {
                self.clear_memory();
                clear_workflow();
                Err(session_conflict())
            }
        }
    }

    fn login_revocation(&self, verified_account: Option<&str>) -> Invalidation {
        let current = self.account_name().or_else(|| {
            self.shared
                .peer
                .get()
                .and_then(std::sync::Weak::upgrade)?
                .account_name()
        });
        let matches = current
            .as_deref()
            .zip(verified_account)
            .is_some_and(|(current, next)| current.eq_ignore_ascii_case(next));
        let matches_bound = current.is_none()
            && verified_account.is_some_and(|account| {
                self.shared
                    .shared_account
                    .read()
                    .unwrap_or_else(std::sync::PoisonError::into_inner)
                    .as_ref()
                    .and_then(crate::facade::SharedAccountGuard::account_identity)
                    .is_some_and(|expected| expected.eq_ignore_ascii_case(account))
            });
        if matches || matches_bound {
            Invalidation::SameAccountLogin(self.mode())
        } else {
            Invalidation::AccountChanged
        }
    }

    fn check_revision_without_save(&self, event: Option<Invalidation>) -> Result<()> {
        let (Some(event), Some(store)) = (event, &self.shared.coordinated_store) else {
            return self.ensure_session_revision();
        };
        let shared_account = self
            .shared
            .shared_account
            .read()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
            .clone();
        let _permit = shared_account
            .as_ref()
            .map(crate::facade::SharedAccountGuard::acquire)
            .transpose()?;
        let _store_guard = self
            .shared
            .session_store_lock
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        if store
            .revoke_business_for_login(self.current_session_revision(), event)?
            .is_err()
        {
            tracing::warn!("登录准备轮换业务会话缓存撤销令牌失败");
        }
        Ok(())
    }

    pub(crate) fn discard_library_loan_cookies(&mut self) -> Result<()> {
        let changed = self.with_jar_write(|jar| {
            let before = jar.cookies().len();
            jar.retain(|cookie| {
                cookie.domain != "space.lib.buaa.edu.cn"
                    || !matches!(cookie.name.as_str(), "meta-opac.session" | "_zte_sid_")
            });
            jar.cookies().len() != before
        });
        if !changed {
            return Ok(());
        }
        self.refresh_authentication(&mut || {}).map(|_| ())
    }

    pub(crate) fn discard_cgyy_beijing_session_cookies(&mut self) {
        self.with_jar_write(|jar| {
            jar.retain(|cookie| !cookie.domain.eq_ignore_ascii_case("cgyy.buaa.edu.cn"));
        });
    }

    pub(crate) fn clear_cookie_if_matches(
        &mut self,
        name: &str,
        request_url: &str,
        expected: &str,
    ) -> Result<bool> {
        let now = self.now();
        self.with_jar_write(|jar| jar.remove_if_matches(name, request_url, expected, now))
    }

    pub(crate) fn clear_with(&mut self, clear_workflow: impl FnOnce()) -> Result<()> {
        self.clear_with_session(self.session_stamp(), clear_workflow)
    }

    pub(crate) fn session_stamp(&self) -> (u64, uuid::Uuid) {
        (
            self.current_session_revision(),
            self.authentication_generation(),
        )
    }

    pub(crate) fn clear_with_session(
        &mut self,
        (revision, authentication): (u64, uuid::Uuid),
        clear_workflow: impl FnOnce(),
    ) -> Result<()> {
        if self.readonly_generation.is_some() || self.is_primary_lane {
            if !self.shared.store.revision_matches_for_cache(revision)? {
                return Err(session_conflict());
            }
            if authentication == self.shared.authentication_generation() {
                self.clear_memory();
                clear_workflow();
            }
            return Ok(());
        }
        let shared = Arc::clone(&self.shared);
        let shared_account = shared
            .shared_account
            .read()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
            .clone();
        let _permit = shared_account
            .as_ref()
            .map(crate::facade::SharedAccountGuard::acquire)
            .transpose()?;
        let _store_guard = shared
            .session_store_lock
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        if revision != shared.current_session_revision()
            || authentication != shared.authentication_generation()
        {
            return Ok(());
        }
        match shared.store.compare_exchange(revision, None)? {
            SessionMutation::Applied { revision } => {
                shared.set_session_revision(revision);
                self.clear_memory();
                clear_workflow();
                Ok(())
            }
            SessionMutation::Conflict => Err(session_conflict()),
        }
    }
}

pub(crate) fn is_cgyy_business_cookie(cookie: &crate::session::StoredCookie) -> bool {
    matches!(
        cookie.name.as_str(),
        "sso_buaa_zhjs_token" | "sso_buaa_h3i_token"
    ) || (cookie.name == "logout_flag" && cookie.domain.eq_ignore_ascii_case("buaa.edu.cn"))
        || cookie.domain.eq_ignore_ascii_case("cgyy.buaa.edu.cn")
        || cookie.domain.eq_ignore_ascii_case("hzsm.buaa.edu.cn")
}

fn persistable_cookies(jar: &crate::session::CookieJar) -> Vec<crate::session::StoredCookie> {
    jar.cookies()
        .iter()
        .filter(|cookie| !is_cgyy_business_cookie(cookie))
        .cloned()
        .collect()
}

fn cookies_match_persisted(
    current: &[crate::session::StoredCookie],
    saved: &[crate::session::StoredCookie],
) -> bool {
    current.len() == saved.len()
        && current
            .iter()
            .zip(saved)
            .all(|(left, right)| left.same_for_persistence(right))
}
