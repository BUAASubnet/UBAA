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
        "SELECT prompt,answer FROM turns WHERE conversation=?1 ORDER BY seq DESC LIMIT ?2",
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

#[test]
fn saved_context_preserves_old_rows() {
    let conn = Connection::open_in_memory().unwrap();
    conn.execute_batch(
        "CREATE TABLE turns(seq INTEGER PRIMARY KEY,conversation TEXT,prompt TEXT,answer TEXT,local_meta TEXT);",
    )
    .unwrap();
    let prompt = "上次验证码是（731092），继续复习";
    let answer = "密码设为DemoOnly_345。稍后再查";
    conn.execute(
        r#"INSERT INTO turns VALUES (1,'chat',?1,?2,'{"external":false,"cards":[]}')"#,
        (prompt, answer),
    )
    .unwrap();
    let window = recent(&conn, "chat", 1).unwrap();
    assert_eq!(window.pairs, [(prompt.to_owned(), answer.to_owned())]);
}
