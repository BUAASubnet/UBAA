//! Rust 端自驱后台扫描器（SPOC / Judge / Evaluation / 20 周课表导入），
//! 内置 800ms 节流合并推送与已有缓存时的静默全量收集 + 原子替换。

pub(crate) mod evaluation;
pub(crate) mod judge;
pub(crate) mod schedule_import;
pub(crate) mod spoc;

use std::time::{Duration, Instant};

use crate::events::{CoreEvent, CoreEventBus};

/// 首次无缓存扫描时的中间批次推送节流窗口（800ms）。
pub(crate) const SCANNER_EMIT_THROTTLE: Duration = Duration::from_millis(800);

/// 控制自驱扫描器的事件推送节奏：
/// - 无本地缓存：首批立即发射，后续中间批次受 800ms 节流合并，完成时发射 `batch_final: true`；
/// - 已有本地缓存：全程静默收集，仅在扫描完成原子替换缓存后发射一次 `batch_final: true`。
pub(crate) struct BatchEmitter<'a> {
    events: &'a CoreEventBus,
    resource: &'static str,
    had_local_cache: bool,
    emitted_first: bool,
    last_emit: Option<Instant>,
}

impl<'a> BatchEmitter<'a> {
    #[must_use]
    pub(crate) fn new(
        events: &'a CoreEventBus,
        resource: &'static str,
        had_local_cache: bool,
    ) -> Self {
        Self {
            events,
            resource,
            had_local_cache,
            emitted_first: false,
            last_emit: None,
        }
    }

    #[must_use]
    pub(crate) fn should_emit_progress(&self, now: Instant) -> bool {
        if self.had_local_cache {
            return false;
        }
        !self.emitted_first
            || self
                .last_emit
                .is_some_and(|prev| now.saturating_duration_since(prev) >= SCANNER_EMIT_THROTTLE)
    }

    pub(crate) fn on_batch_progress(&mut self, now: Instant, mutation_seq: u64) -> bool {
        if self.had_local_cache {
            return false;
        }
        if !self.emitted_first {
            self.emitted_first = true;
            self.last_emit = Some(now);
            self.events.emit(CoreEvent::ResourceUpdated {
                resource: self.resource.to_owned(),
                mutation_seq,
                batch_final: false,
            });
            return true;
        }
        if self
            .last_emit
            .is_some_and(|prev| now.saturating_duration_since(prev) >= SCANNER_EMIT_THROTTLE)
        {
            self.last_emit = Some(now);
            self.events.emit(CoreEvent::ResourceUpdated {
                resource: self.resource.to_owned(),
                mutation_seq,
                batch_final: false,
            });
            return true;
        }
        false
    }

    pub(crate) fn finish(&mut self, mutation_seq: u64) {
        self.events.emit(CoreEvent::ResourceUpdated {
            resource: self.resource.to_owned(),
            mutation_seq,
            batch_final: true,
        });
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn batch_emitter_pushes_immediately_then_throttles_at_800ms_when_uncached() {
        let bus = CoreEventBus::new();
        let mut rx = bus.subscribe();
        let mut emitter = BatchEmitter::new(&bus, "spoc", false);
        let t0 = Instant::now();
        assert!(emitter.on_batch_progress(t0, 1));
        assert!(!emitter.on_batch_progress(t0 + Duration::from_millis(300), 1));
        assert!(emitter.on_batch_progress(t0 + Duration::from_millis(800), 1));
        emitter.finish(2);

        let e1 = rx.try_recv().unwrap();
        let e2 = rx.try_recv().unwrap();
        let e3 = rx.try_recv().unwrap();
        assert!(rx.try_recv().is_none());
        assert_eq!(
            e1,
            CoreEvent::ResourceUpdated {
                resource: "spoc".into(),
                mutation_seq: 1,
                batch_final: false
            }
        );
        assert_eq!(
            e2,
            CoreEvent::ResourceUpdated {
                resource: "spoc".into(),
                mutation_seq: 1,
                batch_final: false
            }
        );
        assert_eq!(
            e3,
            CoreEvent::ResourceUpdated {
                resource: "spoc".into(),
                mutation_seq: 2,
                batch_final: true
            }
        );
    }

    #[test]
    fn batch_emitter_collects_silently_when_cache_exists() {
        let bus = CoreEventBus::new();
        let mut rx = bus.subscribe();
        let mut emitter = BatchEmitter::new(&bus, "judge", true);
        let t0 = Instant::now();
        assert!(!emitter.on_batch_progress(t0, 1));
        assert!(!emitter.on_batch_progress(t0 + Duration::from_secs(2), 1));
        emitter.finish(2);

        let only = rx.try_recv().unwrap();
        assert!(rx.try_recv().is_none());
        assert_eq!(
            only,
            CoreEvent::ResourceUpdated {
                resource: "judge".into(),
                mutation_seq: 2,
                batch_final: true
            }
        );
    }
}
