use super::client::{BridgeError, BridgeErrorCode};
use super::mirrors::{CampusPreference, ErrorKind};

#[flutter_rust_bridge::frb(opaque)]
pub struct BridgeDesktopAccounts {
    #[cfg(any(
        target_os = "macos",
        windows,
        all(target_os = "linux", not(target_env = "ohos"))
    ))]
    accounts: ubaa_runtime::session::DesktopAccounts,
}

pub struct BridgeDesktopState {
    pub id: Option<String>,
    pub username: Option<String>,
    pub revision: i64,
    pub mail_revision: i64,
    pub campus_preference: Option<CampusPreference>,
    pub can_restore: bool,
    pub directory: String,
}

pub struct BridgeDesktopCredential {
    pub username: String,
    pub password: String,
    pub auto_login: bool,
}

pub enum BridgeAccountMaterial {
    Profiles,
    Enabled,
    Mail,
}

#[cfg(any(
    target_os = "macos",
    windows,
    all(target_os = "linux", not(target_env = "ohos"))
))]
mod platform {
    use super::{
        BridgeAccountMaterial, BridgeDesktopState, BridgeError, BridgeErrorCode, ErrorKind,
    };
    use ubaa_runtime::session::{AccountMaterial, DesktopState, Error};

    pub(super) fn generation(value: i64) -> Result<u64, BridgeError> {
        u64::try_from(value).map_err(|_| Error::Conflict.into())
    }

    impl From<DesktopState> for BridgeDesktopState {
        fn from(state: DesktopState) -> Self {
            Self {
                id: state.id,
                username: state.username,
                revision: i64::try_from(state.revision).expect("已验证的账号代次"),
                mail_revision: i64::try_from(state.mail_revision).expect("已验证的邮箱代次"),
                campus_preference: state.campus_preference,
                can_restore: state.can_restore,
                directory: state.directory.to_string_lossy().into_owned(),
            }
        }
    }

    impl From<BridgeAccountMaterial> for AccountMaterial {
        fn from(slot: BridgeAccountMaterial) -> Self {
            match slot {
                BridgeAccountMaterial::Profiles => Self::Profiles,
                BridgeAccountMaterial::Enabled => Self::Enabled,
                BridgeAccountMaterial::Mail => Self::Mail,
            }
        }
    }

    impl From<ubaa_runtime::session::ReconcileError> for BridgeError {
        fn from(error: ubaa_runtime::session::ReconcileError) -> Self {
            match error {
                ubaa_runtime::session::ReconcileError::Unavailable => Error::Material.into(),
                ubaa_runtime::session::ReconcileError::Unrecoverable => BridgeError::local(
                    BridgeErrorCode::ParseError,
                    ErrorKind::Parse,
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
                    ErrorKind::Input,
                    false,
                    "本机账号状态已变化",
                )
            } else {
                BridgeError::local(
                    BridgeErrorCode::InternalError,
                    ErrorKind::Internal,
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
        ErrorKind::Input,
        false,
        "当前平台不支持桌面安全存储",
    )
}

impl BridgeDesktopAccounts {
    /// # Errors
    /// 不支持桌面存储或用户目录冲突时失败。
    pub async fn open() -> Result<Self, BridgeError> {
        #[cfg(any(
            target_os = "macos",
            windows,
            all(target_os = "linux", not(target_env = "ohos"))
        ))]
        return super::cache::local_task(move || {
            ubaa_runtime::session::DesktopAccounts::desktop()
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
                .ok_or(ubaa_runtime::session::Error::Material)
        )
    }

    /// 供桌面宿主监听公开版本。
    /// # Errors
    /// 无法取得本机协调目录时失败。
    pub async fn coordination_directory(&self) -> Result<String, BridgeError> {
        desktop_task!(
            self,
            accounts(),
            accounts.coordination_directory().and_then(|path| path
                .into_os_string()
                .into_string()
                .map_err(|_| ubaa_runtime::session::Error::Material))
        )
    }

    /// # Errors
    /// 无法核实归属时阻止启动。返回是否续办了中断的账号操作。
    pub async fn reconcile(&self) -> Result<bool, BridgeError> {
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
        expected: i64,
        id: Option<String>,
        username: Option<String>,
        can_restore: bool,
    ) -> Result<Option<BridgeDesktopState>, BridgeError> {
        desktop_task!(
            self,
            accounts(expected, id, username, can_restore),
            accounts
                .bind(
                    platform::generation(expected)?,
                    id.as_deref(),
                    username.as_deref(),
                    can_restore
                )
                .map(|state| state.map(Into::into))
        )
    }

    /// # Errors
    /// 登录期间代次变化时拒绝替换凭据。
    pub async fn login(
        &self,
        expected: Option<i64>,
        credential: BridgeDesktopCredential,
        remember: bool,
    ) -> Result<BridgeDesktopState, BridgeError> {
        desktop_task!(
            self,
            accounts(expected, credential, remember),
            accounts
                .login(
                    expected.map(platform::generation).transpose()?,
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
    pub async fn revoke(&self, expected: Option<i64>) -> Result<BridgeDesktopState, BridgeError> {
        desktop_task!(
            self,
            accounts(expected),
            accounts
                .revoke(expected.map(platform::generation).transpose()?)
                .map(Into::into)
        )
    }

    /// # Errors
    /// 读取失败时返回本机错误；恢复许可不符时不交付凭据。
    pub async fn credential(
        &self,
        restore: Option<i64>,
    ) -> Result<Option<BridgeDesktopCredential>, BridgeError> {
        desktop_task!(
            self,
            accounts(restore),
            accounts
                .credential(restore.map(platform::generation).transpose()?)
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
                    .map(|credential| ubaa_runtime::session::Credential {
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
        expected: i64,
        username: String,
        password: String,
    ) -> Result<bool, BridgeError> {
        desktop_task!(
            self,
            accounts(expected, username, password),
            accounts.clear_rejected(
                platform::generation(expected)?,
                &username,
                &zeroize::Zeroizing::new(password)
            )
        )
    }

    /// # Errors
    /// 密钥丢失或账号不符时失败。
    pub async fn cache_key(
        &self,
        id: String,
        username: String,
        expected: Option<i64>,
    ) -> Result<Vec<u8>, BridgeError> {
        desktop_task!(
            self,
            accounts(id, username, expected),
            accounts
                .cache_key(
                    &id,
                    &username,
                    expected.map(platform::generation).transpose()?
                )
                .map(|key| key.to_vec())
        )
    }

    /// # Errors
    /// 账号已变化时拒绝读取账号材料。
    pub async fn read_material(
        &self,
        expected: i64,
        slot: BridgeAccountMaterial,
    ) -> Result<Option<String>, BridgeError> {
        desktop_task!(
            self,
            accounts(expected, slot),
            accounts
                .read_material(platform::generation(expected)?, slot.into())
                .map(|value| value.map(|raw| raw.to_string()))
        )
    }

    /// # Errors
    /// 账号或材料原值变化时拒绝覆盖。
    pub async fn write_material(
        &self,
        expected: i64,
        slot: BridgeAccountMaterial,
        previous: Option<String>,
        value: Option<String>,
    ) -> Result<(), BridgeError> {
        desktop_task!(
            self,
            accounts(expected, slot, previous, value),
            accounts.write_material(
                platform::generation(expected)?,
                slot.into(),
                previous.as_deref(),
                value.as_deref()
            )
        )
    }

    /// # Errors
    /// 只允许当前账号保存校区选择。
    pub async fn save_campus(
        &self,
        expected: i64,
        value: CampusPreference,
        migrate: bool,
    ) -> Result<CampusPreference, BridgeError> {
        desktop_task!(
            self,
            accounts(expected, value, migrate),
            accounts.save_campus(platform::generation(expected)?, value, migrate)
        )
    }

    /// # Errors
    /// 无法确认撤销代次时禁止删除业务库。
    pub async fn clear_local(&self, expected: i64, id: String) -> Result<(), BridgeError> {
        desktop_task!(
            self,
            accounts(expected, id),
            accounts.clear_local(platform::generation(expected)?, &id)
        )
    }
}
