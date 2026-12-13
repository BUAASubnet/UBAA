//! 先核实各自的学期或分页，再按原范围读取。考试学期不借用课表选择。
use super::{
    Coverage, Reader, Source, TaskError,
    cache::{Range, Snapshot},
};
use crate::campus::week_for_day;
use chrono::NaiveDate;
use ubaa_core::facade::{AcademicQuery, CachePayload, CacheRecord, CampusArea, Week};

pub(super) struct Exams {
    pub snapshot: Snapshot,
    pub term: Option<String>,
    pub record: Option<CacheRecord>,
}

pub(super) struct Schedule {
    pub snapshot: Snapshot,
    pub term: String,
    pub weeks: Vec<Week>,
}

impl Reader<'_> {
    async fn selected_term(
        &self,
        snapshot: &mut Snapshot,
        query: AcademicQuery,
    ) -> Result<Option<String>, TaskError> {
        let Some(record) = self.load(snapshot, Range::Academic(query)).await? else {
            return Ok(None);
        };
        if let CachePayload::Terms(terms) = record.payload {
            let mut selected = terms.into_iter().filter(|term| term.selected);
            if let Some(term) = selected.next()
                && !term.item_code.trim().is_empty()
                && selected.next().is_none()
            {
                return Ok(Some(term.item_code));
            }
        }
        snapshot.evidence.degrade(Coverage::Partial);
        Ok(None)
    }

    pub async fn exams(&self) -> Result<Exams, TaskError> {
        let mut snapshot = Snapshot::new(Source::Exam, self.context.ttl_seconds.exam);
        let term = self
            .selected_term(&mut snapshot, AcademicQuery::ExamTerms)
            .await?;
        let record = if let Some(code) = &term {
            self.load(
                &mut snapshot,
                Range::Academic(AcademicQuery::Exams { term: code.clone() }),
            )
            .await?
        } else {
            None
        };
        if let Some(CacheRecord {
            payload: CachePayload::Exams(exams),
            ..
        }) = &record
            && !exams.not_arranged.is_empty()
        {
            snapshot.evidence.degrade(Coverage::Partial);
        }
        Ok(Exams {
            snapshot,
            term,
            record,
        })
    }

    pub async fn schedule(&self, date: NaiveDate) -> Result<Schedule, TaskError> {
        let mut snapshot = Snapshot::new(Source::Schedule, self.context.ttl_seconds.schedule);
        let term = if self.context.term.trim().is_empty() {
            self.selected_term(&mut snapshot, AcademicQuery::Terms)
                .await?
                .unwrap_or_default()
        } else {
            self.context.term.clone()
        };
        let mut weeks = Vec::new();
        if !term.is_empty() {
            let query = AcademicQuery::Weeks { term: term.clone() };
            if let Some(CacheRecord {
                payload: CachePayload::Weeks(values),
                ..
            }) = self.load(&mut snapshot, Range::Academic(query)).await?
            {
                weeks = values;
                if let Some(week) = week_for_day(&term, &weeks, date) {
                    let query = AcademicQuery::Week {
                        term: term.clone(),
                        week: week.serial_number,
                    };
                    self.load(&mut snapshot, Range::Academic(query)).await?;
                } else {
                    snapshot.evidence.degrade(Coverage::Partial);
                }
            }
        }
        Ok(Schedule {
            snapshot,
            term,
            weeks,
        })
    }

    pub async fn orders(&self) -> Result<Option<Snapshot>, TaskError> {
        if self.context.account_scope.effective_campus() != CampusArea::Beijing {
            return Ok(None);
        }
        let mut snapshot = Snapshot::new(Source::Cgyy, self.context.ttl_seconds.schedule);
        let mut expected = None;
        let mut count = 0;
        for page in 0..1000 {
            let Some(CacheRecord {
                payload: CachePayload::CgyyOrders(data),
                ..
            }) = self.load(&mut snapshot, Range::Orders(page)).await?
            else {
                break;
            };
            let totals = (data.total_pages, data.total_elements);
            if data.number != page
                || data.size != 20
                || !(0..=1000).contains(&data.total_pages)
                || *expected.get_or_insert(totals) != totals
            {
                snapshot.evidence.degrade(Coverage::Partial);
                // 页数超限时，Core 会拒绝整次日程读取。跳过该来源，保留其他已知占用。
                snapshot.observations.clear();
                break;
            }
            count += data.content.len();
            if page + 1 >= data.total_pages {
                if usize::try_from(data.total_elements) != Ok(count) {
                    snapshot.evidence.degrade(Coverage::Partial);
                }
                break;
            }
        }
        Ok(Some(snapshot))
    }
}
