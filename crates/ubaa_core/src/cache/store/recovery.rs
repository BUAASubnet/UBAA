//! SPOC 选择和希冀摘要同查询竞争的完整结果复用与原子重读。
use super::{
    CacheCompleteness, CacheError, CacheReadTicket, CacheRecord, CacheResult, OfflineRepository,
    TransactionBehavior, allocate_read, load_body, load_current_control, require_active,
};
use crate::cache::CacheQuery;

impl OfflineRepository {
    /// 核对同查询较新提交后，复用完整提交或原子分配一次重读票据。
    pub(crate) fn recover_readonly_scan(
        &mut self,
        ticket: &CacheReadTicket,
        reuse_complete: bool,
    ) -> CacheResult<(CacheReadTicket, Option<CacheRecord>)> {
        let key = self.crypto.index(&(&self.account, &ticket.scope.query))?;
        let tx = self
            .db
            .transaction_with_behavior(TransactionBehavior::Immediate)
            .map_err(CacheError::from)?;
        let mut control = load_current_control(&tx, &self.crypto, &self.account, self.generation)?;
        require_active(&control)?;
        if ticket.account != self.account
            || ticket.database_id != control.database_id
            || ticket.epoch != control.epoch
            || !matches!(
                ticket.scope.query,
                CacheQuery::SpocSelection | CacheQuery::JudgeSummaries { .. }
            )
        {
            return Err(CacheError::Superseded);
        }
        let record = load_body(&tx, &key)?
            .map(|body| self.crypto.open::<CacheRecord>(&body, &key))
            .transpose()?;
        if record.as_ref().is_some_and(|record| {
            record.scope.query != ticket.scope.query || !record.payload.matches(&ticket.scope.query)
        }) {
            return Err(CacheError::Corrupt);
        }
        let newer_record = record.filter(|record| record.revision > ticket.revision);
        let reusable = newer_record.filter(|record| {
            reuse_complete
                && record.completeness == CacheCompleteness::Complete
                && record.last_attempt_succeeded
        });
        let mut next_ticket = if reusable.is_some() {
            ticket.clone()
        } else {
            allocate_read(
                &tx,
                &self.crypto,
                &self.account,
                &mut control,
                &key,
                ticket.scope.clone(),
                None,
            )?
        };
        tx.commit().map_err(CacheError::from)?;
        if reusable.is_none() {
            self.shared_reads.register(key, &mut next_ticket);
        }
        Ok((next_ticket, reusable))
    }
}
