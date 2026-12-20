use crate::{AiError, Assistant, History, HistorySession, agent::runtime::*};
use std::sync::{Arc, Mutex};

fn binding(ai: &Assistant) -> AgentBinding {
    AgentBinding {
        campus: crate::agent::tools::Campus::Unknown,
        academic: crate::agent::tools::Academic::Unknown,
        account_id: "fixture".into(),
        recipient_id: "model".into(),
        session_id: "page".into(),
        auth_generation: 1,
        backend: None,
        writes: None,
        memories: None,
        guard: ai.account.clone(),
    }
}
pub(crate) fn page(ai: &Assistant) -> AgentSession {
    AgentSession::new(ai.clone(), binding(ai))
}
pub(crate) async fn ask(session: &AgentSession, prompt: &str) -> Result<(), AiError> {
    answer(session, prompt, |_| {}).await.map(drop)
}
pub(crate) async fn answer(
    session: &AgentSession,
    prompt: &str,
    observe: impl Fn(&str) + Send + Sync + 'static,
) -> Result<String, AiError> {
    let text = Arc::new(Mutex::new(String::new()));
    let output = text.clone();
    let turn = session.start_turn(
        AgentTurnInput::UserMessage {
            images: vec![],
            text: prompt.into(),
        },
        AgentLimits {
            max_requests: 2,
            max_rounds: 1,
            max_tools: 1,
        },
        move |event| {
            if let AgentEvent::TextDelta(delta) = event {
                output.lock().unwrap().push_str(&delta);
                observe(&delta);
            }
        },
    )?;
    turn.run(&ToolRegistry::default()).await?;
    Ok(text.lock().unwrap().clone())
}
pub(crate) async fn saved(
    ai: &Assistant,
    db: &History,
    service: &str,
    id: &str,
    prompt: &str,
) -> Result<(), AiError> {
    let (_root, guard) = super::account::account();
    let account = db.account_alias()?;
    let source = HistorySession::saved(
        db,
        &account,
        id,
        service,
        ai.account.as_ref().unwrap_or(&guard),
    )?
    .begin()?;
    let history = AgentHistory {
        account_id: account.clone(),
        recipient_id: service.into(),
        session_id: id.into(),
        exchanges: source
            .exchanges()
            .into_iter()
            .map(|(prompt, answer)| HistoryExchange { prompt, answer })
            .collect(),
    };
    let session = AgentSession::with_history(
        ai.clone(),
        AgentBinding {
            account_id: account,
            recipient_id: service.into(),
            session_id: id.into(),
            ..binding(ai)
        },
        history,
    )?;
    let text = answer(&session, prompt, |_| {}).await?;
    source.finish(prompt, &text, 1, vec![])
}
