//! 独立于模型设置的桌面工具许可。绑定当前数据标识，仅签发时的登录代次有效。
use crate::session::{Result, Session};
use crate::vault::Error;
use rand::TryRng;
use serde::{Deserialize, Serialize};

pub(super) const GRANT: &str = "mcp-grant.v3";
pub(crate) fn clear(tx: &mut crate::vault::Transaction<'_>) -> crate::vault::Result<()> {
    tx.delete(GRANT)
}

#[derive(Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
#[expect(
    clippy::struct_excessive_bools,
    reason = "各授权域独立组合，持久化时逐项记录用户选择"
)]
#[serde(deny_unknown_fields)]
pub struct McpScope {
    pub agenda_read: bool,
    pub include_personal_titles: bool,
    pub agenda_write: bool,
    pub academic: bool,
    pub spaces: bool,
    pub loans: bool,
    pub campus_info: bool,
    pub files: bool,
    pub recordings: bool,
    #[serde(default)]
    pub mail: bool,
    pub campus: Option<String>,
}

impl McpScope {
    #[must_use]
    pub fn valid(&self) -> bool {
        (self.agenda_read
            || self.agenda_write
            || self.academic
            || self.spaces
            || self.loans
            || self.campus_info
            || self.files
            || self.recordings
            || self.mail)
            && (!self.include_personal_titles || self.agenda_read)
            && matches!(
                (self.spaces, self.campus.as_deref()),
                (false, None) | (true, Some("学院路" | "沙河" | "杭州"))
            )
    }
}

#[derive(Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct McpGrant {
    data_id: String,
    revision: u64,
    // 即使重新授予相同范围，旧进程也不能继续交付结果。
    grant_id: [u8; 16],
    pub scope: McpScope,
}

impl Session {
    /// 重新核对固定账号和授权。已退出、未授权或旧代次返回空。
    /// # Errors
    /// 账号变化、存储异常或许可损坏时拒绝读取。
    pub async fn mcp_grant(&self) -> Result<Option<McpGrant>> {
        self.transaction(|tx, index| {
            let Some(account) = index.active().filter(|_| index.can_restore) else {
                return Ok(None);
            };
            let Some(raw) = tx.read(GRANT)? else {
                return Ok(None);
            };
            let grant: Option<McpGrant> =
                serde_json::from_str(&raw).map_err(|_| Error::Unavailable)?;
            Ok(grant.filter(|g| {
                g.scope.valid() && g.revision == index.revision && g.data_id == account.data_id
            }))
        })
        .await
    }

    /// 调用方须先在终端向当前用户展示范围并取得明确批准。替换旧许可。
    /// # Errors
    /// 登录失效、范围为空或无法持久化时失败。
    pub async fn grant_mcp(&self, scope: McpScope) -> Result<()> {
        self.transaction(move |tx, index| {
            if !index.can_restore || !scope.valid() {
                return Err(Error::InvalidInput);
            }
            let account = index.active().ok_or(Error::InvalidInput)?;
            let mut grant_id = [0; 16];
            rand::rngs::SysRng
                .try_fill_bytes(&mut grant_id)
                .map_err(|_| Error::Unavailable)?;
            let grant = McpGrant {
                revision: index.revision,
                data_id: account.data_id.clone(),
                grant_id,
                scope,
            };
            tx.write(
                GRANT,
                &serde_json::to_string(&grant).map_err(|_| Error::Unavailable)?,
            )
        })
        .await
    }

    /// 仅关闭 MCP，不改变学校登录。
    /// # Errors
    /// 账号变化或无法持久化时失败。
    pub async fn revoke_mcp(&self) -> Result<()> {
        self.transaction(|tx, index| {
            index.active().ok_or(Error::InvalidInput)?;
            clear(tx)
        })
        .await
    }

    #[doc = "在账号材料锁内执行同步本机日程操作。\n# Errors\n授权、代次或日程库不可用时拒绝操作。"]
    pub async fn with_mcp_agenda<T: Send + 'static>(
        &self,
        grant: McpGrant,
        action: impl FnOnce(&ubaa_core::facade::AgendaStore) -> T + Send + 'static,
    ) -> Result<T> {
        let root = self.root().to_owned();
        self.transaction(move |tx, index| {
            let current: McpGrant =
                serde_json::from_str(&tx.read(GRANT)?.ok_or(Error::InvalidInput)?)
                    .map_err(|_| Error::Unavailable)?;
            if !index.can_restore
                || !grant.scope.agenda_write
                || current != grant
                || grant.revision != index.revision
                || index
                    .active()
                    .is_none_or(|owner| owner.data_id != grant.data_id)
            {
                return Err(Error::InvalidInput);
            }
            let store = ubaa_core::facade::AgendaStore::open(&root, &grant.data_id)
                .map_err(|_| Error::Unavailable)?;
            Ok(action(&store))
        })
        .await
    }
}

#[test]
fn 旧版许可不授予邮箱访问权() {
    let raw = serde_json::json!({
        "data_id":"fixture","revision":1,"grant_id":[0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0],
        "scope":{"agenda_read":true,"include_personal_titles":false,"agenda_write":false,
            "academic":false,"spaces":false,"loans":false,"campus_info":false,
            "files":false,"recordings":false,"campus":null}
    });
    let grant: McpGrant = serde_json::from_value(raw).unwrap();
    assert!(grant.scope.valid());
    assert!(!grant.scope.mail);
}
