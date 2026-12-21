//! 只统计密文长度和数据库页，清理不接触会话或凭据。
use super::{
    CacheError, CacheResult, Connection, Control, Crypto, Generation, OfflineRepository,
    OptionalExtension, control_aad, load_current_control, require_active,
};
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub struct CacheUsage {
    pub entry_count: u64,
    pub content_bytes: u64,
    pub database_bytes: u64,
    pub reusable_bytes: u64,
    pub soft_limit_bytes: u64,
    pub hard_limit_bytes: u64,
}
pub(super) fn prepare_control(
    db: &Connection,
    crypto: &Crypto,
    account: &str,
    new_database: bool,
) -> CacheResult<Generation> {
    let body: Option<Vec<u8>> = db
        .query_row("SELECT body FROM control WHERE id=1", [], |r| r.get(0))
        .optional()
        .map_err(CacheError::from)?;
    if let Some(body) = body {
        return crypto
            .open::<Control>(&body, &control_aad(account))
            .map(|control| control.handle_generation());
    }
    if !new_database {
        return Err(CacheError::Corrupt);
    }
    let control = Control {
        schema_version: super::CACHE_SCHEMA_VERSION,
        epoch: 0,
        revision: 0,
        mutation_seq: 0,
        active: true,
        generation: 0,
        database_id: database_id()?,
    };
    let body = crypto.seal(&control, &control_aad(account))?;
    db.execute("INSERT INTO control VALUES(1,?1)", [body])
        .map_err(CacheError::from)?;
    Ok(control.handle_generation())
}
fn database_id() -> CacheResult<[u8; 16]> {
    use rand::TryRng as _;
    let mut id = [0; 16];
    rand::rngs::SysRng
        .try_fill_bytes(&mut id)
        .map_err(|_| CacheError::Unavailable)?;
    Ok(id)
}
impl OfflineRepository {
    /// 不读取业务正文，仅返回当前账号的数值用量与限额。
    ///
    /// # Errors
    /// 已退出、旧代次、损坏或本地存储失败保持稳定错误。
    pub fn usage(&mut self) -> CacheResult<CacheUsage> {
        let tx = self.db.transaction().map_err(CacheError::from)?;
        require_active(&load_current_control(
            &tx,
            &self.crypto,
            &self.account,
            self.generation,
        )?)?;
        let (entry_count, content_bytes): (i64, i64) = tx
            .query_row(
                "SELECT COUNT(*), COALESCE(SUM(length(body)),0) FROM entries",
                [],
                |r| Ok((r.get(0)?, r.get(1)?)),
            )
            .map_err(CacheError::from)?;
        let pages: i64 = tx
            .pragma_query_value(None, "page_count", |r| r.get(0))
            .map_err(CacheError::from)?;
        let size: i64 = tx
            .pragma_query_value(None, "page_size", |r| r.get(0))
            .map_err(CacheError::from)?;
        let free: i64 = tx
            .pragma_query_value(None, "freelist_count", |r| r.get(0))
            .map_err(CacheError::from)?;
        let unsigned = |value| u64::try_from(value).map_err(|_| CacheError::Corrupt);
        let value = CacheUsage {
            entry_count: unsigned(entry_count)?,
            content_bytes: unsigned(content_bytes)?,
            database_bytes: unsigned(pages.checked_mul(size).ok_or(CacheError::Capacity)?)?,
            reusable_bytes: unsigned(free.checked_mul(size).ok_or(CacheError::Capacity)?)?,
            soft_limit_bytes: self.limits.soft_bytes,
            hard_limit_bytes: self.limits.hard_bytes,
        };
        tx.commit().map_err(CacheError::from)?;
        Ok(value)
    }
    pub(crate) fn validate_handle(&mut self) -> CacheResult<()> {
        let tx = self.db.transaction().map_err(CacheError::from)?;
        require_active(&load_current_control(
            &tx,
            &self.crypto,
            &self.account,
            self.generation,
        )?)?;
        tx.commit().map_err(CacheError::from)
    }
}
