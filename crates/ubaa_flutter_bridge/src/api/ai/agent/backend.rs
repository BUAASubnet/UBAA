use crate::api::{agenda::BridgeAgendaStore, ai::memory::BridgeAiMemories, client::BridgeClient};
use crate::frb_generated::RustAutoOpaque;
use std::sync::Arc;
use ubaa_ai::{
    AiError,
    agent::{runtime::AgentBinding, tools::Campus},
};
use ubaa_core::facade::{AgendaStore, ConnectionMode, SharedAccountGuard};
use ubaa_tools::backend::{
    CampusClient, CampusClientSource, CoreCampusBackend, ReadError, ReadResult,
};

struct Source {
    client: BridgeClient,
    agenda: Option<AgendaStore>,
    account: String,
    guard: SharedAccountGuard,
    campus: Campus,
    route: Option<ConnectionMode>,
    online: bool,
}
impl CampusClientSource for Source {
    fn borrow(&self, account: &str, generation: u64) -> ReadResult<CampusClient> {
        if account != self.account
            || !self.guard.matches_generation(generation)
            || self.guard.check().is_err()
        {
            return Err(ReadError::Stale);
        }
        let client = self.client.current_client().map_err(|_| ReadError::Stale)?;
        let guard = client.shared_account_guard().ok_or(ReadError::Stale)?;
        let cache = self.client.local_cache().map_err(|_| ReadError::Stale)?;
        if !guard.same_scope(&self.guard)
            || guard.check().is_err()
            || cache
                .as_ref()
                .is_some_and(|cache| !cache.account_alias().eq_ignore_ascii_case(account))
            || self.agenda.as_ref().is_some_and(|store| {
                !store.account_alias().eq_ignore_ascii_case(account)
                    || !store.matches_sync_guard(Some(&self.guard))
            })
            || cache.is_none() && self.agenda.is_none()
        {
            return Err(ReadError::Stale);
        }
        let route =
            self.route
                .unwrap_or_else(|| match client.default_route_policy() {
                    ubaa_core::facade::RoutePolicy::WebVpn => ConnectionMode::WebVpn,
                    ubaa_core::facade::RoutePolicy::Auto
                        if client.active_routes() == [ConnectionMode::WebVpn] =>
                    {
                        ConnectionMode::WebVpn
                    }
                    ubaa_core::facade::RoutePolicy::Auto
                    | ubaa_core::facade::RoutePolicy::Direct => ConnectionMode::Direct,
                });
        Ok(CampusClient {
            client,
            cache,
            agenda: self.agenda.clone(),
            campus: match self.campus {
                Campus::Beijing => "北京",
                Campus::Hangzhou => "杭州",
                Campus::Unknown => "未知",
            }
            .into(),
            route,
            online: self.online,
        })
    }
}
pub(super) struct Handles<'source> {
    pub client: &'source BridgeClient,
    pub agenda: Option<RustAutoOpaque<BridgeAgendaStore>>,
    pub memories: Option<RustAutoOpaque<BridgeAiMemories>>,
    pub route: Option<crate::api::client::BridgeConnectionMode>,
    pub offline: bool,
}
impl Handles<'_> {
    pub(super) fn attach(
        self,
        binding: &mut AgentBinding,
        campus: Campus,
        enabled: bool,
    ) -> Result<(), AiError> {
        let guard = binding.guard.as_ref().ok_or(AiError::Cancelled)?;
        if enabled {
            let handle = self.memories.ok_or(AiError::Cancelled)?;
            let memories = handle.try_read().map_err(|_| AiError::Cancelled)?;
            if !guard.same_scope(&memories.guard)
                || memories.guard.check().is_err()
                || !memories
                    .inner
                    .account_alias()?
                    .eq_ignore_ascii_case(&binding.account_id)
            {
                return Err(AiError::Cancelled);
            }
            binding.memories = Some(memories.inner.clone());
        }
        let source = Source {
            client: self.client.clone(),
            agenda: self
                .agenda
                .map(|agenda| {
                    agenda
                        .try_read()
                        .map(|handle| handle.store.clone())
                        .map_err(|_| AiError::Cancelled)
                })
                .transpose()?,
            account: binding.account_id.clone(),
            guard: guard.clone(),
            campus,
            route: self.route.map(|mode| match mode {
                crate::api::client::BridgeConnectionMode::WebVpn => ConnectionMode::WebVpn,
                crate::api::client::BridgeConnectionMode::Direct => ConnectionMode::Direct,
            }),
            online: !self.offline,
        };
        source
            .borrow(&binding.account_id, binding.auth_generation)
            .map_err(|_| AiError::Cancelled)?;
        let backend = Arc::new(CoreCampusBackend(Arc::new(source)));
        binding.backend = Some(backend.clone());
        binding.writes = Some(backend);
        Ok(())
    }
}
