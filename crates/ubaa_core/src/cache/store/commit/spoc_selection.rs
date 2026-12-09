//! 当前学期指针和候选学期在同一事务内发布。
use super::super::{CacheCompleteness, helpers::build_merged_record};
use super::{
    CacheError, CacheObservation, CachePayload, CacheQuery, CacheRecord, CacheResult, CacheScope,
    CacheWriteMode, ReadFence, check_watermarks, decrypt_and_validate_record, load_body_for,
    retention::Admission, shared_read, write_record,
};

pub(super) struct Selection {
    key: Vec<u8>,
    selected_term_key: Vec<u8>,
    update: Option<CacheRecord>,
}

impl Selection {
    pub(super) fn prepare(
        storage: &Admission<'_>,
        fence: &ReadFence,
        candidate: &CacheRecord,
        complete: bool,
    ) -> CacheResult<Self> {
        let CacheQuery::SpocTerm { term } = &candidate.scope.query else {
            return Err(CacheError::InvalidInput);
        };
        let query = CacheQuery::SpocSelection;
        let scope = CacheScope {
            route: candidate.scope.route,
            query,
        };
        let key = storage.crypto.index(&(storage.account, &scope.query))?;
        check_watermarks(
            storage.db,
            storage.crypto,
            storage.account,
            &key,
            &scope.query,
            fence.started_seq,
        )?;

        if !complete && let Some(old_term_key) = complete_selected_term(storage, &scope, &key)? {
            return Ok(Self {
                key,
                selected_term_key: old_term_key,
                update: None,
            });
        }

        let selected_term_key = storage
            .crypto
            .index(&(storage.account, &candidate.scope.query))?;
        let (record, _) = build_merged_record(
            &scope,
            CachePayload::SpocSelection { term: term.clone() },
            CacheObservation {
                source_at: candidate.fetched_at,
                attempted_at: candidate.last_attempt_at,
            },
            if complete {
                CacheWriteMode::ReplaceComplete
            } else {
                CacheWriteMode::StagePartial
            },
            None,
            candidate.revision,
        );
        Ok(Self {
            key,
            selected_term_key,
            update: Some(record),
        })
    }

    pub(super) fn finish(self, storage: &Admission<'_>) -> CacheResult<()> {
        if let Some(record) = self.update {
            write_record(
                storage,
                &self.key,
                &record,
                shared_read::ReadStamp::default(),
            )?;
        }
        let has_pair = storage
            .db
            .query_row(
                "SELECT COUNT(*) = 2 FROM entries WHERE key IN (?1, ?2)",
                [&self.key, &self.selected_term_key],
                |row| row.get::<_, bool>(0),
            )
            .map_err(CacheError::from)?;
        if !has_pair {
            return Err(CacheError::Capacity);
        }
        Ok(())
    }
}

fn complete_selected_term(
    storage: &Admission<'_>,
    scope: &CacheScope,
    selection_key: &[u8],
) -> CacheResult<Option<Vec<u8>>> {
    let Some(body) = load_body_for(storage.db, selection_key, false)? else {
        return Ok(None);
    };
    let Ok(index) = decrypt_and_validate_record(storage.crypto, &body, selection_key, scope) else {
        return Ok(None);
    };
    let CachePayload::SpocSelection { term } = index.payload else {
        return Ok(None);
    };
    let target = CacheScope {
        route: scope.route,
        query: CacheQuery::SpocTerm { term },
    };
    let key = storage.crypto.index(&(storage.account, &target.query))?;
    let Some(body) = load_body_for(storage.db, &key, false)? else {
        return Ok(None);
    };
    Ok(
        decrypt_and_validate_record(storage.crypto, &body, &key, &target)
            .ok()
            .filter(|record| record.completeness == CacheCompleteness::Complete)
            .map(|_| key),
    )
}
