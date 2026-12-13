//! 独立于模型设置的本机读取许可。按账号别名保存，仅签发时的登录代次有效。
use crate::desktop::{Result, Session};
use rand::TryRng;
use serde::{Deserialize, Serialize};
use ubaa_vault::Error;

pub(super) fn grant_key(id: &str) -> String {
    format!("mcp-grant.v1.{id}")
}

#[derive(Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct McpScope {
    pub agenda: bool,
    /// 未选择校区时不允许查询空教室。
    pub campus: Option<String>,
}

#[derive(PartialEq, Eq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct McpGrant {
    generation: u64,
    continuity: u64,
    // 即使重新授予相同范围，旧进程也不能继续交付结果。
    revision: [u8; 16],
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
            let Some(raw) = tx.read(&grant_key(&account.id))? else {
                return Ok(None);
            };
            let grant: Option<McpGrant> =
                serde_json::from_str(&raw).map_err(|_| Error::Unavailable)?;
            Ok(grant
                .filter(|g| g.generation == index.generation && g.continuity == index.continuity))
        })
        .await
    }

    /// 调用方须先在终端向当前用户展示范围并取得明确批准。替换旧许可。
    /// # Errors
    /// 登录失效、范围为空或无法持久化时失败。
    pub async fn grant_mcp(&self, scope: McpScope) -> Result<()> {
        self.transaction(move |tx, index| {
            if !index.can_restore || (!scope.agenda && scope.campus.is_none()) {
                return Err(Error::InvalidInput);
            }
            let account = index.active().ok_or(Error::InvalidInput)?;
            let mut revision = [0; 16];
            rand::rngs::SysRng
                .try_fill_bytes(&mut revision)
                .map_err(|_| Error::Unavailable)?;
            let grant = McpGrant {
                generation: index.generation,
                continuity: index.continuity,
                revision,
                scope,
            };
            tx.write(
                &grant_key(&account.id),
                &serde_json::to_string(&grant).map_err(|_| Error::Unavailable)?,
            )
        })
        .await
    }

    /// 仅关闭 MCP，不改变学校登录。保存空许可，避免触发账号材料删除对账。
    /// # Errors
    /// 账号变化或无法持久化时失败。
    pub async fn revoke_mcp(&self) -> Result<()> {
        self.transaction(|tx, index| {
            let account = index.active().ok_or(Error::InvalidInput)?;
            tx.write(&grant_key(&account.id), "null")
        })
        .await
    }
}
