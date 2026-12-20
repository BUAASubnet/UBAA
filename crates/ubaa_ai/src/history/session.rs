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
        let prompt: String = row.get(0)?;
        let answer: String = row.get(1)?;
        window.pairs.push((
            super::input::history_text(&prompt).into_owned(),
            super::input::history_text(&answer).into_owned(),
        ));
    }
    if window.pairs.is_empty() {
        return Err(AiError::History);
    }
    window.pairs.reverse();
    Ok(window)
}

#[test]
fn saved_context_masks_credentials_from_old_rows() {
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
    let wire = serde_json::to_string(&window.pairs).unwrap();
    assert!(!wire.contains("731092") && !wire.contains("DemoOnly"));
    assert!(wire.contains("继续复习") && wire.contains("稍后再查"));
}
