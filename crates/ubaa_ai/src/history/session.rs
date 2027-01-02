//! 普通会话从本账号的可见问答直接装配上下文。
use super::AiError;
use crate::CONTEXT_TURNS;

use rusqlite::{Connection, params};

#[derive(Default)]
pub(crate) struct Window {
    pub revision: i64,
    pub pairs: Vec<(String, String)>,
}

// 调用方在同一个事务中先核对账号和修订号。
pub(super) fn recent(conn: &Connection, id: &str, revision: i64) -> Result<Window, AiError> {
    let mut stmt = conn.prepare_cached(
        "SELECT unseal('turns.prompt',turn_id,prompt),unseal('turns.answer',turn_id,answer) FROM turns WHERE conversation=?1 AND deleted_at IS NULL ORDER BY created_at DESC,sort_order DESC,turn_id DESC LIMIT ?2",
    )?;
    let mut rows = stmt.query(params![id, CONTEXT_TURNS])?;
    let mut window = Window {
        revision,
        ..Window::default()
    };
    while let Some(row) = rows.next()? {
        window.pairs.push((row.get(0)?, row.get(1)?));
    }
    if window.pairs.is_empty() {
        return Err(AiError::History);
    }
    window.pairs.reverse();
    Ok(window)
}
