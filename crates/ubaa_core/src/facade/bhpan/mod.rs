//! 独立北航云盘入口，句柄、授权和单次写入状态由客户端拥有。
mod download;
mod download_file;
mod metadata;
mod object_upload;
mod pagination;
mod sync;
pub use sync::MAX_SYNC_MEMORY_BYTES;
mod upload;
mod versions;
pub use crate::domain::bhpan::transfer::BhpanTransfer;
pub use crate::features::bhpan::upload::BhpanUploadSource;
pub(in crate::facade) mod state;
#[cfg(test)]
mod tests;
#[cfg(test)]
mod transfer_tests;
mod write;
use crate::auth::tree::SubsystemKind;
use crate::domain::{
    ConnectionMode, SecretValue,
    bhpan::{
        BhpanCapabilities, BhpanCapability, BhpanItemKind, BhpanListRange, BhpanPage,
        BhpanRootKind, BhpanScope, BhpanShare, BhpanShareDelivery, BhpanSize,
    },
};
use crate::error::{Result, UbaaError};
use crate::facade::{UbaaClient, types::Operation};
use crate::features::bhpan::{
    auth, parse, read, share,
    wire::{self, EFAST, LINKS},
};
use crate::ports::HttpMethod;
use serde_json::json;
use state::Authority;

impl UbaaClient {
    pub(super) fn lock_bhpan(&self) -> std::sync::MutexGuard<'_, state::BhpanState> {
        self.bhpan
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
    }

    /// 解析云盘专用能力与实际路线，在任何云盘或恢复业务请求前拒绝未支持路线。
    /// # Errors
    /// 保留实际路线、会话与共享身份错误。
    pub fn resolve_bhpan_route(&self) -> super::RoutedResult<()> {
        let resolution = self.resolve_operation_sync(Operation::Bhpan)?;
        Ok(super::Routed {
            data: (),
            resolution,
        })
    }
    /// 在云盘的实际路线核对命令绑定的账号。
    ///
    /// # Errors
    /// 路线不可用、会话失效或账号不一致时拒绝。
    pub async fn verify_bhpan_owner(&self, expected: &str) -> super::RoutedResult<()> {
        let routed = self.resolve_bhpan_route()?;
        self.ensure_route_owner_for(routed.resolution.mode, expected)
            .await
            .map_err(|error| super::routing::routed_error(error, routed.resolution))?;
        Ok(routed)
    }
    /// 校验本机名称，与 GUI 和实际写入共用规则。
    /// # Errors
    /// 名称为空或包含路径分隔符时拒绝。
    pub fn validate_bhpan_name(name: &str) -> Result<()> {
        write::name(name)
    }
    /// 使用云盘协议规则校验分享输入，不读取账号或网络。
    /// # Errors
    /// 格式无效，或管理操作未使用分享历史中的完整链接时拒绝。
    pub fn validate_bhpan_share_link(input: &str, require_full_link: bool) -> Result<()> {
        let id = share::id(input)?;
        if require_full_link && input != format!("{}/link/{id}", wire::ORIGIN) {
            return Err(UbaaError::invalid_input("请使用分享历史中的完整链接"));
        }
        Ok(())
    }
    /// 校验分享草稿，不访问账号或网络。
    /// # Errors
    /// 标题、有效期、次数或权限无效时拒绝。
    pub fn validate_bhpan_share_settings(
        settings: &crate::domain::bhpan::BhpanShareSettings,
    ) -> Result<()> {
        write::settings(settings)
    }
    /// 只读定位值来自本客户端本次读取的对象，输入定位值不能签发操作句柄。
    /// # Errors
    /// 句柄已失效时拒绝。
    pub fn bhpan_item_locator(&self, handle: &str) -> Result<String> {
        self.bhpan_scope()?;
        Ok(self.lock_bhpan().item(handle)?.item.id)
    }
    /// 返回已实现的能力和仍缺证据的协议边界。
    #[must_use]
    pub fn bhpan_capabilities(&self) -> BhpanCapabilities {
        BhpanCapabilities {
            direct_metadata: BhpanCapability::Available,
            fast_upload: BhpanCapability::Available,
            webvpn: BhpanCapability::Unverified,
            object_transfer: BhpanCapability::Available,
            conditional_replace: BhpanCapability::Available,
            limitations: vec![
                "WebVPN 云盘链路尚缺证据".into(),
                "条件更新需指定文件基版，回收站恢复仅支持同名失败或改名".into(),
                "普通目录列表范围未知，完整列举请使用个人目录分页接口".into(),
                "分享记录缺少目标关联时，需从分享历史管理更新".into(),
            ],
        }
    }
    fn bhpan_route_ready(&self) -> Result<()> {
        let resolution = self
            .resolve_operation_sync(Operation::Bhpan)
            .map_err(|failure| failure.error)?;
        if let Some(expected) = super::agenda_sync::confirmed_agenda_route()
            && resolution.mode != expected
        {
            return Err(UbaaError::agenda_creation_route_changed());
        }
        if resolution.mode != ConnectionMode::Direct {
            return Err(UbaaError::bhpan_route_unverified());
        }
        super::AccountFence::check_delivery(self.account_fence().as_ref())?;
        Ok(())
    }
    pub(in crate::facade) fn bhpan_scope(&self) -> Result<()> {
        self.bhpan_route_ready()?;
        let binding = self.bhpan_binding();
        let mut bhpan = self.lock_bhpan();
        if bhpan.binding.as_ref() != Some(&binding) {
            *bhpan = state::BhpanState::default();
            bhpan.binding = Some(binding);
        }
        Ok(())
    }
    pub(in crate::facade) fn bhpan_binding(&self) -> state::Binding {
        let state = self.state_for(ConnectionMode::Direct);
        state::Binding {
            authentication: state.authentication_generation(),
            route: self
                .route_generation
                .load(std::sync::atomic::Ordering::Acquire),
            lifecycle: state.feature_state.lifecycle_generation(),
            account: state.account_name(),
        }
    }
    pub(super) fn finish_bhpan_oauth_call<T>(
        &self,
        token: Option<&SecretValue>,
        result: Result<T>,
    ) -> Result<T> {
        if let Some(token) = token
            && result.as_ref().is_err_and(is_bhpan_token_rejected)
        {
            let mut bhpan = self.lock_bhpan();
            if bhpan
                .token
                .as_ref()
                .is_some_and(|cached| cached.expose_secret() == token.expose_secret())
            {
                bhpan.token = None;
            }
            drop(bhpan);
            self.bhpan_token.clear_if_matches(token);
            let _ = auth::clear_oauth_token_if_matches(
                &mut self.runtime_for(ConnectionMode::Direct),
                token,
            );
        }
        result
    }

    async fn bhpan_call_read<T, Fut: std::future::Future<Output = Result<T>>>(
        &self,
        share_token: Option<&SecretValue>,
        read: impl Fn(crate::runtime::ClientRuntime, SecretValue) -> Fut,
    ) -> Result<T> {
        self.bhpan_call_bound_read(share_token, |rt, token, _| read(rt, token))
            .await
            .map(|(data, _)| data)
    }

    async fn bhpan_call_bound_read<T, Fut: std::future::Future<Output = Result<T>>>(
        &self,
        share_token: Option<&SecretValue>,
        read: impl Fn(crate::runtime::ClientRuntime, SecretValue, &state::Binding) -> Fut,
    ) -> Result<(T, state::Binding)> {
        let (token, binding) = match share_token {
            Some(token) => (token.clone(), self.bhpan_binding()),
            None => self.bhpan_ready_bound(None).await?,
        };
        self.guard_bhpan_read_binding(&binding)?;
        let runtime = self.runtime_for(ConnectionMode::Direct);
        let first = read(runtime, token.clone(), &binding).await;
        let first = self.finish_bhpan_oauth_call(share_token.is_none().then_some(&token), first);
        self.guard_bhpan_read_binding(&binding)?;
        if share_token.is_none() && first.as_ref().is_err_and(is_bhpan_token_rejected) {
            let (token, binding) = self.bhpan_ready_bound(Some(&binding)).await?;
            self.guard_bhpan_read_binding(&binding)?;
            let runtime = self.runtime_for(ConnectionMode::Direct);
            let second = read(runtime, token.clone(), &binding).await;
            let second = self.finish_bhpan_oauth_call(Some(&token), second);
            self.guard_bhpan_read_binding(&binding)?;
            return second.map(|data| (data, binding));
        }
        first.map(|data| (data, binding))
    }

    fn guard_bhpan_read_binding(&self, binding: &state::Binding) -> Result<()> {
        super::AccountFence::check_delivery(self.account_fence().as_ref())?;
        self.guard_latest_session_ownership()?;
        self.check_bhpan_binding(binding)
    }

    fn check_bhpan_binding(&self, binding: &state::Binding) -> Result<()> {
        if &self.bhpan_binding() != binding {
            return Err(bhpan_session_changed());
        }
        Ok(())
    }

    pub(super) async fn bhpan_ready_unlocked(&self) -> Result<SecretValue> {
        self.bhpan_ready_bound_unlocked(None)
            .await
            .map(|(token, _)| token)
    }

    fn cached_bhpan_token(&self, binding: &state::Binding) -> Option<SecretValue> {
        let bhpan = self.lock_bhpan();
        if bhpan.binding.as_ref() != Some(binding) {
            return None;
        }
        let token = bhpan.token.clone();
        drop(bhpan);
        token.or_else(|| self.bhpan_token.get(binding))
    }

    async fn bhpan_ready_bound_unlocked(
        &self,
        expected: Option<&state::Binding>,
    ) -> Result<(SecretValue, state::Binding)> {
        self.bhpan_scope().map_err(UbaaError::for_facade)?;
        if self.direct_state.has_local_session() {
            Box::pin(self.ensure_route_owner(ConnectionMode::Direct)).await?;
            self.bhpan_scope().map_err(UbaaError::for_facade)?;
        }
        let mut binding = self.bhpan_binding();
        if expected.is_some_and(|expected| expected != &binding) {
            return Err(bhpan_session_changed());
        }
        let mode = ConnectionMode::Direct;
        if !self.state_for(mode).has_local_session() {
            let observed_gen = self.auth_tree.l1_gate(mode).current_gen();
            Box::pin(self.reauth_bhpan(&mut binding, observed_gen)).await?;
        }
        crate::features::require_session(&self.runtime_for(mode)).map_err(UbaaError::for_facade)?;
        self.guard_bhpan_read_binding(&binding)?;
        if let Some(token) = self.cached_bhpan_token(&binding) {
            return Ok((token, binding));
        }
        let mut rt = self.runtime_for(mode);
        let token = if let Some(token) = auth::cached_oauth_token(&rt)? {
            token
        } else {
            let observed_gen = self.auth_tree.l1_gate(mode).current_gen();
            let first = Box::pin(auth::login(&mut rt)).await;
            if first.as_ref().is_err_and(auth::requires_main_session)
                && Box::pin(self.reauth_bhpan(&mut binding, observed_gen)).await?
            {
                let mut retry_rt = self.runtime_for(mode);
                Box::pin(auth::login(&mut retry_rt)).await
            } else {
                first
            }
            .map_err(UbaaError::for_facade)?
        };
        self.guard_bhpan_read_binding(&binding)?;
        let mut bhpan = self.lock_bhpan();
        if bhpan.binding.as_ref() != Some(&binding) {
            return Err(bhpan_session_changed());
        }
        bhpan.token = Some(token.clone());
        drop(bhpan);
        self.bhpan_token.set(binding.clone(), token.clone());
        Ok((token, binding))
    }

    async fn reauth_bhpan(&self, binding: &mut state::Binding, observed_gen: u64) -> Result<bool> {
        use crate::auth::tree::ReauthOutcome;

        self.guard_bhpan_read_binding(binding)?;
        let account = binding
            .account
            .clone()
            .or_else(|| self.known_account_username());
        let Some(account) = account else {
            return Ok(false);
        };
        let mut runtime = self.runtime_for(ConnectionMode::Direct);
        let result = self
            .auth_tree
            .ensure_l1_reauth(&mut runtime, observed_gen)
            .await;
        let outcome = match result {
            Ok(outcome) => outcome,
            Err(error) if error.permits_primary_reauth() => return Ok(false),
            Err(error) => return Err(error),
        };
        self.guard_latest_session_ownership()?;
        let next = self.bhpan_binding();
        if next != *binding {
            // 仅接纳本次 L1 刷新产生的认证代次，保留同账号同路线签发的目录句柄。
            let gate = self.auth_tree.l1_gate(ConnectionMode::Direct);
            if !matches!(outcome, ReauthOutcome::Refreshed { auth_gen } if auth_gen == gate.current_gen())
                || next.authentication != runtime.authentication_generation()
                || next.route != binding.route
                || !next
                    .account
                    .as_deref()
                    .is_some_and(|name| name.eq_ignore_ascii_case(&account))
            {
                return Err(bhpan_session_changed());
            }
            let mut bhpan = self.lock_bhpan();
            if bhpan.binding.as_ref() != Some(binding) {
                return Err(bhpan_session_changed());
            }
            bhpan.binding = Some(next.clone());
            bhpan.token = None;
            bhpan.personal_root = None;
            *binding = next;
        }
        Ok(true)
    }

    fn try_bhpan_ready_fast(
        &self,
        expected: Option<&state::Binding>,
    ) -> Option<(SecretValue, state::Binding)> {
        self.bhpan_route_ready().ok()?;
        if !self.direct_state.has_local_session() {
            return None;
        }
        let binding = self.bhpan_binding();
        binding.account.as_ref()?;
        expected.is_none_or(|e| e == &binding).then_some(())?;
        for owner in [
            super::operation_control::command_route_owner(),
            self.expected_route_owner(),
        ]
        .into_iter()
        .flatten()
        {
            if self.direct_state.verified_owner_matches(&owner) != Some(true) {
                return None;
            }
        }
        // 重认证可能正在迁移同账号的目录句柄，绑定不一致时交给持锁路径处理。
        Some((self.cached_bhpan_token(&binding)?, binding))
    }

    async fn bhpan_ready_bound(
        &self,
        expected: Option<&state::Binding>,
    ) -> Result<(SecretValue, state::Binding)> {
        if let Some(ready) = self.try_bhpan_ready_fast(expected) {
            return Ok(ready);
        }
        let _gate = self
            .auth_tree
            .subsystem_gate(SubsystemKind::Bhpan)
            .lock()
            .await;
        self.bhpan_ready_bound_unlocked(expected).await
    }

    async fn bhpan_ready(&self) -> Result<SecretValue> {
        self.bhpan_ready_bound(None).await.map(|(token, _)| token)
    }
    fn bhpan_page(
        &self,
        read: (Vec<parse::Item>, state::Binding),
        scope: BhpanScope,
        root_kind: BhpanRootKind,
        root_id: Option<&str>,
        token: Option<&SecretValue>,
        context: &str,
    ) -> Result<BhpanPage> {
        let (items, binding) = read;
        self.guard_bhpan_read_binding(&binding)?;
        let fetched_at = self
            .state_for(ConnectionMode::Direct)
            .now()
            .duration_since(std::time::UNIX_EPOCH)
            .map_err(|_| UbaaError::upstream_changed("系统时钟无效"))?
            .as_secs();
        let fetched_at =
            i64::try_from(fetched_at).map_err(|_| UbaaError::upstream_changed("系统时钟无效"))?;
        let mut bhpan = self.lock_bhpan();
        if bhpan.binding.as_ref() != Some(&binding) || self.bhpan_binding() != binding {
            return Err(bhpan_session_changed());
        }
        Ok(BhpanPage {
            items: items
                .into_iter()
                .map(|item| {
                    let root_id = root_id.unwrap_or(&item.id).to_owned();
                    bhpan.publish(Authority {
                        item,
                        scope,
                        root_kind,
                        root_id,
                        token: token.cloned(),
                        context: context.to_owned(),
                    })
                })
                .collect(),
            range: if scope == BhpanScope::Recycle {
                BhpanListRange::FirstHundred
            } else {
                BhpanListRange::Unknown
            },
            route: ConnectionMode::Direct,
            fetched_at,
        })
    }
    /// 复用学校 SSO 激活云盘，不接收另一份凭据。
    /// # Errors
    /// 会话、路线或回调无效时返回安全错误。
    pub async fn bhpan_login(&self) -> Result<()> {
        {
            let _gate = self
                .auth_tree
                .subsystem_gate(SubsystemKind::Bhpan)
                .lock()
                .await;
            self.bhpan_route_ready().map_err(UbaaError::for_facade)?;
            *self.lock_bhpan() = state::BhpanState::default();
            self.bhpan_token.clear();
            auth::clear_all_oauth_token_cookies(&mut self.runtime_for(ConnectionMode::Direct))?;
        }
        self.bhpan_ready().await.map(|_| ())
    }
    /// 浏览个人、共享、部门或群组文档库。
    /// # Errors
    /// 认证、网络或必需字段无效时失败。
    pub async fn bhpan_roots(&self, kind: BhpanRootKind) -> Result<BhpanPage> {
        let items = self
            .bhpan_call_bound_read(None, |mut rt, token, _| async move {
                read::roots(&mut rt, &token, kind).await
            })
            .await?;
        self.bhpan_page(items, BhpanScope::Personal, kind, None, None, "")
    }

    async fn bhpan_personal_item(
        &self,
        rt: &mut crate::runtime::ClientRuntime,
        token: &SecretValue,
        binding: &state::Binding,
    ) -> Result<parse::Item> {
        {
            let bhpan = self.lock_bhpan();
            if bhpan.binding.as_ref() != Some(binding) {
                return Err(bhpan_session_changed());
            }
            if let Some(root) = &bhpan.personal_root {
                return Ok(root.clone());
            }
        }
        let root = read::personal(rt, token).await?;
        let mut bhpan = self.lock_bhpan();
        if bhpan.binding.as_ref() != Some(binding) || &self.bhpan_binding() != binding {
            return Err(bhpan_session_changed());
        }
        bhpan.personal_root = Some(root.clone());
        Ok(root)
    }

    async fn bhpan_personal_bound(&self) -> Result<(parse::Item, state::Binding)> {
        self.bhpan_call_bound_read(None, |mut rt, token, binding| {
            let binding = binding.clone();
            async move { self.bhpan_personal_item(&mut rt, &token, &binding).await }
        })
        .await
    }

    /// 读取唯一的个人文档库。
    /// # Errors
    /// 返回数量不为一或认证失效时失败。
    pub async fn bhpan_personal_root(&self) -> Result<BhpanPage> {
        let (root, binding) = self.bhpan_personal_bound().await?;
        self.bhpan_page(
            (vec![root], binding),
            BhpanScope::Personal,
            BhpanRootKind::Personal,
            None,
            None,
            "",
        )
    }
    /// 浏览已签发目录，接收分享继续使用同一分享授权。
    /// # Errors
    /// 句柄、对象类型或授权无效时失败。
    pub async fn bhpan_list(&self, parent: &str) -> Result<BhpanPage> {
        let cached_token = self
            .lock_bhpan()
            .items
            .get(parent)
            .and_then(|item| item.token.clone());
        if cached_token.is_none() && !self.state_for(ConnectionMode::Direct).has_local_session() {
            crate::features::require_session(&self.runtime_for(ConnectionMode::Direct))
                .map_err(UbaaError::for_facade)?;
        }
        self.bhpan_scope()?;
        let a = self.lock_bhpan().item(parent)?;
        a.folder()?;
        if a.scope == BhpanScope::Recycle {
            return Err(UbaaError::invalid_input("回收站条目不能作为普通目录打开"));
        }
        let a = &a;
        let items = self
            .bhpan_call_bound_read(a.token.as_ref(), |mut rt, token, _| async move {
                read::list(&mut rt, &token, &a.item.id).await
            })
            .await?;
        self.bhpan_page(
            items,
            a.scope,
            a.root_kind,
            Some(&a.root_id),
            a.token.as_ref(),
            &a.context,
        )
    }
    /// 读取目标的文件数、目录数与总字节数。
    /// # Errors
    /// 目标无效、负计数或缺字段时失败。
    pub async fn bhpan_size(&self, item: &str) -> Result<BhpanSize> {
        self.bhpan_scope()?;
        let a = self.lock_bhpan().item(item)?;
        if a.scope == BhpanScope::Recycle {
            return Err(UbaaError::invalid_input(
                "回收站条目不能作为普通目标读取属性",
            ));
        }
        let a = &a;
        let result = self
            .bhpan_call_read(a.token.as_ref(), |mut rt, token| async move {
                wire::api(
                    &mut rt,
                    &token,
                    HttpMethod::Post,
                    &format!("{EFAST}/dir/size"),
                    Some(json!({"docid":a.item.id,"onlyrecycle":false})),
                    None,
                    false,
                )
                .await
            })
            .await?;
        self.guard_latest_session_ownership()?;
        parse::size(&result)
    }
    /// 获取父目录的一次名称建议，不锁定名称。
    /// # Errors
    /// 分享/回收站目标或返回名称无效时失败。
    pub async fn bhpan_suggest_name(&self, parent: &str, name: &str) -> Result<String> {
        self.bhpan_scope()?;
        let a = self.lock_bhpan().item(parent)?;
        a.personal()?;
        a.folder()?;
        write::name(name)?;
        let a = &a;
        let bytes = self
            .bhpan_call_read(None, |mut rt, token| async move {
                wire::api(
                    &mut rt,
                    &token,
                    HttpMethod::Post,
                    &format!("{EFAST}/file/getsuggestname"),
                    Some(json!({"docid":a.item.id,"name":name})),
                    None,
                    false,
                )
                .await
            })
            .await?;
        self.guard_latest_session_ownership()?;
        parse::field(&bytes, "name")
    }
    /// 读取回收站首批一百项，不推断完整范围。
    /// # Errors
    /// 个人文档库或回收站响应无效时失败。
    pub async fn bhpan_recycle(&self) -> Result<BhpanPage> {
        self.recycle_page(0, 100).await.map(|(page, _)| page)
    }
    /// 查看当前账号的分享历史，密码不进入公开模型。
    /// # Errors
    /// 认证或必需字段无效时失败。
    pub async fn bhpan_share_history(&self) -> Result<Vec<BhpanShare>> {
        let bytes = self
            .bhpan_call_read(None, |mut rt, token| async move {
                wire::api(
                    &mut rt,
                    &token,
                    HttpMethod::Get,
                    "/api/doc-share/v1/docs-shared-with-anyone",
                    None,
                    None,
                    false,
                )
                .await
            })
            .await?;
        let records = parse::share_history(&bytes)?;
        self.guard_latest_session_ownership()?;
        let mut bhpan = self.lock_bhpan();
        Ok(records
            .into_iter()
            .map(|s| bhpan.publish_share(s, true))
            .collect())
    }
    /// 查看目标的分享记录，沿用来源固定 folder 路径。
    /// # Errors
    /// 目标或分享字段无效时失败。
    pub async fn bhpan_share_records(&self, item: &str) -> Result<Vec<BhpanShare>> {
        self.bhpan_scope()?;
        let a = self.lock_bhpan().item(item)?;
        a.personal()?;
        let path = format!(
            "{LINKS}/document/folder/{}?type=anonymous",
            wire::segment(&a.item.id)
        );
        let path = path.as_str();
        let bytes = self
            .bhpan_call_read(None, |mut rt, token| async move {
                wire::api(&mut rt, &token, HttpMethod::Get, path, None, None, false).await
            })
            .await?;
        let records = parse::share_records(&bytes)?;
        let fallback_kind = match a.item.kind {
            BhpanItemKind::Folder => "folder",
            BhpanItemKind::File => "file",
        };
        self.guard_latest_session_ownership()?;
        let mut bhpan = self.lock_bhpan();
        Ok(records
            .into_iter()
            .map(|mut s| {
                if s.item.kind.is_none() {
                    s.item.kind = Some(fallback_kind.to_owned());
                }
                bhpan.publish_share(s, false)
            })
            .collect())
    }
    /// 在显式分享交互中交付链接与可选提取码，不用于自动诊断。
    /// # Errors
    /// 当前会话或分享句柄失效时失败。
    pub async fn bhpan_share_delivery(&self, handle: &str) -> Result<BhpanShareDelivery> {
        self.bhpan_ready().await?;
        let (s, _) = self.lock_bhpan().share(handle)?;
        let link = format!("{}/link/{}", wire::ORIGIN, share::id(&s.id)?);
        let code = s.password.expose_secret().trim();
        let extract_code = (!code.is_empty()).then(|| code.to_owned());
        Ok(BhpanShareDelivery { link, extract_code })
    }
    /// 在显式分享交互中交付链接，不用于自动诊断。
    /// # Errors
    /// 当前会话或分享句柄失效时失败。
    pub async fn bhpan_share_link(&self, handle: &str) -> Result<String> {
        Ok(self.bhpan_share_delivery(handle).await?.link)
    }
    /// 打开接收分享，临时 Token 仅在 Core 内保存。
    /// # Errors
    /// 链接、密码、授权或单根目标格式无效时失败。
    pub async fn bhpan_open_share(
        &self,
        link: &str,
        password: Option<SecretValue>,
    ) -> Result<BhpanPage> {
        self.bhpan_scope()?;
        let binding = self.bhpan_binding();
        let mut rt = self.runtime_for(ConnectionMode::Direct);
        let (item, token) = share::open(&mut rt, link, password.as_ref()).await?;
        self.bhpan_page(
            (vec![item], binding),
            BhpanScope::ReceivedShare,
            BhpanRootKind::All,
            None,
            Some(&token),
            &uuid::Uuid::new_v4().to_string(),
        )
    }
}

fn bhpan_session_changed() -> UbaaError {
    UbaaError::authentication_required("云盘操作所属会话已变化")
}

fn is_bhpan_token_rejected(error: &UbaaError) -> bool {
    error.code == crate::error::ErrorCode::PermissionDenied
        && error.kind == crate::error::ErrorKind::Authentication
}

#[cfg(any(test, feature = "test-support"))]
/// 为跨包测试绑定合成会话，所有请求仍走注入的测试传输。
/// # Errors
/// 测试会话初始化失败。
pub fn bind_sync_fixture(client: &UbaaClient, guard: crate::facade::AccountFence) -> Result<()> {
    client
        .runtime_for(crate::facade::ConnectionMode::Direct)
        .refresh_authentication(&mut || {})?;
    client.bind_account_fence(Some(guard));
    let mut pan = client.lock_bhpan();
    pan.binding = Some(client.bhpan_binding());
    pan.token = Some(SecretValue::new("personal-fixture"));
    Ok(())
}
