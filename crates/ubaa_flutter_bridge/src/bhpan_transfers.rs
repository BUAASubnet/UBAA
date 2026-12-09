//! 活跃云盘传输控制柄的 RAII 注销守卫，确保早退、取消或失败后立即释放登记项。

use std::sync::{
    Arc, Mutex,
    atomic::{AtomicBool, AtomicU64, Ordering},
};

use ubaa_core::facade as c;

static NEXT_BHPAN_TRANSFER_ID: AtomicU64 = AtomicU64::new(1);

pub(crate) type BhpanTransferRegistry = Arc<Mutex<Vec<(u64, c::bhpan::BhpanTransfer)>>>;

#[must_use]
pub(crate) struct BhpanTransferRegistration {
    transfers: BhpanTransferRegistry,
    id: u64,
}

impl BhpanTransferRegistration {
    pub(crate) fn register(
        transfers: &BhpanTransferRegistry,
        is_disposed: &AtomicBool,
        control: c::bhpan::BhpanTransfer,
    ) -> Option<Self> {
        let mut controls = transfers
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        if is_disposed.load(Ordering::Acquire) {
            return None;
        }
        controls.retain(|(_, item)| {
            !matches!(
                item.progress().phase,
                c::BhpanTransferPhase::Completed
                    | c::BhpanTransferPhase::Cancelled
                    | c::BhpanTransferPhase::Failed
                    | c::BhpanTransferPhase::OutcomeUnknown
                    | c::BhpanTransferPhase::Blocked
            )
        });
        let id = NEXT_BHPAN_TRANSFER_ID.fetch_add(1, Ordering::Relaxed);
        controls.push((id, control));
        Some(Self {
            transfers: Arc::clone(transfers),
            id,
        })
    }
}

impl Drop for BhpanTransferRegistration {
    fn drop(&mut self) {
        let mut controls = self
            .transfers
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        controls.retain(|(id, _)| *id != self.id);
    }
}
