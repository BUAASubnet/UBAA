//! 保存已核验的主会话及处理主会话槽撤销。

use std::sync::Arc;

use crate::error::{Result, UbaaError};
use crate::session::business_cache::Invalidation;
use crate::session::{DualSessionMutation, RouteSessionSnapshot};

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
        if let Some(original) = self.original.take() {
            self.runtime.with_jar_write(|jar| {
                if self.runtime.authentication_generation() == self.generation
                    && self.runtime.check_session_owner().is_ok()
                {
                    *jar = original;
                }
            });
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
        self.with_jar_write(|jar| {
            jar.retain(|cookie| {
                !cookie.domain.eq_ignore_ascii_case("bhpan.buaa.edu.cn")
                    && !crate::features::bhpan::auth::is_oauth_token_cookie(cookie)
            });
        });
        let times = self.refresh_main_session(
            clear_workflow,
            Some(self.login_revocation(verified_account)),
        )?;
        self.adopt_interactive_login_cookies()?;
        Ok(times)
    }

    fn refresh_main_session(
        &mut self,
        clear_workflow: &mut (dyn FnMut() + Send),
        revocation: Option<Invalidation>,
    ) -> Result<(i64, i64)> {
        self.check_authentication_scope()?;
        let revision = self.current_session_revision();
        let now = now_seconds_at(self.now())?;
        let (authenticated_at, persisted_snapshot) = {
            let meta = self
                .shared
                .meta
                .read()
                .unwrap_or_else(std::sync::PoisonError::into_inner);
            let authenticated_at = meta.authenticated_at.unwrap_or(now);
            (authenticated_at, meta.persisted_authentication.clone())
        };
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
        }
        let snapshot = (!matches_persisted).then(|| RouteSessionSnapshot {
            cookies: self.with_jar_read(persistable_cookies),
            authenticated_at,
            last_activity: now,
        });
        self.persist_main_session_cas(
            revision,
            snapshot,
            revocation,
            (authenticated_at, now),
            clear_workflow,
        )
    }

    fn persist_main_session_cas(
        &mut self,
        revision: u64,
        snapshot: Option<RouteSessionSnapshot>,
        revocation: Option<Invalidation>,
        times: (i64, i64),
        clear_workflow: &mut (dyn FnMut() + Send),
    ) -> Result<(i64, i64)> {
        let shared = Arc::clone(&self.shared);
        let _store_guard = shared
            .session_store_lock
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        self.check_session_owner()?;
        self.check_consumer()?;
        if let Some(login) = &self.interactive_login_scope {
            login.ensure_active()?;
        }
        if revision != self.current_session_revision() {
            return Err(UbaaError::replaced_session());
        }
        let _permit = self
            .account_fence
            .as_ref()
            .map(crate::facade::AccountFence::acquire)
            .transpose()?;
        let result = if let Some(snapshot) = &snapshot {
            shared
                .store
                .compare_exchange_with_revocation(revision, Some(snapshot), revocation)
                .and_then(|mutation| match mutation {
                    DualSessionMutation::Applied { revision } => {
                        shared.set_session_revision(revision);
                        Ok(())
                    }
                    DualSessionMutation::Conflict => Err(session_conflict()),
                })
        } else {
            self.check_revision_without_save(revision, revocation)
        };
        if let Err(error) = result {
            self.clear_memory(false);
            clear_workflow();
            return Err(error);
        }
        let mut meta = shared
            .meta
            .write()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        crate::facade::AccountFence::check_delivery(self.account_fence.as_ref())?;
        if meta.authentication_generation != self.authentication_generation {
            return Err(UbaaError::replaced_session());
        }
        meta.authenticated_at = Some(times.0);
        meta.last_activity = Some(times.1);
        if let Some(snapshot) = snapshot {
            meta.persisted_authentication = Some(Arc::new(snapshot));
        }
        Ok(times)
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
                self.account_fence
                    .as_ref()
                    .and_then(crate::facade::AccountFence::account_identity)
                    .is_some_and(|expected| expected.eq_ignore_ascii_case(account))
            });
        if matches || matches_bound {
            Invalidation::SameAccountLogin(self.mode())
        } else {
            Invalidation::AccountChanged
        }
    }

    fn check_revision_without_save(
        &self,
        revision: u64,
        event: Option<Invalidation>,
    ) -> Result<()> {
        let store = &self.shared.store;
        let Some(event) = event else {
            return if store.is_revision_current(revision)? {
                Ok(())
            } else {
                Err(session_conflict())
            };
        };
        if store.revoke_business_for_login(revision, event)?.is_err() {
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
        session: (u64, uuid::Uuid),
        clear_workflow: impl FnOnce(),
    ) -> Result<()> {
        self.clear_session(session, false, clear_workflow)
    }

    pub(crate) fn clear_session(
        &mut self,
        (revision, authentication): (u64, uuid::Uuid),
        expired: bool,
        clear_workflow: impl FnOnce(),
    ) -> Result<()> {
        let shared = Arc::clone(&self.shared);
        crate::facade::AccountFence::check_delivery(self.account_fence.as_ref())?;
        let _store_guard = shared
            .session_store_lock
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        let _permit = self
            .account_fence
            .as_ref()
            .map(crate::facade::AccountFence::acquire)
            .transpose()?;
        if revision != shared.current_session_revision()
            || authentication != shared.authentication_generation()
        {
            return Ok(());
        }
        match shared.store.compare_exchange(revision, None)? {
            DualSessionMutation::Applied { revision } => {
                shared.set_session_revision(revision);
                self.clear_memory(expired);
                clear_workflow();
                Ok(())
            }
            DualSessionMutation::Conflict => Err(session_conflict()),
        }
    }
}

pub(crate) fn is_iclass_cookie(cookie: &crate::session::StoredCookie) -> bool {
    cookie
        .domain
        .trim_start_matches('.')
        .eq_ignore_ascii_case("iclass.buaa.edu.cn")
}

pub(crate) fn is_non_persistable_business_cookie(cookie: &crate::session::StoredCookie) -> bool {
    let domain = cookie.domain.trim_start_matches('.');
    matches!(
        cookie.name.as_str(),
        "sso_buaa_zhjs_token" | "sso_buaa_h3i_token"
    ) || (cookie.name == "logout_flag" && domain.eq_ignore_ascii_case("buaa.edu.cn"))
        || domain.eq_ignore_ascii_case("cgyy.buaa.edu.cn")
        || domain.eq_ignore_ascii_case("hzsm.buaa.edu.cn")
        || is_iclass_cookie(cookie)
}

fn persistable_cookies(jar: &crate::session::CookieJar) -> Vec<crate::session::StoredCookie> {
    jar.cookies()
        .iter()
        .filter(|cookie| !is_non_persistable_business_cookie(cookie))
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

#[cfg(test)]
mod tests {
    use super::*;
    use crate::facade::{AccountFence, ConnectionMode, UbaaClient, testing::PanicTransport};
    use crate::session::{FileSessionStore, StoredCookie};

    #[tokio::test]
    async fn 注销或撤销后已准备好的认证快照不能写回() {
        for logout in [false, true] {
            let root = ubaa_test_support::test_temp_dir("stale_session_cas").unwrap();
            let store = FileSessionStore::new(&root).unwrap();
            let client = UbaaClient::with_routing(
                PanicTransport,
                PanicTransport,
                store.clone(),
                None,
                crate::facade::testing::TestProbe::Never,
            )
            .unwrap();
            let fence = AccountFence::new(1);
            if !logout {
                client.bind_account_fence(Some(fence.clone()));
            }
            let mut old = client.runtime_for(ConnectionMode::Direct);
            let revision = old.current_session_revision();
            let prepared = RouteSessionSnapshot {
                authenticated_at: 1,
                last_activity: 1,
                cookies: vec![StoredCookie::fixture("SESSION", "old")],
            };
            if logout {
                client.logout().await.unwrap();
            } else {
                fence.revoke();
            }
            let after = store.load_dual_versioned().unwrap();
            assert!(
                old.persist_main_session_cas(revision, Some(prepared), None, (1, 1), &mut || {})
                    .is_err()
            );
            assert_eq!(store.load_dual_versioned().unwrap(), after);
            assert!(!old.has_local_session());
        }
    }
}
