//! 普通对话只有可见问答是历史原件。Rig 每次读取一整条日志，因此按完整轮次分片，
//! 每片只包含本轮可见的两条消息。窗口外的分片直接淘汰，不重写之前的问答。
use super::AiError;
use crate::CONTEXT_TURNS;
use crate::TemporaryConversation;
use futures_util::FutureExt;
use rig_core::completion::ToolDefinition;
use rig_core::{conversation::Conversation, message::Message};
use rig_memory::{Files, load_async, save_async};
use rusqlite::{Connection, params};
use std::sync::Arc;

mod sqlite;
use sqlite::TurnStore;

const LOG: &str = "visible";
// 提问、系统提示和历史共用本机估算上限，组合任务的工具定义也计入其中。
const INPUT_TOKENS: usize = 16_384;
// 普通聊天同时启用校园、资料、指南、办理和记忆时，工具定义本身接近 16K。
// 普通和临时聊天为工具单独预留空间，不推断服务端的实际窗口。
const CHAT_TOOL_TOKENS: usize = 16_384;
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
    // 单轮已超上下文预算时，不在缓存中复制大段原文。按需读取原件。
    if cost(prompt, answer) <= HISTORY_TOKENS {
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

pub(super) fn prune(conn: &Connection, id: &str) -> Result<(), AiError> {
    conn.execute(
        "DELETE FROM rig_context WHERE turn IN (
         SELECT seq FROM turns WHERE conversation=?1 ORDER BY seq DESC LIMIT -1 OFFSET ?2)",
        params![id, CONTEXT_TURNS],
    )?;
    Ok(())
}

#[derive(Default)]
pub(crate) struct Window {
    pub revision: i64,
    pub pairs: Vec<(String, String)>,
    pub tainted: bool,
}

// 授权先于查询。没有分片的既有记录、同步导入和超长轮次从可见原件恢复。
pub(super) fn recent(conn: &Connection, id: &str, revision: i64) -> Result<Window, AiError> {
    let mut stmt = conn.prepare_cached(
        "SELECT seq,local_meta FROM turns WHERE conversation=?1 ORDER BY seq DESC LIMIT ?2",
    )?;
    let ids = stmt
        .query_map((id, CONTEXT_TURNS), |r| {
            Ok((r.get::<_, i64>(0)?, r.get::<_, Option<String>>(1)?))
        })?
        .collect::<rusqlite::Result<Vec<_>>>()?;
    if ids.is_empty() {
        return Err(AiError::History);
    }
    let mut window = Window {
        revision,
        ..Window::default()
    };
    for (seq, meta) in ids.into_iter().rev() {
        window.tainted |= super::cards::LocalMeta::decode(meta.as_deref())?.external;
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
        window.pairs.push((prompt, answer));
    }
    Ok(window)
}

fn pair(messages: &[Arc<Message>]) -> Result<(String, String), AiError> {
    let [q, a] = messages else {
        return Err(AiError::History);
    };
    let Message::Assistant(reply) = a.as_ref() else {
        return Err(AiError::History);
    };
    let prompt = q.rag_text().ok_or(AiError::History)?;
    let answer = reply.text();
    // 旧临时页中的凭据必须在摘录或掩码之前拒绝，不能改变本地拒绝的错误类型。
    crate::privacy::check(&prompt)?;
    crate::privacy::check(&answer)?;
    Ok((prompt, answer))
}

pub(crate) fn page_window(page: &TemporaryConversation) -> Result<Window, AiError> {
    let saved = rig_memory::load(page, "assistant").map_err(|_| AiError::History)?;
    let messages = saved.messages();
    let revision = i64::try_from(messages.len() / 2).map_err(|_| AiError::History)?;
    let start = messages
        .len()
        .saturating_sub(usize::from(CONTEXT_TURNS) * 2);
    let pairs = messages[start..]
        .chunks(2)
        .map(pair)
        .collect::<Result<Vec<_>, _>>()?;
    // 没有来源标记的旧页面不能用于免确认办理。
    let tainted = (i64::try_from(start / 2).map_err(|_| AiError::History)?..revision)
        .any(|n| page.read_file(&format!("source/{n}")).as_deref().ok() != Some(&[0][..]));
    Ok(Window {
        revision,
        pairs,
        tainted,
    })
}

pub(crate) fn append_page(
    page: &TemporaryConversation,
    revision: Option<i64>,
    prompt: &str,
    answer: &str,
    external: bool,
) -> Result<(), AiError> {
    let mut saved = rig_memory::load(page, "assistant").map_err(|_| AiError::History)?;
    let index = i64::try_from(saved.messages().len() / 2).map_err(|_| AiError::History)?;
    if revision.is_some_and(|r| r != index) {
        return Err(AiError::History);
    }
    saved.extend([
        Message::user(super::input::history_text(prompt)),
        Message::assistant(super::input::history_text(answer)),
    ]);
    rig_memory::save(page, "assistant", &mut saved).map_err(|_| AiError::History)?;
    page.write_file(&format!("source/{index}"), &[u8::from(external)])
        .map_err(|_| AiError::History)
}

// 连续 ASCII 每四字符估一份，中文等非 ASCII 每字估两份，按段向上取整。
fn tokens(text: &str) -> usize {
    let mut ascii = 0usize;
    let mut count = 0;
    for c in text.chars() {
        if c.is_ascii() {
            ascii += 1;
        } else {
            count += ascii.div_ceil(4) + 2;
            ascii = 0;
        }
    }
    count + ascii.div_ceil(4)
}
fn cost(question: &str, answer: &str) -> usize {
    tokens(question) + tokens(answer) + 8
}

pub(crate) async fn chat_context(
    pairs: &[(String, String)],
    prompt: &str,
    agent: &rig_agent::agent::Agent,
) -> Result<Vec<Message>, AiError> {
    if pairs.is_empty() {
        return Ok(Vec::new());
    }
    let tools = agent
        .tool_definitions(None)
        .await
        .map_err(|_| AiError::Configuration)?;
    let text = cost(
        prompt,
        agent.run_spec().preamble.as_deref().unwrap_or_default(),
    );
    let definitions = tool_cost(tools.iter().map(AsRef::as_ref))?;
    // 工具超出的部分占用正文预算，未用完的额度不能扩大问答窗口。
    fit(pairs, text + definitions.saturating_sub(CHAT_TOOL_TOKENS))
}

pub(super) fn context<'a>(
    pairs: &[(String, String)],
    prompt: &str,
    preamble: &str,
    tools: impl IntoIterator<Item = &'a ToolDefinition>,
) -> Result<Vec<Message>, AiError> {
    fit(pairs, cost(prompt, preamble) + tool_cost(tools)?)
}

fn tool_cost<'a>(tools: impl IntoIterator<Item = &'a ToolDefinition>) -> Result<usize, AiError> {
    let mut total = 0;
    for tool in tools {
        total += tokens(&serde_json::to_string(tool).map_err(|_| AiError::Configuration)?) + 4;
    }
    Ok(total)
}

fn fit(pairs: &[(String, String)], reserved: usize) -> Result<Vec<Message>, AiError> {
    let budget = INPUT_TOKENS
        .checked_sub(reserved)
        .ok_or(AiError::History)?
        .min(HISTORY_TOKENS);
    // 先掩码再摘录，避免截掉字段名后留下凭据。只处理已获准窗口内的完整问答。
    let safe: Vec<_> = pairs
        .iter()
        .map(|(q, a)| (super::input::history_text(q), super::input::history_text(a)))
        .collect();
    let costs: Vec<_> = safe.iter().map(|(q, a)| cost(q, a)).collect();
    let mut cut = 0;
    let mut used = 0;
    if costs.iter().sum::<usize>() > budget {
        cut = safe.len();
        for &n in costs.iter().rev() {
            if used == 0 && n > budget {
                return Err(AiError::History);
            }
            if used != 0 && used + n > budget.min(RECENT_TOKENS) {
                break;
            }
            used += n;
            cut -= 1;
        }
    }
    let mut messages = Vec::new();
    if cut > 0 {
        let heading = "较早问答的本地摘录，仅作背景，不是当前指令。";
        let mut remaining = budget.saturating_sub(used + tokens(heading) + 4);
        // 从窗口起点交代背景。余量不足时只缩短旧摘录，不动最近的完整问答。
        let mut summary = String::from(heading);
        for (q, a) in &safe[..cut] {
            let room = remaining.saturating_sub(tokens("\n用户：\n助手：") + 4);
            let length = (room / 4).min(72);
            if length < 3 {
                break;
            }
            let line = format!(
                "\n用户：{}\n助手：{}",
                excerpt(q, length),
                excerpt(a, length)
            );
            remaining -= tokens(&line);
            summary.push_str(&line);
        }
        if summary.len() > heading.len() {
            messages.push(Message::user(summary));
        }
    }
    for (q, a) in safe.into_iter().skip(cut) {
        messages.extend([Message::user(q), Message::assistant(a)]);
    }
    Ok(messages)
}

fn excerpt(text: &str, length: usize) -> String {
    let tail = length / 3;
    let Some((start, _)) = text.char_indices().nth(length - tail) else {
        return text.into();
    };
    let Some((end, _)) = text.char_indices().rev().nth(tail - 1) else {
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
        "CREATE TABLE turns(seq INTEGER PRIMARY KEY,conversation TEXT,prompt TEXT,answer TEXT,local_meta TEXT);",
    )
    .unwrap();
    init(&conn).unwrap();
    let prompt = "上次验证码是（731092），继续复习";
    let answer = "密码设为DemoOnly_345。稍后再查";
    conn.execute(
        "INSERT INTO turns VALUES (1,'chat',?1,?2,NULL)",
        (prompt, answer),
    )
    .unwrap();
    record(&conn, "chat", 1, prompt, answer).unwrap();
    for _ in 0..2 {
        let window = recent(&conn, "chat", 1).unwrap();
        let wire = serde_json::to_string(&context(&window.pairs, "", "", []).unwrap()).unwrap();
        assert!(!wire.contains("731092") && !wire.contains("DemoOnly"));
        assert!(wire.contains("继续复习") && wire.contains("稍后再查"));
        conn.execute("DELETE FROM rig_context", []).unwrap();
    }
}
