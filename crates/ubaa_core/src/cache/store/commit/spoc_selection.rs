//! 当前学期指针和候选学期在同一事务内发布。
use super::super::{CacheCompleteness, helpers::build_merged_record};
use super::{
    CacheError, CacheObservation, CachePayload, CacheQuery, CacheRecord, CacheResult, CacheScope,
    CacheWriteMode, ReadFence, check_watermarks, decrypt_and_validate_record, load_body,
    retention::Admission, write_record,
};

pub(super) struct Selection {
    key: String,
    selected_term_key: String,
    update: Option<CacheRecord>,
}

impl Selection {
    pub(super) fn prepare(
        storage: &Admission<'_>,
        fence: &ReadFence,
        candidate: &CacheRecord,
        complete: bool,
    ) -> CacheResult<Self> {
        let (query, payload) = match &candidate.scope.query {
            CacheQuery::SpocTerm { term } => (
                CacheQuery::SpocSelection,
                CachePayload::SpocSelection { term: term.clone() },
            ),
            CacheQuery::YgdkOverviewPeriod {
                week_start,
                classify_id,
                term_id,
            } => (
                CacheQuery::YgdkOverviewSelection {
                    week_start: week_start.clone(),
                },
                CachePayload::YgdkOverviewSelection {
                    classify_id: *classify_id,
                    term_id: *term_id,
                },
            ),
            _ => return Err(CacheError::InvalidInput),
        };
        let scope = CacheScope {
            route: candidate.scope.route,
            query,
        };
        let key = scope.query.key()?;
        check_watermarks(storage.db, &key, &scope.query, fence.started_seq)?;

        if !complete
            && scope.query == CacheQuery::SpocSelection
            && let Some(old_term_key) = complete_selected_term(storage, &scope, &key)?
        {
            return Ok(Self {
                key,
                selected_term_key: old_term_key,
                update: None,
            });
        }

        let selected_term_key = candidate.scope.query.key()?;
        let (record, _) = build_merged_record(
            &scope,
            payload,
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
            write_record(storage, &self.key, &record)?;
        }
        let has_pair = storage
            .db
            .query_row(
                "SELECT COUNT(*) = 2 FROM entries WHERE query_key IN (?1, ?2)",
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
    selection_key: &str,
) -> CacheResult<Option<String>> {
    let Some(body) = load_body(storage.db, selection_key)? else {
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
    let key = target.query.key()?;
    let Some(body) = load_body(storage.db, &key)? else {
        return Ok(None);
    };
    Ok(
        decrypt_and_validate_record(storage.crypto, &body, &key, &target)
            .ok()
            .filter(|record| record.completeness == CacheCompleteness::Complete)
            .map(|_| key),
    )
}
