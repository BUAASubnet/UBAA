//! 读取组与扫码共享屏障，认证和其他写入独占屏障。
use super::client::{BridgeError, disposed_error};
use std::ops::{Deref, DerefMut};
use tokio::sync::{
    Mutex, MutexGuard, RwLock, RwLockReadGuard, RwLockWriteGuard, Semaphore, SemaphorePermit,
    TryLockError,
};
use ubaa_core::facade::UbaaClient;

#[derive(Clone, Copy)]
pub(crate) enum ReadGroup {
    Academic,
    Signin,
    Spoc,
    Judge,
    Ygdk,
    Bykc,
    Cgyy,
    Profile,
    Exam,
    Ihome,
    Campus,
    Finance,
    HealthCloud,
    LibBook,
    Evaluation,
}

#[derive(Clone, Copy)]
pub(crate) enum PrimaryLane {
    Bhpan,
    CloudPrint,
    AgendaSync,
}

pub(crate) struct ClientPool {
    primary: RwLock<Option<UbaaClient>>,
    groups: [ReadSlot; 15],
    lanes: [ReadSlot; 3],
    barrier: RwLock<()>,
    permits: Semaphore,
}

struct ReadSlot {
    permit: Semaphore,
    client: Mutex<Option<UbaaClient>>,
}

enum GuardKind<'a> {
    Primary(RwLockWriteGuard<'a, Option<UbaaClient>>),
    Worker(MutexGuard<'a, Option<UbaaClient>>),
}

pub(crate) struct ClientGuard<'a> {
    client: GuardKind<'a>,
    _read: Option<RwLockReadGuard<'a, ()>>,
    _write: Option<RwLockWriteGuard<'a, ()>>,
    _permit: Option<SemaphorePermit<'a>>,
    _group: Option<SemaphorePermit<'a>>,
}

pub(crate) struct ClientReadGuard<'a> {
    client: RwLockReadGuard<'a, Option<UbaaClient>>,
    _read: RwLockReadGuard<'a, ()>,
}

impl Deref for ClientReadGuard<'_> {
    type Target = Option<UbaaClient>;
    fn deref(&self) -> &Self::Target {
        &self.client
    }
}

impl Deref for ClientGuard<'_> {
    type Target = Option<UbaaClient>;
    fn deref(&self) -> &Self::Target {
        match &self.client {
            GuardKind::Primary(guard) => guard,
            GuardKind::Worker(guard) => guard,
        }
    }
}
impl DerefMut for ClientGuard<'_> {
    fn deref_mut(&mut self) -> &mut Self::Target {
        match &mut self.client {
            GuardKind::Primary(guard) => guard,
            GuardKind::Worker(guard) => guard,
        }
    }
}

impl ClientPool {
    pub(crate) fn new(client: UbaaClient) -> Self {
        Self {
            primary: RwLock::new(Some(client)),
            groups: std::array::from_fn(|_| ReadSlot {
                permit: Semaphore::new(1),
                client: Mutex::new(None),
            }),
            lanes: std::array::from_fn(|_| ReadSlot {
                permit: Semaphore::new(1),
                client: Mutex::new(None),
            }),
            barrier: RwLock::new(()),
            permits: Semaphore::new(8),
        }
    }

    pub(crate) async fn lock(&self) -> ClientGuard<'_> {
        let barrier = self.barrier.write().await;
        ClientGuard {
            client: GuardKind::Primary(self.primary.write().await),
            _read: None,
            _write: Some(barrier),
            _permit: None,
            _group: None,
        }
    }

    pub(crate) async fn read_primary(&self) -> ClientReadGuard<'_> {
        let barrier = self.barrier.read().await;
        ClientReadGuard {
            client: self.primary.read().await,
            _read: barrier,
        }
    }

    pub(crate) async fn lock_primary_shared(&self) -> ClientGuard<'_> {
        let barrier = self.barrier.read().await;
        ClientGuard {
            client: GuardKind::Primary(self.primary.write().await),
            _read: Some(barrier),
            _write: None,
            _permit: None,
            _group: None,
        }
    }

    pub(crate) fn try_lock(&self) -> Result<ClientGuard<'_>, TryLockError> {
        let barrier = self.barrier.try_write()?;
        Ok(ClientGuard {
            client: GuardKind::Primary(self.primary.try_write()?),
            _read: None,
            _write: Some(barrier),
            _permit: None,
            _group: None,
        })
    }

    pub(crate) async fn read(
        &self,
        group: Option<ReadGroup>,
    ) -> Result<ClientGuard<'_>, BridgeError> {
        let Some(group) = group else {
            return Ok(self.lock().await);
        };
        // 同组排队时不持共享许可，避免一串尚未开始的读取挡住写方。
        let slot = &self.groups[group as usize];
        let group_permit = slot.permit.acquire().await.map_err(|_| disposed_error())?;
        let permit = self.permits.acquire().await.map_err(|_| disposed_error())?;
        let barrier = self.barrier.read().await;
        let mut client = slot.client.lock().await;
        let mut primary = self.primary.write().await;
        let parent = primary.as_mut().ok_or_else(|| disposed_error())?;
        let current = match client.as_mut() {
            Some(worker) => worker
                .synchronize_parallel_readonly(parent)
                .map_err(|error| BridgeError::from_core(error, None))?,
            None => false,
        };
        if !current {
            *client = Some(
                parent
                    .fork_parallel_readonly()
                    .map_err(|error| BridgeError::from_core(error, None))?,
            );
        }
        drop(primary);
        Ok(ClientGuard {
            client: GuardKind::Worker(client),
            _read: Some(barrier),
            _write: None,
            _permit: Some(permit),
            _group: Some(group_permit),
        })
    }

    pub(crate) async fn lane(
        &self,
        lane: PrimaryLane,
    ) -> Result<ClientGuard<'_>, BridgeError> {
        let slot = &self.lanes[lane as usize];
        let group_permit = slot.permit.acquire().await.map_err(|_| disposed_error())?;
        let barrier = self.barrier.read().await;
        let mut client = slot.client.lock().await;
        let mut primary = self.primary.write().await;
        let parent = primary.as_mut().ok_or_else(|| disposed_error())?;
        let current = match client.as_mut() {
            Some(worker) => worker
                .synchronize_primary_lane(parent)
                .map_err(|error| BridgeError::from_core(error, None))?,
            None => false,
        };
        if !current {
            *client = Some(
                parent
                    .fork_primary_lane()
                    .map_err(|error| BridgeError::from_core(error, None))?,
            );
        }
        drop(primary);
        Ok(ClientGuard {
            client: GuardKind::Worker(client),
            _read: Some(barrier),
            _write: None,
            _permit: None,
            _group: Some(group_permit),
        })
    }

    /// 调用方已经持有独占 guard；等待许可的读取尚未占用 worker 锁。
    pub(crate) async fn clear_readers(&self) {
        for slot in &self.groups {
            *slot.client.lock().await = None;
        }
        for slot in &self.lanes {
            *slot.client.lock().await = None;
        }
    }
}

#[cfg(test)]
#[path = "read_pool_tests.rs"]
mod tests;
