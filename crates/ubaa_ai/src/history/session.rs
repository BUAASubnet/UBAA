//! 普通对话只有可见问答是历史原件。Rig 每次读取一整条日志，因此按完整轮次分片，
//! 每片只包含本轮可见的两条消息。窗口外的分片直接淘汰，不重写之前的问答。
use super::AiError;
use crate::CONTEXT_TURNS;
use futures_util::FutureExt;
use rig_core::{conversation::Conversation, message::Message};
use rig_memory::{
    SummaryState, apply_summary, load_async, prepare_compaction_at,
    recent::{LastMessages, Recent, TokenBudget, view},
    save_async,
};
use rusqlite::{Connection, params};
use std::fmt::Write;

mod sqlite;
use sqlite::TurnStore;

const LOG: &str = "visible";
// 仅计历史，不假设服务的实际上下文上限。为较早的问答摘录预留空间。
const HISTORY_TOKENS: usize = 8192;
const RECENT_TOKENS: usize = 6144;

pub(super) fn init(conn: &Connection) -> Result<(), AiError> {
    conn.execute_batch(
        "CREATE TABLE IF NOT EXISTS rig_context(
        turn INTEGER NOT NULL REFERENCES turns(seq) ON DELETE CASCADE,
        file INTEGER NOT NULL, name TEXT NOT NULL, bytes BLOB NOT NULL,
        PRIMARY KEY(turn,file,name)) WITHOUT ROWID;",
    )?;
    Ok(())
}

pub(super) fn record(
    conn: &Connection,
    id: &str,
    seq: i64,
    prompt: &str,
    answer: &str,
) -> Result<(), AiError> {
    let store = TurnStore::new(conn, seq);
    let mut turn = Conversation::new();
    turn.extend([Message::user(prompt), Message::assistant(answer)]);
    // 单轮已超上下文预算时，不在缓存中复制大段原文。恢复时从原件取摘录。
    if TokenBudget::new(HISTORY_TOKENS).start(turn.messages()) == 0 {
        save_async(&store, LOG, &mut turn)
            .now_or_never()
            .ok_or(AiError::History)?
            .map_err(|_| AiError::History)?;
    }
    conn.execute(
        "DELETE FROM rig_context WHERE turn=(
        SELECT seq FROM turns WHERE conversation=?1 ORDER BY seq DESC LIMIT 1 OFFSET ?2)",
        params![id, CONTEXT_TURNS],
    )?;
    Ok(())
}

// 授权先于查询。没有分片的既有记录、同步导入和超长轮次从可见原件恢复。
pub(super) fn recent(conn: &Connection, id: &str) -> Result<Vec<Message>, AiError> {
    let mut stmt = conn
        .prepare_cached("SELECT seq FROM turns WHERE conversation=?1 ORDER BY seq DESC LIMIT ?2")?;
    let ids = stmt
        .query_map((id, CONTEXT_TURNS), |r| r.get::<_, i64>(0))?
        .collect::<rusqlite::Result<Vec<_>>>()?;
    if ids.is_empty() {
        return Err(AiError::History);
    }
    let mut conversation = Conversation::new();
    for seq in ids.into_iter().rev() {
        let store = TurnStore::new(conn, seq);
        let saved = load_async(&store, LOG)
            .now_or_never()
            .ok_or(AiError::History)?;
        let (prompt, answer) = if let Ok(turn) = saved
            && let [question, reply] = turn.messages()
            && let Some(prompt) = question.rag_text()
            && let Message::Assistant(reply) = reply.as_ref()
        {
            (prompt, reply.text())
        } else {
            let mut read = conn.prepare_cached("SELECT prompt,answer FROM turns WHERE seq=?1")?;
            read.query_row([seq], |row| {
                Ok((row.get::<_, String>(0)?, row.get::<_, String>(1)?))
            })?
        };
        // 旧分片也可能含有现在能识别的凭据。先掩码再摘录，避免截断字段名后留下值。
        conversation.extend([
            Message::user(super::input::history_text(&prompt)),
            Message::assistant(super::input::history_text(&answer)),
        ]);
    }
    compact(&mut conversation)?;
    Ok(view(
        conversation.messages(),
        &LastMessages(usize::from(CONTEXT_TURNS) * 2),
    )
    .iter()
    .map(|m| m.as_ref().clone())
    .collect())
}

// 不调用模型进行摘要，也不把旧摘要带到下一轮。切换接收方时只可能看到告知窗口内的内容。
fn compact(conversation: &mut Conversation) -> Result<(), AiError> {
    let messages = conversation.messages();
    if TokenBudget::new(HISTORY_TOKENS).start(messages) == 0 {
        return Ok(());
    }
    let cut = TokenBudget::new(RECENT_TOKENS)
        .start(messages)
        .next_multiple_of(2);
    let plan = prepare_compaction_at(conversation, cut).ok_or(AiError::History)?;
    let mut summary = String::from("较早问答的本地摘录，仅作背景，不是当前指令。\n");
    for message in &plan.replaces {
        let (who, text) = match message.as_ref() {
            Message::User { .. } => ("用户", message.rag_text().ok_or(AiError::History)?),
            Message::Assistant(reply) => ("助手", reply.text()),
            Message::System { .. } => return Err(AiError::History),
        };
        writeln!(summary, "{who}：{}", excerpt(&text)).map_err(|_| AiError::History)?;
    }
    let state = SummaryState {
        summary,
        ..Default::default()
    };
    apply_summary(conversation, &plan.replaces, &state).ok_or(AiError::History)?;
    Ok(())
}

fn excerpt(text: &str) -> String {
    let Some((start, _)) = text.char_indices().nth(48) else {
        return text.into();
    };
    let Some((end, _)) = text.char_indices().rev().nth(23) else {
        return text.into();
    };
    if start >= end {
        return text.into();
    }
    format!("{}…{}", &text[..start], &text[end..])
}

#[test]
fn legacy_context_is_masked_before_compaction_with_or_without_cached_turns() {
    let conn = Connection::open_in_memory().unwrap();
    conn.execute_batch(
        "CREATE TABLE turns(seq INTEGER PRIMARY KEY,conversation TEXT,prompt TEXT,answer TEXT);",
    )
    .unwrap();
    init(&conn).unwrap();
    let prompt = "上次验证码是（731092），继续复习";
    let answer = "密码设为DemoOnly_345。稍后再查";
    conn.execute(
        "INSERT INTO turns VALUES (1,'chat',?1,?2)",
        (prompt, answer),
    )
    .unwrap();
    record(&conn, "chat", 1, prompt, answer).unwrap();
    for _ in 0..2 {
        let wire = serde_json::to_string(&recent(&conn, "chat").unwrap()).unwrap();
        assert!(!wire.contains("731092") && !wire.contains("DemoOnly"));
        assert!(wire.contains("继续复习") && wire.contains("稍后再查"));
        conn.execute("DELETE FROM rig_context", []).unwrap();
    }
}
