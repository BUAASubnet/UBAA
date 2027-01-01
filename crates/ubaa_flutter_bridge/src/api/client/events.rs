//! 单向 `BridgeEvent` 事件泵与 L0b / 失效推送。

use std::sync::{
    Arc,
    atomic::{AtomicBool, AtomicU32, Ordering},
};
use tokio::sync::{Mutex, broadcast, watch};
use tokio::task::JoinHandle;

use super::BridgeEvent;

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

pub(crate) struct EventPumpState<E = BridgeEvent> {
    next_generation: AtomicU32,
    disposed: AtomicBool,
    active: Mutex<Option<EventPumpControl>>,
    active_tasks: Arc<AtomicU32>,
    local_sender: broadcast::Sender<E>,
}

struct TaskGuard {
    active_tasks: Arc<AtomicU32>,
}

impl Drop for TaskGuard {
    fn drop(&mut self) {
        self.active_tasks.fetch_sub(1, Ordering::SeqCst);
    }
}

impl<E: Clone> Default for EventPumpState<E> {
    fn default() -> Self {
        let (local_sender, _) = broadcast::channel(64);
        Self {
            next_generation: AtomicU32::new(1),
            disposed: AtomicBool::new(false),
            active: Mutex::new(None),
            active_tasks: Arc::new(AtomicU32::new(0)),
            local_sender,
        }
    }
}

impl<E: Clone + Send + 'static> EventPumpState<E> {
    pub(crate) fn emit_local(&self, event: E) {
        let _ = self.local_sender.send(event);
    }

    #[cfg(test)]
    pub(crate) fn active_task_count(&self) -> u32 {
        self.active_tasks.load(Ordering::SeqCst)
    }

    pub(crate) async fn stop_and_wait(&self) {
        self.disposed.store(true, Ordering::SeqCst);
        let mut active = self.active.lock().await;
        stop_active(&mut active).await;
    }

    pub(crate) async fn start_with<F: Future<Output = ()> + Send + 'static>(
        &self,
        pump: impl FnOnce(watch::Receiver<bool>, broadcast::Receiver<E>) -> F,
    ) {
        let generation = self.next_generation.fetch_add(1, Ordering::SeqCst);
        let mut active = self.active.lock().await;
        if self.start_is_stale(generation) {
            return;
        }
        stop_active(&mut active).await;
        if self.start_is_stale(generation) {
            return;
        }

        let (cancel_tx, cancel_rx) = watch::channel(false);
        let local_rx = self.local_sender.subscribe();
        let future = pump(cancel_rx, local_rx);
        let active_tasks = Arc::clone(&self.active_tasks);
        active_tasks.fetch_add(1, Ordering::SeqCst);
        let guard = TaskGuard { active_tasks };
        let handle = tokio::spawn(async move {
            let _guard = guard;
            future.await;
        });
        *active = Some(EventPumpControl { cancel_tx, handle });
    }

    fn start_is_stale(&self, generation: u32) -> bool {
        self.disposed.load(Ordering::SeqCst)
            || self.next_generation.load(Ordering::SeqCst) != generation.wrapping_add(1)
    }
}

impl EventPumpState {
    pub(crate) async fn start<S: EventSink>(
        &self,
        client: &Arc<ubaa_core::facade::UbaaClient>,
        sink: S,
    ) {
        self.start_with(|cancel, local| {
            client.enable_interactive_l0b();
            pump_events(
                Arc::downgrade(client),
                sink,
                cancel,
                client.subscribe_events(),
                local,
            )
        })
        .await;
    }
}

async fn stop_active(active: &mut Option<EventPumpControl>) {
    if let Some(previous) = active {
        let _ = previous.cancel_tx.send(true);
        let _ = (&mut previous.handle).await;
        *active = None;
    }
}

#[derive(Default)]
struct AuthReplay {
    last_request: u64,
    cooldown: Option<String>,
}

impl AuthReplay {
    fn request(
        &mut self,
        sink: &impl EventSink,
        core: &ubaa_core::facade::UbaaClient,
        request_id: u64,
    ) -> bool {
        if request_id <= self.last_request {
            return true;
        }
        self.last_request = request_id;
        if !core.permit_l0b_credential(request_id) {
            return true;
        }
        self.cooldown = None;
        sink.send(BridgeEvent::request_l0b_credential(request_id.to_string()))
    }

    fn sync(&mut self, sink: &impl EventSink, core: &ubaa_core::facade::UbaaClient) -> bool {
        for request_id in core.pending_l0b_requests() {
            if !self.request(sink, core, request_id) {
                return false;
            }
        }
        self.update_cooldown(sink, core.l0_cooldown_reason())
    }

    fn update_cooldown(&mut self, sink: &impl EventSink, reason: Option<String>) -> bool {
        if self.cooldown == reason {
            return true;
        }
        self.cooldown.clone_from(&reason);
        reason.is_none_or(|reason| sink.send(BridgeEvent::auth_needs_interaction(Some(reason))))
    }
}

async fn pump_events(
    client: std::sync::Weak<ubaa_core::facade::UbaaClient>,
    sink: impl EventSink,
    mut cancel_rx: watch::Receiver<bool>,
    mut core_rx: ubaa_core::facade::CoreEventReceiver,
    mut local_rx: broadcast::Receiver<BridgeEvent>,
) {
    use ubaa_core::facade::CoreEvent;
    let mut replay = AuthReplay::default();
    let Some(core) = client.upgrade() else { return };
    if *cancel_rx.borrow() || !replay.sync(&sink, &core) {
        return;
    }
    drop(core);
    loop {
        tokio::select! {
            biased;
            _ = cancel_rx.changed() => return,
            event = core_rx.recv_result() => {
                let delivered = match event {
                    Ok(CoreEvent::RequestL0bCredential { request_id }) => {
                        client.upgrade().is_some_and(|core| replay.request(&sink, &core, request_id))
                    }
                    Ok(CoreEvent::AuthNeedsInteraction { reason }) => {
                        replay.cooldown = Some(reason.clone());
                        sink.send(BridgeEvent::auth_needs_interaction(Some(reason)))
                    }
                    Ok(event) => {
                        if matches!(event, CoreEvent::SessionChanged { authenticated: true, .. }) {
                            replay.cooldown = None;
                        }
                        sink.send(map_core_event(event))
                    }
                    Err(broadcast::error::RecvError::Lagged(_)) => {
                        client.upgrade().is_some_and(|core| replay.sync(&sink, &core))
                    }
                    Err(broadcast::error::RecvError::Closed) => return,
                };
                if !delivered {
                    return;
                }
            }
            event = local_rx.recv() => {
                match event {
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
}

fn map_core_event(event: ubaa_core::facade::CoreEvent) -> BridgeEvent {
    match event {
        ubaa_core::facade::CoreEvent::RequestL0bCredential { request_id } => {
            BridgeEvent::request_l0b_credential(request_id.to_string())
        }
        ubaa_core::facade::CoreEvent::AuthNeedsInteraction { reason } => {
            BridgeEvent::auth_needs_interaction((!reason.is_empty()).then_some(reason))
        }
        ubaa_core::facade::CoreEvent::ResourceNeedsRefresh {
            resource,
            mutation_seq,
        } => BridgeEvent {
            kind: super::BridgeEventKind::ResourceNeedsRefresh,
            resource: Some(resource),
            scope_key: None,
            mutation_seq: mutation_seq.map(|seq| i64::try_from(seq).unwrap_or(i64::MAX)),
            batch_final: None,
            request_id: None,
            reason: None,
            route: None,
            authenticated: None,
            schedule_import: None,
            evaluation_submit: None,
        },
        ubaa_core::facade::CoreEvent::ResourceUpdated {
            scope_key,
            resource,
            mutation_seq,
            batch_final,
        } => BridgeEvent::resource_updated(resource, scope_key, mutation_seq, batch_final),
        ubaa_core::facade::CoreEvent::ScheduleImportProgress {
            term,
            completed_weeks,
            total_weeks,
        } => BridgeEvent {
            kind: super::BridgeEventKind::ScheduleImportProgress,
            resource: Some("schedule_import".into()),
            scope_key: Some(term.clone()),
            mutation_seq: None,
            batch_final: None,
            request_id: None,
            reason: None,
            route: None,
            authenticated: None,
            schedule_import: Some(super::BridgeScheduleImportProgress {
                term,
                completed_weeks: u32::try_from(completed_weeks).unwrap_or(u32::MAX),
                total_weeks: u32::try_from(total_weeks).unwrap_or(u32::MAX),
            }),
            evaluation_submit: None,
        },
        ubaa_core::facade::CoreEvent::EvaluationSubmitProgress {
            completed,
            total,
            current_course,
        } => BridgeEvent {
            kind: super::BridgeEventKind::EvaluationSubmitProgress,
            resource: Some("evaluation".into()),
            scope_key: None,
            mutation_seq: None,
            batch_final: None,
            request_id: None,
            reason: None,
            route: None,
            authenticated: None,
            schedule_import: None,
            evaluation_submit: Some(super::BridgeEvaluationSubmitProgress {
                completed: u32::try_from(completed).unwrap_or(u32::MAX),
                total: u32::try_from(total).unwrap_or(u32::MAX),
                current_course,
            }),
        },
        ubaa_core::facade::CoreEvent::SessionChanged {
            route,
            authenticated,
        } => BridgeEvent::session_changed(route, authenticated),
    }
}
