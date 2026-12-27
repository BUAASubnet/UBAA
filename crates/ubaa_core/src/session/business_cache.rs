//! 只读 worker 在同一账号与路线内共享的业务会话材料。
mod cookies;
mod file;
mod writer;
pub(crate) use cookies::reusable_cookie_scope;

use super::{FileSessionStore, StoredCookie};
use crate::domain::{CampusArea, ConnectionMode};
use crate::error::Result;
use crate::internal::route_state::{
    RouteFeatureState, SpocCredential, StudentKind, YgdkCredential,
};
use serde::{Deserialize, Serialize};
use std::sync::{
    Arc, Mutex, MutexGuard, Weak,
    atomic::{AtomicBool, AtomicU64, Ordering},
};

#[derive(Clone, Copy, Deserialize, Eq, Ord, PartialEq, PartialOrd, Serialize)]
#[serde(rename_all = "lowercase")]
pub(crate) enum BusinessScope {
    Byxt,
    Portal,
    Identity,
    Spoc,
    Ygdk,
    Campus,
    /// 杭州空间预约（hzsm）业务令牌：建立需经 hzsso 与北航 CAS 十余次往返，
    /// 只读 worker 重建后复用，避免每次切换场地都重新登录。
    HzCgyy,
}

impl BusinessScope {
    pub(crate) const ALL: [Self; 7] = [
        Self::Byxt,
        Self::Portal,
        Self::Identity,
        Self::Spoc,
        Self::Ygdk,
        Self::Campus,
        Self::HzCgyy,
    ];

    pub(crate) const fn ttl_seconds(self) -> Option<i64> {
        match self {
            Self::Byxt | Self::Portal => None,
            Self::Identity | Self::Campus => Some(7 * 24 * 60 * 60),
            Self::Spoc => Some(3 * 60 * 60),
            Self::Ygdk => Some(12 * 60 * 60),
            // 令牌有效期无证据，取保守值；过期时请求收到认证失效会清除并重新登录一次。
            Self::HzCgyy => Some(2 * 60 * 60),
        }
    }

    pub(crate) fn is_expired(self, saved_at: i64, now: i64) -> bool {
        if saved_at > now {
            return true;
        }
        let Some(ttl) = self.ttl_seconds() else {
            return false;
        };
        now.saturating_sub(saved_at) > ttl
    }

    pub(crate) fn owns(self, route: ConnectionMode, cookie: &StoredCookie) -> bool {
        let host = match self {
            Self::Byxt => "byxt.buaa.edu.cn",
            Self::Portal => "it.buaa.edu.cn",
            Self::Identity | Self::Spoc | Self::Ygdk | Self::Campus | Self::HzCgyy => return false,
        };
        reusable_cookie_scope(route, cookie) == Some(host)
    }
}

#[derive(Clone, Debug, Deserialize, Serialize)]
#[serde(rename_all = "lowercase")]
pub(crate) enum BusinessMaterial {
    Cookies(Vec<StoredCookie>),
    Identity(StudentKind),
    Spoc(SpocCredential),
    Ygdk(YgdkCredential),
    Campus(CampusArea),
    HzCgyy(HzCgyyToken),
}

/// hzsm 业务令牌；`Debug` 不输出令牌内容。
#[derive(Clone, Deserialize, Eq, PartialEq, Serialize)]
#[serde(transparent)]
pub(crate) struct HzCgyyToken(pub(crate) String);

impl std::fmt::Debug for HzCgyyToken {
    fn fmt(&self, formatter: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        formatter.write_str("HzCgyyToken([已隐藏])")
    }
}

impl BusinessMaterial {
    pub(crate) fn is_expired_at(&self, now: i64) -> bool {
        match self {
            Self::Spoc(credential) => credential.is_jwt_expired_at(now),
            Self::Cookies(_)
            | Self::Identity(_)
            | Self::Ygdk(_)
            | Self::Campus(_)
            | Self::HzCgyy(_) => false,
        }
    }

    fn matches(&self, other: &Self) -> bool {
        match (self, other) {
            (Self::Cookies(left), Self::Cookies(right)) => {
                left.len() == right.len()
                    && left
                        .iter()
                        .all(|cookie| right.iter().any(|other| cookie.same_for_persistence(other)))
            }
            (Self::Identity(left), Self::Identity(right)) => left == right,
            (Self::Spoc(left), Self::Spoc(right)) => left == right,
            (Self::Ygdk(left), Self::Ygdk(right)) => left == right,
            (Self::Campus(left), Self::Campus(right)) => left == right,
            (Self::HzCgyy(left), Self::HzCgyy(right)) => left == right,
            _ => false,
        }
    }

    // 拒绝只针对请求实际携带的凭据。身份和校区是查询结果，不接受认证拒绝。
    fn rejected_by(&self, rejected: &Self) -> bool {
        match (self, rejected) {
            (Self::Spoc(current), Self::Spoc(old)) => current.token == old.token,
            (Self::Ygdk(current), Self::Ygdk(old)) => {
                current.uid == old.uid && current.token == old.token
            }
            (Self::HzCgyy(current), Self::HzCgyy(old)) => current == old,
            (Self::Cookies(_), Self::Cookies(_)) => self.matches(rejected),
            _ => false,
        }
    }

    fn for_scope(mut self, route: ConnectionMode, scope: BusinessScope) -> Option<Self> {
        match (scope, &mut self) {
            (BusinessScope::Byxt | BusinessScope::Portal, Self::Cookies(cookies)) => {
                cookies.retain(|cookie| scope.owns(route, cookie));
                if cookies.is_empty() {
                    return None;
                }
            }
            (BusinessScope::Identity, Self::Identity(_))
            | (BusinessScope::Spoc, Self::Spoc(_))
            | (BusinessScope::Ygdk, Self::Ygdk(_))
            | (BusinessScope::Campus, Self::Campus(_))
            | (BusinessScope::HzCgyy, Self::HzCgyy(_)) => {}
            _ => return None,
        }
        Some(self)
    }
}

pub(crate) fn same_material(
    left: Option<&BusinessMaterial>,
    right: Option<&BusinessMaterial>,
) -> bool {
    match (left, right) {
        (Some(left), Some(right)) => left.matches(right),
        (None, None) => true,
        _ => false,
    }
}

#[derive(Clone, Default)]
pub(crate) struct BusinessSeed {
    pub(crate) version: u64,
    pub(crate) material: Option<BusinessMaterial>,
    pub(crate) saved_at: i64,
    source: Option<SeedSource>,
    pending: Option<Arc<AtomicBool>>,
}

#[derive(Clone)]
pub(crate) struct SeedSource {
    pub(crate) state: Weak<RouteFeatureState>,
    pub(crate) lifecycle_generation: u64,
}

impl SeedSource {
    fn is_current(&self) -> bool {
        self.state
            .upgrade()
            .is_some_and(|state| state.lifecycle_generation() == self.lifecycle_generation)
    }
}

impl BusinessSeed {
    fn invalidate(&mut self) {
        self.version = self.version.saturating_add(1);
        self.material = None;
        self.source = None;
        self.pending = None;
    }
}

pub(crate) type BusinessSeeds = [BusinessSeed; BusinessScope::ALL.len()];

type ClearNonce = [u8; 16];
type ContentVersion = [u8; 16];

#[derive(Clone, Copy)]
pub(crate) enum Invalidation {
    RevokeAll,
    RevokeRoute(ConnectionMode),
    AccountChanged,
    SameAccountLogin(ConnectionMode),
}

impl Invalidation {
    fn routes(self) -> RevocationRoutes {
        match self {
            Self::RevokeRoute(route) | Self::SameAccountLogin(route) => {
                RevocationRoutes::One(route)
            }
            Self::RevokeAll | Self::AccountChanged => RevocationRoutes::Both,
        }
    }
}

#[derive(Clone, Copy, PartialEq, Eq)]
enum RevocationRoutes {
    One(ConnectionMode),
    Both,
}

#[derive(Clone, Copy, PartialEq)]
pub(crate) struct BusinessCacheStamp {
    generation: u64,
    nonce: Option<ClearNonce>,
    versions: [u64; BusinessScope::ALL.len()],
}

#[derive(Default)]
struct RouteSeeds {
    entries: BusinessSeeds,
    observed: Option<(Option<ClearNonce>, Option<ContentVersion>)>,
}

#[derive(Default)]
struct State {
    account: Option<String>,
    direct: RouteSeeds,
    webvpn: RouteSeeds,
    generation: Arc<AtomicU64>,
    writer: writer::Writer,
    conflicted: bool,
    pending_revocation: Option<RevocationRoutes>,
    cached_file: Option<(file::FileStamp, Option<file::Document>)>,
    #[cfg(test)]
    before_revocation: Option<Box<dyn FnOnce() + Send>>,
    #[cfg(test)]
    before_file_job: Option<Box<dyn FnOnce() + Send>>,
}

impl State {
    fn route(&mut self, route: ConnectionMode) -> &mut RouteSeeds {
        match route {
            ConnectionMode::Direct => &mut self.direct,
            ConnectionMode::WebVpn => &mut self.webvpn,
        }
    }

    fn invalidate(&mut self, route: ConnectionMode) {
        let seeds = self.route(route);
        for entry in &mut seeds.entries {
            entry.invalidate();
        }
        seeds.observed = None;
    }

    fn invalidate_all(&mut self) {
        self.generation.fetch_add(1, Ordering::AcqRel);
        self.invalidate(ConnectionMode::Direct);
        self.invalidate(ConnectionMode::WebVpn);
    }

    fn accepts(
        &mut self,
        account: &str,
        route: ConnectionMode,
        stamp: &BusinessCacheStamp,
    ) -> bool {
        !self.conflicted
            && self.pending_revocation.is_none()
            && self.generation.load(Ordering::Acquire) == stamp.generation
            && self.account.as_deref() == Some(account)
            && self
                .route(route)
                .observed
                .is_some_and(|(nonce, _)| nonce == stamp.nonce)
    }
}

pub(crate) struct BusinessSessionCache {
    file: Arc<file::BusinessSessionFile>,
    state: Mutex<State>,
}

impl BusinessSessionCache {
    pub(crate) fn new(store: &FileSessionStore) -> Self {
        Self {
            file: Arc::new(file::BusinessSessionFile::new(store.directory())),
            state: Mutex::default(),
        }
    }

    #[cfg(test)]
    pub(crate) fn wait_for_pending_writes(&self) {
        self.lock().writer.drain();
    }

    fn lock(&self) -> MutexGuard<'_, State> {
        self.state
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
    }

    /// 在发出业务请求前记录各范围的版本。这里只读内存，不触发文件加载。
    pub(crate) fn rejection_stamp(&self, route: ConnectionMode) -> Option<BusinessCacheStamp> {
        let mut state = self.lock();
        let generation = state.generation.load(Ordering::Acquire);
        let seeds = state.route(route);
        Some(BusinessCacheStamp {
            generation,
            nonce: seeds.observed?.0,
            versions: seeds.entries.each_ref().map(|entry| entry.version),
        })
    }

    pub(crate) fn seeds(
        &self,
        account: &str,
        route: ConnectionMode,
        now: i64,
    ) -> (BusinessCacheStamp, BusinessSeeds) {
        let mut state = self.lock();
        if state.conflicted || state.pending_revocation.is_some() {
            return (
                BusinessCacheStamp {
                    generation: state.generation.load(Ordering::Acquire),
                    nonce: None,
                    versions: [0; BusinessScope::ALL.len()],
                },
                state.route(route).entries.clone(),
            );
        }
        if state.account.as_deref() != Some(account) {
            state.invalidate_all();
            state.account = Some(account.to_owned());
        }
        let generation = state.generation.load(Ordering::Acquire);
        // 在读磁盘前取完成状态，避免把读到旧文件后刚提交的条目当成已加载条目。
        let pending = state.route(route).entries.each_ref().map(|entry| {
            entry
                .pending
                .as_ref()
                .is_some_and(|job| !job.load(Ordering::Acquire))
        });
        let prev_stamp = state.cached_file.as_ref().map(|(stamp, _)| stamp);
        let Ok(read_result) = self.file.read_if_changed(prev_stamp) else {
            tracing::warn!("业务会话缓存读取失败");
            state.cached_file = None;
            state.invalidate(route);
            return (
                BusinessCacheStamp {
                    generation,
                    nonce: None,
                    versions: [0; BusinessScope::ALL.len()],
                },
                state.route(route).entries.clone(),
            );
        };
        if let file::CachedRead::Updated(stamp, doc) = read_result {
            state.cached_file = Some((stamp, doc));
        }
        let mut document = state.cached_file.as_ref().and_then(|(_, doc)| doc.clone());
        let observed = (
            document.as_ref().and_then(|document| document.nonce(route)),
            document
                .as_ref()
                .map(|document| document.content_version(route)),
        );
        let seeds = state.route(route);
        let revoked = seeds.observed.is_none_or(|(nonce, _)| nonce != observed.0);
        let content_changed = seeds.observed != Some(observed);
        let entries = document
            .as_mut()
            .filter(|document| document.account.as_deref() == Some(account))
            .map(|document| document.route(route));
        for (scope, in_flight) in BusinessScope::ALL.into_iter().zip(pending) {
            let slot = &mut seeds.entries[scope as usize];
            if !revoked && in_flight {
                continue;
            }
            if content_changed || slot.pending.is_some() {
                let entry = entries.as_ref().and_then(|entries| entries.get(&scope));
                // 同一路线的其他业务写回不应让当前请求的拒绝失效。
                if !revoked
                    && entry.is_some_and(|entry| {
                        slot.saved_at == entry.saved_at
                            && same_material(slot.material.as_ref(), Some(&entry.material))
                    })
                {
                    slot.pending = None;
                    slot.source = None;
                    continue;
                }
                slot.invalidate();
                if let Some(entry) = entry {
                    slot.saved_at = entry.saved_at;
                    slot.material = entry.material.clone().for_scope(route, scope);
                }
            }
        }
        seeds.observed = Some(observed);
        for (scope, seed) in BusinessScope::ALL.into_iter().zip(&mut seeds.entries) {
            if seed.material.as_ref().is_some_and(|material| {
                scope.is_expired(seed.saved_at, now)
                    || material.is_expired_at(now)
                    || seed
                        .source
                        .as_ref()
                        .is_some_and(|source| !source.is_current())
            }) {
                seed.invalidate();
            }
        }
        (
            BusinessCacheStamp {
                generation,
                nonce: observed.0,
                versions: seeds.entries.each_ref().map(|entry| entry.version),
            },
            seeds.entries.clone(),
        )
    }

    #[cfg(test)]
    fn write(
        &self,
        account: &str,
        stamp: BusinessCacheStamp,
        route: ConnectionMode,
        changes: Vec<(BusinessScope, Option<BusinessMaterial>)>,
        saved_at: i64,
        current: impl FnOnce() -> bool + Send + 'static,
    ) -> Option<BusinessSeeds> {
        let dated = changes
            .into_iter()
            .map(|(scope, material)| (scope, material.map(|item| (item, saved_at))))
            .collect();
        self.write_after_revision_check(
            account,
            stamp,
            route,
            dated,
            (true, || true, current, None),
        )
    }

    pub(crate) fn write_after_revision_check(
        &self,
        account: &str,
        stamp: BusinessCacheStamp,
        route: ConnectionMode,
        changes: Vec<(BusinessScope, Option<(BusinessMaterial, i64)>)>,
        persistence: (
            bool,
            impl FnOnce() -> bool + Send + 'static,
            impl FnOnce() -> bool + Send + 'static,
            Option<SeedSource>,
        ),
    ) -> Option<BusinessSeeds> {
        let mut state = self.lock();
        if !state.accepts(account, route, &stamp) {
            return None;
        }
        let (persist, revision_current, lifecycle_current, source) = persistence;
        let pending_job = if persist {
            let account = account.to_owned();
            let pending = changes.clone();
            let generation = Arc::clone(&state.generation);
            #[cfg(test)]
            let before_file_job = state.before_file_job.take();
            let job = Arc::new(AtomicBool::new(false));
            let completed = Arc::clone(&job);
            if !state.writer.submit(&self.file, move |file| {
                if revision_current() {
                    #[cfg(test)]
                    if let Some(pause) = before_file_job {
                        pause();
                    }
                    if file
                        .write(&account, route, stamp.nonce, &pending, || {
                            generation.load(Ordering::Acquire) == stamp.generation
                                && lifecycle_current()
                        })
                        .is_err()
                    {
                        tracing::warn!("业务会话缓存写回失败");
                    }
                }
                completed.store(true, Ordering::Release);
            }) {
                tracing::warn!("业务会话缓存写回失败");
                return None;
            }
            Some(job)
        } else {
            None
        };
        let route_seeds = state.route(route);
        let entries = &mut route_seeds.entries;
        for (scope, entry) in changes {
            let slot = &mut entries[scope as usize];
            slot.version = slot.version.saturating_add(1);
            match entry {
                Some((material, saved_at)) => {
                    slot.saved_at = saved_at;
                    slot.material = Some(material);
                }
                None => {
                    slot.material = None;
                }
            }
            slot.source.clone_from(&source);
            slot.pending.clone_from(&pending_job);
        }
        Some(entries.clone())
    }

    pub(crate) fn reject(
        &self,
        account: &str,
        stamp: BusinessCacheStamp,
        route: ConnectionMode,
        scope: BusinessScope,
        rejected: BusinessMaterial,
        persist: bool,
    ) -> bool {
        let mut state = self.lock();
        if !state.accepts(account, route, &stamp) {
            return false;
        }
        let entry = &mut state.route(route).entries[scope as usize];
        if entry.version != stamp.versions[scope as usize]
            || !entry
                .material
                .as_ref()
                .is_some_and(|current| current.rejected_by(&rejected))
        {
            return true;
        }
        let saved_at = entry.saved_at;
        entry.invalidate();
        if !persist {
            return true;
        }
        let generation = Arc::clone(&state.generation);
        let account = account.to_owned();
        #[cfg(test)]
        let before_file_job = state.before_file_job.take();
        let queued = state.writer.submit(&self.file, move |file| {
            #[cfg(test)]
            if let Some(pause) = before_file_job {
                pause();
            }
            if file
                .reject(
                    &account,
                    route,
                    stamp.nonce,
                    scope,
                    (saved_at, &rejected),
                    || generation.load(Ordering::Acquire) == stamp.generation,
                )
                .is_err()
            {
                tracing::warn!("业务会话缓存失效写回失败");
            }
        });
        if !queued {
            tracing::warn!("业务会话缓存失效写回失败");
        }
        queued
    }

    pub(crate) fn invalidate(&self, event: Invalidation) -> Result<()> {
        let mut state = self.lock();
        if state.conflicted {
            return Err(crate::error::UbaaError::session_conflict());
        }
        #[cfg(test)]
        if let Some(before_revocation) = state.before_revocation.take() {
            before_revocation();
        }
        let requested = event.routes();
        let routes = match state.pending_revocation {
            Some(pending) if pending != requested => RevocationRoutes::Both,
            _ => requested,
        };
        let result = revoke(&self.file, routes);
        if result.is_err() || state.pending_revocation.is_some() {
            state.invalidate_all();
        } else {
            match routes {
                RevocationRoutes::One(route) => state.invalidate(route),
                RevocationRoutes::Both => state.invalidate_all(),
            }
        }
        state.pending_revocation = result.is_err().then_some(routes);
        result
    }

    pub(crate) fn discard_seeds(&self) {
        self.lock().invalidate_all();
    }

    pub(crate) fn discard_on_conflict(&self) {
        let mut state = self.lock();
        state.invalidate_all();
        state.account = None;
        state.conflicted = true;
    }
}

pub(crate) fn revoke_disk(store: &FileSessionStore, event: Invalidation) -> Result<()> {
    revoke(
        &file::BusinessSessionFile::new(store.directory()),
        event.routes(),
    )
}

fn revoke(file: &file::BusinessSessionFile, routes: RevocationRoutes) -> Result<()> {
    match routes {
        RevocationRoutes::One(route) => file.clear_route(route),
        RevocationRoutes::Both => file.clear(),
    }
}
#[cfg(test)]
mod tests;
