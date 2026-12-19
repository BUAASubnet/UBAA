use super::client::{BridgeError, BridgeErrorCode, BridgeErrorKind};

#[cfg(all(
    test,
    any(
        target_os = "macos",
        windows,
        all(target_os = "linux", not(target_env = "ohos"))
    )
))]
mod tests;

#[flutter_rust_bridge::frb(opaque)]
pub struct BridgeDesktopAccounts {
    #[cfg(any(
        target_os = "macos",
        windows,
        all(target_os = "linux", not(target_env = "ohos"))
    ))]
    accounts: ubaa_runtime::DesktopAccounts,
}

pub struct BridgeDesktopState {
    pub id: Option<String>,
    pub username: Option<String>,
    pub generation: u64,
    pub continuity: u64,
    pub can_restore: bool,
    pub directory: String,
}

pub struct BridgeDesktopCredential {
    pub username: String,
    pub password: String,
    pub auto_login: bool,
}

pub enum BridgeAssistantSlot {
    Profiles,
    Enabled,
    Sync,
}

#[cfg(any(
    target_os = "macos",
    windows,
    all(target_os = "linux", not(target_env = "ohos"))
))]
mod platform {
    use super::{
        BridgeAssistantSlot, BridgeDesktopState, BridgeError, BridgeErrorCode, BridgeErrorKind,
    };
    use ubaa_runtime::{AssistantSlot, DesktopState, Error};

    impl From<DesktopState> for BridgeDesktopState {
        fn from(state: DesktopState) -> Self {
            Self {
                id: state.id,
                username: state.username,
                generation: state.generation,
                continuity: state.continuity,
                can_restore: state.can_restore,
                directory: state.directory.to_string_lossy().into_owned(),
            }
        }
    }

    impl From<BridgeAssistantSlot> for AssistantSlot {
        fn from(slot: BridgeAssistantSlot) -> Self {
            match slot {
                BridgeAssistantSlot::Profiles => Self::Profiles,
                BridgeAssistantSlot::Enabled => Self::Enabled,
                BridgeAssistantSlot::Sync => Self::Sync,
            }
        }
    }

    impl From<ubaa_runtime::ReconcileError> for BridgeError {
        fn from(error: ubaa_runtime::ReconcileError) -> Self {
            match error {
                ubaa_runtime::ReconcileError::Unavailable => Error::Material.into(),
                ubaa_runtime::ReconcileError::Unrecoverable => BridgeError::local(
                    BridgeErrorCode::ParseError,
                    BridgeErrorKind::Parse,
                    false,
                    "本机账号材料无法恢复",
                ),
            }
        }
    }

    impl From<Error> for BridgeError {
        fn from(error: Error) -> Self {
            if matches!(error, Error::Conflict) {
                BridgeError::local(
                    BridgeErrorCode::OperationConflict,
                    BridgeErrorKind::Input,
                    false,
                    "本机账号状态已变化",
                )
            } else {
                BridgeError::local(
                    BridgeErrorCode::InternalError,
                    BridgeErrorKind::Internal,
                    false,
                    "系统安全存储暂不可用",
                )
            }
        }
    }
}

macro_rules! desktop_task {
    ($store:ident, $accounts:ident($($input:ident),*), $operation:expr) => {{
        #[cfg(any(
            target_os = "macos",
            windows,
            all(target_os = "linux", not(target_env = "ohos"))
        ))]
        {
            let $accounts = $store.accounts.clone();
            super::cache::local_task(move || $operation.map_err(BridgeError::from))
                .await
        }
        #[cfg(not(any(
            target_os = "macos",
            windows,
            all(target_os = "linux", not(target_env = "ohos"))
        )))]
        {
            let _ = ($($input,)*);
            Err(unsupported())
        }
    }};
}

#[cfg(not(any(
    target_os = "macos",
    windows,
    all(target_os = "linux", not(target_env = "ohos"))
)))]
fn unsupported() -> BridgeError {
    BridgeError::local(
        BridgeErrorCode::Unsupported,
        BridgeErrorKind::Input,
        false,
        "当前平台不支持桌面安全存储",
    )
}

impl BridgeDesktopAccounts {
    /// # Errors
    /// 不支持桌面存储或用户目录冲突时失败。
    pub async fn open(synthetic_root: Option<String>) -> Result<Self, BridgeError> {
        #[cfg(any(
            target_os = "macos",
            windows,
            all(target_os = "linux", not(target_env = "ohos"))
        ))]
        return super::cache::local_task(move || {
            let store = match synthetic_root {
                #[cfg(feature = "ux-sim")]
                Some(root) => ubaa_runtime::DesktopAccounts::synthetic(root.into()),
                #[cfg(not(feature = "ux-sim"))]
                None => ubaa_runtime::DesktopAccounts::desktop(),
                #[cfg(feature = "ux-sim")]
                None => Err(ubaa_runtime::Error::Conflict),
                #[cfg(not(feature = "ux-sim"))]
                Some(_) => Err(ubaa_runtime::Error::Conflict),
            };
            store
                .map(|accounts| Self { accounts })
                .map_err(BridgeError::from)
        })
        .await;
        #[cfg(not(any(
            target_os = "macos",
            windows,
            all(target_os = "linux", not(target_env = "ohos"))
        )))]
        {
            let _ = synthetic_root;
            Err(unsupported())
        }
    }

    /// # Errors
    /// 业务目录不能转换成 Flutter 路径时失败。
    pub async fn config_directory(&self) -> Result<String, BridgeError> {
        desktop_task!(
            self,
            accounts(),
            accounts
                .config_directory()
                .to_str()
                .map(str::to_owned)
                .ok_or(ubaa_runtime::Error::Material)
        )
    }

    /// # Errors
    /// 未完成事务无法恢复时失败。空值表示无事务，真值表示已重置。
    pub async fn reconcile(&self) -> Result<Option<bool>, BridgeError> {
        desktop_task!(self, accounts(), accounts.reconcile())
    }

    /// # Errors
    /// 安全存储读写不可用时失败。
    pub async fn probe(&self) -> Result<(), BridgeError> {
        desktop_task!(self, accounts(), accounts.probe())
    }

    /// # Errors
    /// 索引和已发布代次不一致时拒绝捕获。
    pub async fn capture(&self) -> Result<Option<BridgeDesktopState>, BridgeError> {
        desktop_task!(
            self,
            accounts(),
            accounts.capture().map(|state| state.map(Into::into))
        )
    }

    /// # Errors
    /// 读取权威状态失败时返回本机错误，失效快照返回空。
    pub async fn bind(
        &self,
        expected: u64,
        id: Option<String>,
        username: Option<String>,
        can_restore: bool,
    ) -> Result<Option<BridgeDesktopState>, BridgeError> {
        desktop_task!(
            self,
            accounts(expected, id, username, can_restore),
            accounts
                .bind(expected, id.as_deref(), username.as_deref(), can_restore)
                .map(|state| state.map(Into::into))
        )
    }

    /// # Errors
    /// 无法保留本机账号时失败。
    pub async fn retain(
        &self,
        username: String,
        retain_session: bool,
    ) -> Result<BridgeDesktopState, BridgeError> {
        desktop_task!(
            self,
            accounts(username, retain_session),
            accounts.retain(&username, retain_session).map(Into::into)
        )
    }

    /// # Errors
    /// 登录期间代次变化时拒绝替换凭据。
    pub async fn login(
        &self,
        expected: Option<u64>,
        credential: BridgeDesktopCredential,
        remember: bool,
    ) -> Result<BridgeDesktopState, BridgeError> {
        desktop_task!(
            self,
            accounts(expected, credential, remember),
            accounts
                .login(
                    expected,
                    &credential.username,
                    remember,
                    &zeroize::Zeroizing::new(credential.password),
                    credential.auto_login
                )
                .map(Into::into)
        )
    }

    /// # Errors
    /// 不能撤销新一代登录。
    pub async fn revoke(&self, expected: Option<u64>) -> Result<BridgeDesktopState, BridgeError> {
        desktop_task!(
            self,
            accounts(expected),
            accounts.revoke(expected).map(Into::into)
        )
    }

    /// # Errors
    /// 无恢复许可或代次不符时失败。
    pub async fn refresh(&self, expected: u64) -> Result<BridgeDesktopState, BridgeError> {
        desktop_task!(
            self,
            accounts(expected),
            accounts.refresh(expected).map(Into::into)
        )
    }

    /// # Errors
    /// 读取失败时返回本机错误；恢复许可不符时不交付凭据。
    pub async fn credential(
        &self,
        restore: Option<u64>,
    ) -> Result<Option<BridgeDesktopCredential>, BridgeError> {
        desktop_task!(
            self,
            accounts(restore),
            accounts
                .credential(restore)
                .map(|value| value.map(|credential| BridgeDesktopCredential {
                    username: credential.username,
                    password: credential.password.to_string(),
                    auto_login: credential.auto_login
                }))
        )
    }

    /// # Errors
    /// 无法撤销原许可时不替换凭据。
    pub async fn replace_credential(
        &self,
        value: Option<BridgeDesktopCredential>,
    ) -> Result<(), BridgeError> {
        desktop_task!(
            self,
            accounts(value),
            accounts.replace_credential(
                value
                    .map(|credential| ubaa_runtime::Credential {
                        username: credential.username,
                        password: zeroize::Zeroizing::new(credential.password),
                        auto_login: credential.auto_login
                    })
                    .as_ref()
            )
        )
    }

    /// # Errors
    /// 代次已变化时拒绝清除。
    pub async fn clear_rejected(
        &self,
        expected: u64,
        username: String,
        password: String,
    ) -> Result<bool, BridgeError> {
        desktop_task!(
            self,
            accounts(expected, username, password),
            accounts.clear_rejected(expected, &username, &zeroize::Zeroizing::new(password))
        )
    }

    /// # Errors
    /// 密钥丢失或账号不符时失败。
    pub async fn cache_key(
        &self,
        id: String,
        username: String,
        expected: Option<u64>,
    ) -> Result<Vec<u8>, BridgeError> {
        desktop_task!(
            self,
            accounts(id, username, expected),
            accounts
                .cache_key(&id, &username, expected)
                .map(|key| key.to_vec())
        )
    }

    /// # Errors
    /// 账号已变化时拒绝读取助手材料。
    pub async fn read_assistant(
        &self,
        expected: u64,
        slot: BridgeAssistantSlot,
    ) -> Result<Option<String>, BridgeError> {
        desktop_task!(
            self,
            accounts(expected, slot),
            accounts
                .read_assistant(expected, slot.into())
                .map(|value| value.map(|raw| raw.to_string()))
        )
    }

    /// # Errors
    /// 账号或材料原值变化时拒绝覆盖。
    pub async fn write_assistant(
        &self,
        expected: u64,
        slot: BridgeAssistantSlot,
        previous: Option<String>,
        value: String,
    ) -> Result<(), BridgeError> {
        desktop_task!(
            self,
            accounts(expected, slot, previous, value),
            accounts.write_assistant(
                expected,
                slot.into(),
                previous.as_deref(),
                &zeroize::Zeroizing::new(value)
            )
        )
    }

    /// # Errors
    /// 无法确认撤销代次时禁止删除业务库。
    pub async fn clear_local(&self, expected: u64, id: String) -> Result<(), BridgeError> {
        desktop_task!(
            self,
            accounts(expected, id),
            accounts.clear_local(expected, &id)
        )
    }

    /// # Errors
    /// 账号不符或密钥无法删除时失败。
    pub async fn reset_key(&self, id: String, remove: bool) -> Result<(), BridgeError> {
        desktop_task!(self, accounts(id, remove), accounts.reset_key(&id, remove))
    }
}
