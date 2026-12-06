//! 单向 `BridgeEvent` 事件泵与 L0b / 失效推送。

use std::sync::{
    Arc, Mutex,
    atomic::{AtomicBool, AtomicU32, Ordering},
};
use tokio::sync::{Notify, broadcast, oneshot};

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
    cancelled: Arc<AtomicBool>,
    notify: Arc<Notify>,
}

pub(crate) struct EventPumpState {
    next_generation: AtomicU32,
    active: Mutex<Option<EventPumpControl>>,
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
            active: Mutex::new(None),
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
        let mut guard = self
            .active
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        if let Some(previous) = guard.take() {
            previous.cancelled.store(true, Ordering::SeqCst);
            previous.notify.notify_waiters();
        }
    }

    pub(crate) async fn start<S: EventSink>(
        &self,
        client: &ubaa_core::facade::UbaaClient,
        sink: S,
    ) {
        let _generation = self.next_generation.fetch_add(1, Ordering::SeqCst);
        let cancelled = Arc::new(AtomicBool::new(false));
        let notify = Arc::new(Notify::new());
        let next = EventPumpControl {
            cancelled: Arc::clone(&cancelled),
            notify: Arc::clone(&notify),
        };
        {
            let mut guard = self
                .active
                .lock()
                .unwrap_or_else(std::sync::PoisonError::into_inner);
            if let Some(previous) = guard.replace(next) {
                previous.cancelled.store(true, Ordering::SeqCst);
                previous.notify.notify_waiters();
            }
        }
        let mut core_rx = client.subscribe_events();
        let mut local_rx = self.local_sender.subscribe();
        let active_tasks = Arc::clone(&self.active_tasks);
        active_tasks.fetch_add(1, Ordering::SeqCst);
        let (started_tx, started_rx) = oneshot::channel();
        tokio::spawn(async move {
            let _guard = TaskGuard { active_tasks };
            let _ = started_tx.send(());
            loop {
                if cancelled.load(Ordering::SeqCst) {
                    return;
                }
                tokio::select! {
                    biased;
                    () = notify.notified() => {
                        if cancelled.load(Ordering::SeqCst) {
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
