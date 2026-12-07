//! 单向 `BridgeEvent` 事件泵与 L0b / 失效推送。

use std::sync::{
    Arc, Mutex,
    atomic::{AtomicBool, AtomicU32, Ordering},
};
use tokio::sync::{broadcast, oneshot, watch};
use tokio::task::JoinHandle;

use super::{BridgeConnectionMode, BridgeEvent};

pub(crate) trait EventSink: Send + Sync + 'static {
    fn send(&self, event: BridgeEvent) -> bool;
}

impl EventSink for crate::frb_generated::StreamSink<BridgeEvent> {
    fn send(&self, event: BridgeEvent) -> bool {
        self.add(event).is_ok()
    }
}

struct EventPumpControl {
    cancel_tx: watch::Sender<bool>,
    handle: JoinHandle<()>,
}

pub(crate) struct EventPumpState {
    next_generation: AtomicU32,
    disposed: AtomicBool,
    active: Mutex<Option<EventPumpControl>>,
    stopping: Mutex<Vec<JoinHandle<()>>>,
    active_tasks: Arc<AtomicU32>,
    local_sender: broadcast::Sender<BridgeEvent>,
}

struct TaskGuard {
    active_tasks: Arc<AtomicU32>,
}

impl Drop for TaskGuard {
    fn drop(&mut self) {
        self.active_tasks.fetch_sub(1, Ordering::SeqCst);
    }
}

impl Default for EventPumpState {
    fn default() -> Self {
        let (local_sender, _) = broadcast::channel(64);
        Self {
            next_generation: AtomicU32::new(1),
            disposed: AtomicBool::new(false),
            active: Mutex::new(None),
            stopping: Mutex::new(Vec::new()),
            active_tasks: Arc::new(AtomicU32::new(0)),
            local_sender,
        }
    }
}

impl EventPumpState {
    pub(crate) fn emit_local(&self, event: BridgeEvent) {
        let _ = self.local_sender.send(event);
    }

    #[cfg(test)]
    pub(crate) fn active_task_count(&self) -> u32 {
        self.active_tasks.load(Ordering::SeqCst)
    }

    pub(crate) fn stop(&self) {
        let previous = self
            .active
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
            .take();
        if let Some(previous) = previous {
            let _ = previous.cancel_tx.send(true);
            let mut stopping = self
                .stopping
                .lock()
                .unwrap_or_else(std::sync::PoisonError::into_inner);
            stopping.retain(|handle| !handle.is_finished());
            stopping.push(previous.handle);
        }
    }

    pub(crate) async fn stop_and_wait(&self) {
        self.disposed.store(true, Ordering::SeqCst);
        self.stop();
        let handles = {
            let mut stopping = self
                .stopping
                .lock()
                .unwrap_or_else(std::sync::PoisonError::into_inner);
            std::mem::take(&mut *stopping)
        };
        for handle in handles {
            let _ = handle.await;
        }
    }

    pub(crate) async fn start<S: EventSink>(
        &self,
        client: &ubaa_core::facade::UbaaClient,
        sink: S,
    ) {
        if self.disposed.load(Ordering::SeqCst) {
            return;
        }
        let _generation = self.next_generation.fetch_add(1, Ordering::SeqCst);
        let (cancel_tx, mut cancel_rx) = watch::channel(false);
        let mut core_rx = client.subscribe_events();
        let pending_l0b = client.pending_l0b_requests();
        let cooldown_reason = client.l0_cooldown_reason();
        let mut local_rx = self.local_sender.subscribe();
        let active_tasks = Arc::clone(&self.active_tasks);
        active_tasks.fetch_add(1, Ordering::SeqCst);
        let (started_tx, started_rx) = oneshot::channel();
        let handle = tokio::spawn(async move {
            let _guard = TaskGuard { active_tasks };
            let _ = started_tx.send(());
            for request_id in pending_l0b {
                if !sink.send(BridgeEvent::request_l0b_credential(request_id.to_string())) {
                    return;
                }
            }
            if let Some(reason) = cooldown_reason
                && !sink.send(BridgeEvent::auth_needs_interaction(Some(reason)))
            {
                return;
            }
            loop {
                if *cancel_rx.borrow_and_update() {
                    return;
                }
                tokio::select! {
                    biased;
                    changed = cancel_rx.changed() => {
                        if changed.is_err() || *cancel_rx.borrow() {
                            return;
                        }
                    }
                    core_event = core_rx.recv() => {
                        let Some(event) = core_event else {
                            return;
                        };
                        if !sink.send(map_core_event(event)) {
                            return;
                        }
                    }
                    local_event = local_rx.recv() => {
                        match local_event {
                            Ok(event) => {
                                if !sink.send(event) {
                                    return;
                                }
                            }
                            Err(broadcast::error::RecvError::Lagged(_)) => {}
                            Err(broadcast::error::RecvError::Closed) => return,
                        }
                    }
                }
            }
        });
        let _ = started_rx.await;

        let next = EventPumpControl { cancel_tx, handle };
        let previous = {
            let mut active = self
                .active
                .lock()
                .unwrap_or_else(std::sync::PoisonError::into_inner);
            if self.disposed.load(Ordering::SeqCst) {
                let _ = next.cancel_tx.send(true);
                drop(active);
                let _ = next.handle.await;
                return;
            }
            active.replace(next)
        };
        if let Some(previous) = previous {
            let _ = previous.cancel_tx.send(true);
            let _ = previous.handle.await;
        }
    }
}

fn map_core_event(event: ubaa_core::facade::CoreEvent) -> BridgeEvent {
    match event {
        ubaa_core::facade::CoreEvent::RequestL0bCredential { request_id } => {
            BridgeEvent::request_l0b_credential(request_id.to_string())
        }
        ubaa_core::facade::CoreEvent::AuthNeedsInteraction { reason } => {
            BridgeEvent::auth_needs_interaction((!reason.is_empty()).then_some(reason))
        }
        ubaa_core::facade::CoreEvent::ResourceUpdated {
            scope_key: _,
            resource,
            mutation_seq,
            batch_final,
        } => BridgeEvent::resource_updated(resource, mutation_seq, batch_final),
        ubaa_core::facade::CoreEvent::SessionChanged {
            route,
            authenticated,
        } => BridgeEvent::session_changed(route.map(BridgeConnectionMode::from), authenticated),
    }
}
