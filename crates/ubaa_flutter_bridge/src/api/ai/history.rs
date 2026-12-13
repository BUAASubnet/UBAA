//! 本机历史归账号，续聊句柄绑定接收方，临时对话仅保留在内存中。
use super::{BridgeAiError, task::history::BridgeAiHistoryCard};
use std::path::Path;
use ubaa_ai::{AiError, History, TemporaryConversation};

#[flutter_rust_bridge::frb(opaque)]
pub struct BridgeAiHistory {
    pub(super) inner: History,
}

pub struct BridgeAiSummary {
    pub id: String,
    pub title: String,
    pub updated_at_ms: i64,
    pub service: String,
}

pub struct BridgeAiPreview {
    pub revision: i64,
    pub messages: Vec<BridgeAiMessage>,
}

pub struct BridgeAiMessage {
    pub text: String,
    pub from_user: bool,
    pub cards: Vec<BridgeAiHistoryCard>,
}

#[derive(Clone)]
pub(super) enum Conversation {
    Saved {
        history: History,
        service: String,
        id: String,
    },
    Temporary(TemporaryConversation),
}

#[flutter_rust_bridge::frb(opaque)]
#[derive(Clone)]
pub struct BridgeAiConversation {
    pub(super) inner: Conversation,
    pub(super) agenda: std::sync::Arc<tokio::sync::Mutex<Option<super::actions::Session>>>,
}

impl BridgeAiConversation {
    #[flutter_rust_bridge::frb(sync)]
    #[must_use]
    pub fn temporary() -> Self {
        Self {
            agenda: std::sync::Arc::default(),
            inner: Conversation::Temporary(TemporaryConversation::default()),
        }
    }
}

pub(super) async fn task<T: Send + 'static>(
    action: impl FnOnce() -> Result<T, AiError> + Send + 'static,
) -> Result<T, BridgeAiError> {
    tokio::task::spawn_blocking(action)
        .await
        .map_err(|_| AiError::History)?
        .map_err(Into::into)
}

impl BridgeAiHistory {
    /// # Errors
    /// 本机账号标识无效或历史库不可用。
    pub async fn open(config_dir: String, account_id: String) -> Result<Self, BridgeAiError> {
        task(move || {
            Ok(Self {
                inner: History::open(Path::new(&config_dir), &account_id)?,
            })
        })
        .await
    }

    /// # Errors
    /// 准备新对话失败。
    pub async fn create(&self, service: String, title: String) -> Result<String, BridgeAiError> {
        let db = self.inner.clone();
        task(move || db.create(&service, &title)).await
    }

    /// # Errors
    /// 读取历史标题失败。
    pub async fn list(&self) -> Result<Vec<BridgeAiSummary>, BridgeAiError> {
        let db = self.inner.clone();
        task(move || {
            Ok(db
                .list()?
                .into_iter()
                .map(|row| BridgeAiSummary {
                    id: row.id,
                    service: row.service,
                    title: row.title,
                    updated_at_ms: row.updated_at_ms,
                })
                .collect())
        })
        .await
    }

    /// 搜索本账号的普通对话正文，不跨桥传递问答。
    /// # Errors
    /// 本机历史数据库不可用。
    pub async fn search_messages(&self, query: String) -> Result<Vec<String>, BridgeAiError> {
        let db = self.inner.clone();
        task(move || db.search_messages(&query)).await
    }

    /// # Errors
    /// 对话不存在或无法读取。
    pub async fn messages(&self, id: String) -> Result<BridgeAiPreview, BridgeAiError> {
        let db = self.inner.clone();
        task(move || {
            let (revision, turns) = db.preview_cards(&id)?;
            let mut messages = Vec::with_capacity(turns.len() * 2);
            for turn in turns {
                messages.push(BridgeAiMessage {
                    text: turn.prompt,
                    from_user: true,
                    cards: vec![],
                });
                messages.push(BridgeAiMessage {
                    text: turn.answer,
                    from_user: false,
                    cards: turn.cards.into_iter().map(Into::into).collect(),
                });
            }
            Ok(BridgeAiPreview { revision, messages })
        })
        .await
    }

    /// # Errors
    /// 对话已删除或标题保存失败。
    pub async fn rename(&self, id: String, title: String) -> Result<(), BridgeAiError> {
        let db = self.inner.clone();
        task(move || db.rename(&id, &title)).await
    }

    /// # Errors
    /// 无法删除指定对话。
    pub async fn delete(&self, id: String) -> Result<(), BridgeAiError> {
        let db = self.inner.clone();
        task(move || db.delete(&id)).await
    }

    /// # Errors
    /// 清空当前账号的历史失败。
    pub async fn clear(&self) -> Result<(), BridgeAiError> {
        let db = self.inner.clone();
        task(move || db.clear()).await
    }

    /// 用户确认后替换该对话唯一的接收方。
    ///
    /// # Errors
    /// 对话不存在或无法保存授权。
    pub async fn authorize(
        &self,
        id: String,
        service: String,
        revision: i64,
    ) -> Result<(), BridgeAiError> {
        let db = self.inner.clone();
        task(move || db.authorize(&id, &service, revision)).await
    }

    /// 续聊时由 Rig 在发起请求前读取对话，已删除或服务不匹配时会拒绝请求。
    #[flutter_rust_bridge::frb(sync)]
    #[must_use]
    pub fn conversation(&self, service: String, id: String) -> BridgeAiConversation {
        BridgeAiConversation {
            agenda: std::sync::Arc::default(),
            inner: Conversation::Saved {
                history: self.inner.clone(),
                service,
                id,
            },
        }
    }
}
