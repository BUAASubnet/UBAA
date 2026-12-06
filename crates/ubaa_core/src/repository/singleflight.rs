//! 同查询单飞合并（`QuerySingleflight`）：相同查询并发合并，写失效主动取消陈旧在途。

use std::collections::BTreeMap;
use std::future::Future;
use std::sync::{Arc, Mutex};

use tokio::sync::watch;

use crate::error::{ErrorCode, ErrorKind, Result, UbaaError};
use crate::transport::CancellationToken;

#[derive(Clone, Debug, Eq, Ord, PartialEq, PartialOrd)]
pub(crate) struct SingleflightKey {
    pub(crate) domain: &'static str,
    pub(crate) key: String,
}

impl SingleflightKey {
    #[must_use]
    pub(crate) fn new(domain: &'static str, key: impl Into<String>) -> Self {
        Self {
            domain,
            key: key.into(),
        }
    }
}

struct InFlightSlot {
    id: u64,
    cancel: CancellationToken,
    tx: watch::Sender<Option<Result<Vec<u8>>>>,
}

/// 同查询并发合并注册表。写入失效时主动取消同域名在途查询并从表移除，
/// 确保写后发起的新查询不会搭车旧在途响应。
#[derive(Default)]
pub(crate) struct QuerySingleflight {
    inner: Mutex<SingleflightInner>,
}

#[derive(Default)]
struct SingleflightInner {
    next_id: u64,
    slots: BTreeMap<SingleflightKey, Arc<InFlightSlot>>,
}

struct LeaderGuard<'a> {
    owner: &'a QuerySingleflight,
    key: SingleflightKey,
    id: u64,
    slot: Arc<InFlightSlot>,
    completed: bool,
}

impl Drop for LeaderGuard<'_> {
    fn drop(&mut self) {
        if !self.completed {
            let mut inner = self
                .owner
                .inner
                .lock()
                .unwrap_or_else(std::sync::PoisonError::into_inner);
            if inner.slots.get(&self.key).is_some_and(|s| s.id == self.id) {
                inner.slots.remove(&self.key);
            }
            let _ = self.slot.tx.send(Some(Err(UbaaError::new(
                ErrorCode::InternalError,
                ErrorKind::Internal,
                false,
                "查询已取消",
            ))));
        }
    }
}

impl QuerySingleflight {
    #[must_use]
    pub(crate) fn new() -> Self {
        Self::default()
    }

    pub(crate) fn cancel_domain(&self, domain: &str) -> usize {
        let mut inner = self
            .inner
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        let matching: Vec<SingleflightKey> = inner
            .slots
            .keys()
            .filter(|k| k.domain == domain)
            .cloned()
            .collect();
        let count = matching.len();
        for key in matching {
            if let Some(slot) = inner.slots.remove(&key) {
                slot.cancel.cancel();
                let _ = slot.tx.send(Some(Err(UbaaError::new(
                    ErrorCode::InternalError,
                    ErrorKind::Internal,
                    false,
                    "查询因写入失效已取消",
                ))));
            }
        }
        count
    }

    pub(crate) fn cancel_all(&self) {
        let mut inner = self
            .inner
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        for (_, slot) in std::mem::take(&mut inner.slots) {
            slot.cancel.cancel();
            let _ = slot.tx.send(Some(Err(UbaaError::new(
                ErrorCode::InternalError,
                ErrorKind::Internal,
                false,
                "查询已取消",
            ))));
        }
    }

    /// 合并并发完全相同的查询；若触发 `cancel_domain`，后续新查询不再命中已移除旧槽。
    pub(crate) async fn run<T, F, Fut>(&self, key: SingleflightKey, work: F) -> Result<T>
    where
        T: serde::Serialize + serde::de::DeserializeOwned,
        F: FnOnce(CancellationToken) -> Fut,
        Fut: Future<Output = Result<T>>,
    {
        enum Role {
            Leader(u64, Arc<InFlightSlot>),
            Follower(watch::Receiver<Option<Result<Vec<u8>>>>),
        }

        let role = {
            let mut inner = self
                .inner
                .lock()
                .unwrap_or_else(std::sync::PoisonError::into_inner);
            if let Some(existing) = inner.slots.get(&key)
                && !existing.cancel.is_cancelled()
            {
                Role::Follower(existing.tx.subscribe())
            } else {
                inner.next_id = inner.next_id.wrapping_add(1);
                let id = inner.next_id;
                let (tx, _rx) = watch::channel(None);
                let slot = Arc::new(InFlightSlot {
                    id,
                    cancel: CancellationToken::new(),
                    tx,
                });
                inner.slots.insert(key.clone(), Arc::clone(&slot));
                Role::Leader(id, slot)
            }
        };

        match role {
            Role::Follower(mut rx) => loop {
                if let Some(result) = rx.borrow_and_update().clone() {
                    let bytes = result?;
                    return serde_json::from_slice(&bytes)
                        .map_err(|_| UbaaError::upstream_changed("单飞共享结果解析失败"));
                }
                if rx.changed().await.is_err() {
                    return Err(UbaaError::network_error("共享查询已中断"));
                }
            },
            Role::Leader(id, slot) => {
                let mut guard = LeaderGuard {
                    owner: self,
                    key: key.clone(),
                    id,
                    slot: Arc::clone(&slot),
                    completed: false,
                };
                let cancel = slot.cancel.clone();
                let outcome = tokio::select! {
                    biased;
                    () = cancel.cancelled() => Err(UbaaError::new(
                        ErrorCode::InternalError,
                        ErrorKind::Internal,
                        false,
                        "查询已取消",
                    )),
                    res = work(cancel.clone()) => res,
                };
                let serialized = outcome.as_ref().map(|value| {
                    serde_json::to_vec(value)
                        .map_err(|_| UbaaError::upstream_changed("单飞共享结果序列化失败"))
                });
                {
                    let mut inner = self
                        .inner
                        .lock()
                        .unwrap_or_else(std::sync::PoisonError::into_inner);
                    if inner.slots.get(&key).is_some_and(|s| s.id == id) {
                        inner.slots.remove(&key);
                    }
                }
                let broadcast_payload = match serialized {
                    Ok(Ok(bytes)) => Ok(bytes),
                    Ok(Err(err)) => Err(err),
                    Err(err) => Err(err.clone()),
                };
                guard.completed = true;
                let _ = slot.tx.send(Some(broadcast_payload));
                outcome
            }
        }
    }
}
