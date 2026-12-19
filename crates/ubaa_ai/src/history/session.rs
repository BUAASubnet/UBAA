//! 普通会话从本账号的可见问答直接装配上下文。
use super::AiError;
use crate::CONTEXT_TURNS;
use rig_core::{completion::ToolDefinition, message::Message};

use rusqlite::{Connection, params};

// 提问、系统提示和历史共用本机估算上限，组合任务的工具定义也计入其中。
const INPUT_TOKENS: usize = 16_384;
// 普通聊天同时启用校园、资料、指南、办理和记忆时，工具定义本身接近 16K。
// 普通和临时聊天为工具单独预留空间，不推断服务端的实际窗口。
const CHAT_TOOL_TOKENS: usize = 16_384;
const HISTORY_TOKENS: usize = 8192;
const RECENT_TOKENS: usize = 6144;

#[derive(Default)]
pub(crate) struct Window {
    pub revision: i64,
    pub pairs: Vec<(String, String)>,
    pub tainted: bool,
}

// 调用方在同一个事务中先核对账号和修订号。
pub(super) fn recent(conn: &Connection, id: &str, revision: i64) -> Result<Window, AiError> {
    let mut stmt = conn.prepare_cached(
        "SELECT prompt,answer,local_meta FROM turns WHERE conversation=?1 ORDER BY seq DESC LIMIT ?2",
    )?;
    let mut rows = stmt.query(params![id, CONTEXT_TURNS])?;
    let mut window = Window {
        revision,
        ..Window::default()
    };
    while let Some(row) = rows.next()? {
        let meta = row.get::<_, String>(2)?;
        window.tainted |= super::cards::LocalMeta::decode(&meta)?.external;
        window.pairs.push((row.get(0)?, row.get(1)?));
    }
    if window.pairs.is_empty() {
        return Err(AiError::History);
    }
    window.pairs.reverse();
    Ok(window)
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
pub(super) fn cost(question: &str, answer: &str) -> usize {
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

fn tool_cost<'a>(tools: impl IntoIterator<Item = &'a ToolDefinition>) -> Result<usize, AiError> {
    let mut total = 0;
    for tool in tools {
        total += tokens(&serde_json::to_string(tool).map_err(|_| AiError::Configuration)?) + 4;
    }
    Ok(total)
}

pub(super) fn fit(pairs: &[(String, String)], reserved: usize) -> Result<Vec<Message>, AiError> {
    let budget = INPUT_TOKENS
        .checked_sub(reserved)
        .ok_or(AiError::History)?
        .min(HISTORY_TOKENS);
    // 先掩码再摘录，避免截掉字段名后留下凭据。只处理最近十轮窗口内的完整问答。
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
                // 最新一轮单独超限时优先保留用户原话。摘录可能遗漏条件，不能据此免确认。
                let (q, a) = safe.last().ok_or(AiError::History)?;
                let note = "【上轮摘录，仅作背景，缺失条件请追问】";
                let room = budget.saturating_sub(tokens(note) + 12);
                let mut messages = Vec::new();
                if room >= 16 {
                    let prompt = if tokens(q) + 8 <= room {
                        q.to_string()
                    } else {
                        excerpt(q, room / 4)
                    };
                    let remaining = room.saturating_sub(tokens(&prompt));
                    let answer = if tokens(a) <= remaining {
                        a.to_string()
                    } else {
                        excerpt(a, remaining / 2)
                    };
                    messages.extend([
                        Message::user(format!("{note}{prompt}")),
                        Message::assistant(answer),
                    ]);
                }
                return Ok(messages);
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
fn saved_context_is_masked_before_compaction() {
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
    let wire = serde_json::to_string(&fit(&window.pairs, cost("", "")).unwrap()).unwrap();
    assert!(!wire.contains("731092") && !wire.contains("DemoOnly"));
    assert!(wire.contains("继续复习") && wire.contains("稍后再查"));
}
