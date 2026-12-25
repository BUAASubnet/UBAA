use super::{
    AgendaAction, AgendaChange, AgendaContent, AgendaItem, AgendaScope, CampusClient, ReadError,
    ReadResult, Span, stamp,
};
use crate::{
    backend::{TimelineQuery, TimelineRow},
    snapshot::{AgendaFact, display_span, review_agenda},
};

fn fact(row: &TimelineRow) -> Option<AgendaFact<'_>> {
    Some(AgendaFact {
        id: row.id.as_deref(),
        title: &row.title,
        start: row.start.as_deref().or(row.due.as_deref())?,
        end: row.end.as_deref(),
        all_day: row.all_day.unwrap_or(false),
        inactive: matches!(row.status.as_str(), "completed" | "hidden"),
    })
}
impl AgendaChange {
    fn spans(&self) -> Vec<Span> {
        if self.preview.is_empty()
            && let (Some(title), Some(start)) = (&self.title, &self.start)
        {
            return vec![Span {
                title: title.clone(),
                start: start.clone(),
                end: self.end.clone(),
            }];
        }
        self.preview.clone()
    }
    #[must_use]
    pub fn batch_conflicts(&self, other: &Self) -> Vec<String> {
        let own = self.spans();
        other
            .spans()
            .into_iter()
            .filter_map(|peer| {
                let end = peer.end?;
                own.iter()
                    .any(|row| {
                        row.end.as_ref().is_some_and(|to| {
                            crate::snapshot::overlaps((&row.start, to), (&peer.start, &end))
                        })
                    })
                    .then(|| {
                        format!(
                            "同批日程：{} {}",
                            peer.title,
                            display_span(&peer.start, Some(&end), other.all_day.unwrap_or(false))
                        )
                    })
            })
            .collect()
    }
    fn replaces(&self, row: &TimelineRow) -> bool {
        row.source == "agenda"
            && self.id.is_some()
            && row.id == self.id
            && match self.scope {
                None | Some(AgendaScope::All) => true,
                Some(AgendaScope::This) => row.occurrence_start == self.occurrence_start,
                Some(AgendaScope::ThisAndFuture) => row.occurrence_start >= self.occurrence_start,
            }
    }
}
fn bounds(targets: &[AgendaContent]) -> ReadResult<(chrono::NaiveDate, chrono::NaiveDate)> {
    let start_date = targets
        .iter()
        .filter_map(AgendaContent::anchor)
        .min()
        .ok_or(ReadError::Stale)?
        .datetime
        .date_naive();
    let end_date = targets
        .iter()
        .filter_map(|row| row.end.or(row.anchor()))
        .max()
        .ok_or(ReadError::Stale)?
        .datetime
        .date_naive();
    Ok((start_date, end_date))
}
fn preview_targets(
    change: &AgendaChange,
    previous: Option<&AgendaItem>,
    content: AgendaContent,
    anchor: ubaa_core::facade::AgendaTime,
    conflicts: &mut std::collections::BTreeSet<String>,
) -> ReadResult<Vec<AgendaContent>> {
    if change.rrule.is_none() || change.scope == Some(AgendaScope::This) {
        return Ok(vec![content]);
    }
    let series = if let Some(item) = previous {
        item.preview_edit(change.scope(), change.at()?, content, change.rrule.clone())
            .map_err(|_| ReadError::Stale)?
    } else {
        let mut item = AgendaItem::new(content, anchor);
        item.rrule.clone_from(&change.rrule);
        item
    };
    let to = anchor
        .datetime
        .date_naive()
        .checked_add_days(chrono::Days::new(183))
        .ok_or(ReadError::Stale)?;
    let (rows, incomplete) = series.preview_series(to).map_err(|_| ReadError::Stale)?;
    if incomplete {
        conflicts.insert("仅核对了半年内的发生项".to_owned());
    }
    Ok(rows.into_iter().map(|row| row.content).collect())
}

impl CampusClient {
    pub(super) async fn agenda_conflicts(
        &self,
        change: &mut AgendaChange,
        previous: Option<&AgendaItem>,
        content: AgendaContent,
    ) -> ReadResult<Vec<String>> {
        if !matches!(change.action, AgendaAction::Create | AgendaAction::Update) {
            return Ok(vec![]);
        }
        let anchor = content.anchor().ok_or(ReadError::Stale)?;
        let mut conflicts = std::collections::BTreeSet::new();
        let targets = preview_targets(change, previous, content, anchor, &mut conflicts)?;
        let (start_date, end_date) = bounds(&targets)?;
        let is_task = targets.iter().all(|row| row.end.is_none());
        let sources: Vec<String> = if is_task {
            vec!["agenda".into()]
        } else {
            ["agenda", "courses", "exams", "bookings", "boya"]
                .map(String::from)
                .into()
        };
        let timeline = self
            .timeline(TimelineQuery {
                start_date,
                end_date,
                sources,
                hidden_only: None,
            })
            .await?;
        if !is_task && (timeline.stale || !timeline.missing_sources.is_empty()) {
            conflicts.insert("部分学校日程未核实".into());
        }
        let rows: Vec<_> = timeline
            .items
            .iter()
            .filter(|row| !change.replaces(row))
            .filter_map(fact)
            .collect();
        let created: Vec<_> = change
            .created
            .0
            .iter()
            .map(|(id, row)| AgendaFact {
                id: Some(id),
                title: &row.title,
                start: &row.start,
                end: row.end.as_deref(),
                all_day: false,
                inactive: false,
            })
            .collect();
        change.preview.clear();
        let mut last = None;
        for target in targets {
            let start = target.anchor().ok_or(ReadError::Stale)?;
            if last.is_some_and(|end| end > start) {
                conflicts.insert(format!(
                    "系列内时段重叠：{}",
                    display_span(
                        &stamp(start),
                        target.end.map(stamp).as_deref(),
                        target.all_day
                    )
                ));
            }
            last = target.end;
            let review = review_agenda(
                AgendaFact {
                    id: None,
                    title: &target.title,
                    start: &stamp(start),
                    end: target.end.map(stamp).as_deref(),
                    all_day: target.all_day,
                    inactive: false,
                },
                &rows,
                &created,
            );
            change.preview.push(Span {
                title: target.title,
                start: stamp(start),
                end: target.end.map(stamp),
            });
            if change.action == AgendaAction::Create && !review.matches.is_empty() {
                return Err(ReadError::Stale);
            }
            conflicts.extend(review.conflicts);
        }
        Ok(conflicts.into_iter().collect())
    }
}
