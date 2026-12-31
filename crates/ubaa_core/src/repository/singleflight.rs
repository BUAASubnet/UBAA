//! 同查询单飞合并（`QuerySingleflight`）：相同查询并发合并，写失效主动取消陈旧在途。

use std::any::Any;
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

// 进程内共享原始类型，保留路线和错误中不参与序列化的会话信息。
type FlightResult = Result<Arc<dyn Any + Send + Sync>>;

struct InFlightSlot {
    id: u64,
    waiters: usize,
    cancel: CancellationToken,
    tx: watch::Sender<Option<FlightResult>>,
}

/// 同查询的任务由仓储持有。每位调用者只持有自己的订阅，最后一位退出时停止任务。
#[derive(Clone, Default)]
pub(crate) struct QuerySingleflight {
    inner: Arc<Mutex<SingleflightInner>>,
}

#[derive(Default)]
struct SingleflightInner {
    next_id: u64,
    slots: BTreeMap<SingleflightKey, InFlightSlot>,
}

struct Registration<'a> {
    owner: &'a QuerySingleflight,
    key: SingleflightKey,
    id: u64,
}

impl Drop for Registration<'_> {
    fn drop(&mut self) {
        let mut inner = self.owner.lock();
        if let Some(slot) = inner.slots.get_mut(&self.key)
            && slot.id == self.id
        {
            slot.waiters -= 1;
            if slot.waiters == 0
                && let Some(slot) = inner.slots.remove(&self.key)
            {
                slot.cancel.cancel();
            }
        }
    }
}

struct Worker {
    owner: QuerySingleflight,
    key: SingleflightKey,
    id: u64,
}

impl Worker {
    fn finish(&self, outcome: FlightResult) {
        let mut inner = self.owner.lock();
        if inner
            .slots
            .get(&self.key)
            .is_some_and(|slot| slot.id == self.id)
            && let Some(slot) = inner.slots.remove(&self.key)
        {
            slot.tx.send_replace(Some(outcome));
        }
    }
}

impl Drop for Worker {
    fn drop(&mut self) {
        self.finish(Err(cancelled()));
    }
}

fn cancelled() -> UbaaError {
    UbaaError::new(
        ErrorCode::InternalError,
        ErrorKind::Internal,
        false,
        "共享查询已取消",
    )
}

impl QuerySingleflight {
    #[must_use]
    pub(crate) fn new() -> Self {
        Self::default()
    }

    fn lock(&self) -> std::sync::MutexGuard<'_, SingleflightInner> {
        self.inner
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
    }

    pub(crate) fn cancel_domain(&self, domain: &str) -> usize {
        let mut inner = self.lock();
        let matching: Vec<_> = inner
            .slots
            .keys()
            .filter(|key| key.domain == domain)
            .cloned()
            .collect();
        for key in &matching {
            if let Some(slot) = inner.slots.remove(key) {
                slot.cancel.cancel();
                slot.tx.send_replace(Some(Err(cancelled())));
            }
        }
        matching.len()
    }

    pub(crate) fn cancel_all(&self) {
        let mut inner = self.lock();
        for (_, slot) in std::mem::take(&mut inner.slots) {
            slot.cancel.cancel();
            slot.tx.send_replace(Some(Err(cancelled())));
        }
    }

    pub(crate) async fn run<T, F, Fut>(&self, key: SingleflightKey, work: F) -> Result<T>
    where
        T: Clone + Send + Sync + 'static,
        F: FnOnce(CancellationToken) -> Fut + Send,
        Fut: Future<Output = Result<T>> + Send + 'static,
    {
        let (id, mut rx, start) = {
            let mut inner = self.lock();
            if let Some(slot) = inner.slots.get_mut(&key) {
                slot.waiters += 1;
                (slot.id, slot.tx.subscribe(), None)
            } else {
                inner.next_id = inner.next_id.wrapping_add(1);
                let id = inner.next_id;
                let (tx, rx) = watch::channel(None);
                let cancel = CancellationToken::new();
                inner.slots.insert(
                    key.clone(),
                    InFlightSlot {
                        id,
                        waiters: 1,
                        cancel: cancel.clone(),
                        tx,
                    },
                );
                (id, rx, Some(cancel))
            }
        };
        let _registration = Registration {
            owner: self,
            key: key.clone(),
            id,
        };
        if let Some(cancel) = start {
            let worker = Worker {
                owner: self.clone(),
                key,
                id,
            };
            let task = work(cancel.clone());
            tokio::spawn(async move {
                let result = tokio::select! {
                    biased;
                    () = cancel.cancelled() => Err(cancelled()),
                    result = task => result,
                };
                worker.finish(result.map(|value| Arc::new(value) as Arc<dyn Any + Send + Sync>));
            });
        }
        loop {
            if let Some(result) = rx.borrow_and_update().clone() {
                return result?.downcast_ref::<T>().cloned().ok_or_else(|| {
                    UbaaError::new(
                        ErrorCode::InternalError,
                        ErrorKind::Internal,
                        false,
                        "共享查询结果类型不一致",
                    )
                });
            }
            rx.changed().await.map_err(|_| cancelled())?;
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::task::Poll;
    use tokio::sync::Notify;

    struct NotifyOnDrop(Arc<Notify>);

    impl Drop for NotifyOnDrop {
        fn drop(&mut self) {
            self.0.notify_one();
        }
    }

    #[tokio::test]
    async fn 最后一个等待者取消后停止旧任务并允许重新查询() {
        let flights = QuerySingleflight::new();
        let key = SingleflightKey::new("ihome", "notices");
        let started = Arc::new(Notify::new());
        let stopped = Arc::new(Notify::new());
        let mut first = Box::pin(flights.run(key.clone(), |token| {
            let started = Arc::clone(&started);
            let stopped = Arc::clone(&stopped);
            async move {
                let _notify = NotifyOnDrop(stopped);
                started.notify_one();
                token.cancelled().await;
                Ok(1_u32)
            }
        }));
        tokio::select! {
            result = &mut first => panic!("任务过早结束：{result:?}"),
            () = started.notified() => (),
        }
        drop(first);
        tokio::time::timeout(std::time::Duration::from_secs(2), stopped.notified())
            .await
            .unwrap();
        assert_eq!(flights.run(key, |_| async { Ok(2_u32) }).await.unwrap(), 2);
    }

    #[tokio::test]
    async fn 首个等待者取消后其他等待者继续共享查询() {
        let flights = QuerySingleflight::new();
        let key = SingleflightKey::new("ihome", "notices");
        let started = Arc::new(Notify::new());
        let release = Arc::new(Notify::new());
        let mut first = Box::pin(flights.run(key.clone(), {
            let started = Arc::clone(&started);
            let release = Arc::clone(&release);
            move |_| async move {
                started.notify_one();
                release.notified().await;
                Ok(42_u32)
            }
        }));
        tokio::select! {
            result = &mut first => panic!("首个等待者过早结束：{result:?}"),
            () = started.notified() => (),
        }
        let mut second = Box::pin(flights.run::<u32, _, _>(key, |_| async {
            panic!("第二个等待者不应启动重复查询")
        }));
        std::future::poll_fn(|cx| {
            assert!(second.as_mut().poll(cx).is_pending());
            Poll::Ready(())
        })
        .await;
        drop(first);
        release.notify_one();
        assert_eq!(second.await.unwrap(), 42);
    }
}
