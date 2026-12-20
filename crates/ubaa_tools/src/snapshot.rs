use crate::campus::overlaps;
use chrono::{NaiveDateTime, TimeDelta};
use ubaa_core::facade::CgyyOrderState;

#[derive(Clone, Copy)]
pub struct BoyaCandidate<'row> {
    pub id: &'row str,
    pub available: bool,
    pub selectable: bool,
    pub enrolled: bool,
    pub capacity: Option<i32>,
    pub selected: Option<i32>,
}

pub fn available_courses<'row>(
    rows: impl IntoIterator<Item = BoyaCandidate<'row>>,
) -> (Vec<usize>, bool) {
    let mut positions = std::collections::HashMap::new();
    let mut indices = Vec::new();
    let mut duplicate = false;
    for (index, row) in rows.into_iter().enumerate() {
        if !row.available
            || !row.selectable
            || row.enrolled
            || matches!((row.capacity, row.selected), (Some(limit), Some(count)) if limit > 0 && count >= limit)
        {
            continue;
        }
        if let Some(&position) = positions.get(row.id) {
            duplicate = true;
            indices[position] = index;
        } else {
            positions.insert(row.id, indices.len());
            indices.push(index);
        }
    }
    (indices, duplicate)
}

#[derive(Clone, Copy)]
pub struct AgendaFact<'row> {
    pub id: Option<&'row str>,
    pub title: &'row str,
    pub start: &'row str,
    pub end: Option<&'row str>,
    pub inactive: bool,
    pub all_day: bool,
}

pub(crate) fn display_span(start: &str, end: Option<&str>, all_day: bool) -> String {
    let parse = |raw: &str| {
        raw.parse::<NaiveDateTime>()
            .or_else(|_| NaiveDateTime::parse_from_str(raw, "%F %T"))
            .or_else(|_| NaiveDateTime::parse_from_str(raw, "%F %R"))
            .ok()
    };
    let Some(from) = parse(start) else {
        return end.map_or_else(|| start.to_owned(), |to| format!("{start} 至 {to}"));
    };
    if all_day {
        return format!("{}（全天）", from.date());
    }
    let left = from.format("%F %R");
    match end.and_then(parse) {
        Some(to) if from.date() == to.date() => format!("{left}–{}", to.format("%R")),
        Some(to) => format!("{left} 至 {}", to.format("%F %R")),
        None => end.map_or_else(|| left.to_string(), |to| format!("{left} 至 {to}")),
    }
}
#[test]
fn display_local_ranges_without_seconds() {
    let start = "2026-12-20T09:15:00";
    assert_eq!(
        display_span(start, Some("2026-12-20T10:00:00"), false),
        "2026-12-20 09:15–10:00"
    );
    assert_eq!(
        display_span(start, Some("2026-12-21T10:00:00"), false),
        "2026-12-20 09:15 至 2026-12-21 10:00"
    );
    assert_eq!(display_span(start, None, true), "2026-12-20（全天）");
}
impl AgendaFact<'_> {
    fn same_content(self, other: Self) -> bool {
        (self.title, self.start, self.end) == (other.title, other.start, other.end)
    }

    fn span(self) -> Option<(NaiveDateTime, NaiveDateTime)> {
        let start = self.start.parse::<NaiveDateTime>().ok()?;
        let end = match self.end {
            Some(value) => value.parse().ok()?,
            None => start.checked_add_signed(TimeDelta::seconds(1))?,
        };
        Some((start, end))
    }
}

#[derive(Default)]
pub struct AgendaReview {
    pub matches: Vec<String>,
    pub conflicts: Vec<String>,
}

#[must_use]
pub fn review_agenda(
    target: AgendaFact<'_>,
    rows: &[AgendaFact<'_>],
    created: &[AgendaFact<'_>],
) -> AgendaReview {
    let mut review = AgendaReview::default();
    let window = target.span();
    for &row in rows {
        if let Some(id) = row.id {
            if created
                .iter()
                .any(|prior| prior.id == row.id && prior.same_content(row))
            {
                continue;
            }
            if target.same_content(row) {
                review.matches.push(id.to_owned());
            }
            if target.id == row.id {
                continue;
            }
        }
        if !row.inactive
            && let Some((start, end)) = row.span()
            && window.is_some_and(|span| overlaps(span, (start, end)))
        {
            review.conflicts.push(format!(
                "{} {}",
                row.title,
                display_span(row.start, row.end, row.all_day)
            ));
        }
    }
    review.conflicts.sort_unstable();
    review
}

#[must_use]
pub fn seat_slot_overlaps(start: &str, end: &str, from: Option<&str>, until: Option<&str>) -> bool {
    fn clock(value: &str) -> Option<&str> {
        value.rsplit(['T', ' ']).next()?.get(..5)
    }
    let (Some(start), Some(end)) = (clock(start), clock(end)) else {
        return false;
    };
    from.is_none_or(|time| end > time) && until.is_none_or(|time| start < time)
}

#[test]
fn library_windows_exclude_adjacent_slots() {
    let overlaps =
        |from, until| seat_slot_overlaps("07:30:00", "22:30:00", Some(from), Some(until));
    assert!(overlaps("09:00", "11:00"));
    assert!(!overlaps("07:00", "07:30"));
    assert!(!overlaps("22:30", "23:00"));
}

#[must_use]
pub fn campus_matches(campus: &str, actual: &str) -> bool {
    let actual = actual.trim_end_matches("校区");
    let hangzhou = actual.contains("杭州") || actual.eq_ignore_ascii_case("hangzhou");
    match campus.trim_end_matches("校区") {
        "北京" => !actual.is_empty() && !hangzhou,
        "杭州" => hangzhou,
        subcampus => actual.eq_ignore_ascii_case(subcampus),
    }
}

#[derive(Clone, Copy)]
pub struct SpaceSlot<'row> {
    pub provider: &'row str,
    pub route: &'row str,
    pub title: &'row str,
    pub building: &'row str,
    pub start: &'row str,
    pub end: &'row str,
    pub site: Option<&'row str>,
}

impl SpaceSlot<'_> {
    #[must_use]
    pub fn matches(self, other: Self) -> bool {
        self.provider == other.provider
            && self.route == other.route
            && self.start == other.start
            && self.end == other.end
            && self.title == other.title
            && self.building == other.building
            && (self.provider == "seat" || self.site == other.site)
    }
}

#[derive(Clone, Copy)]
pub enum OrderEvidence {
    Beijing {
        state: CgyyOrderState,
        cancelled: bool,
    },
    Hangzhou(Option<i32>, Option<i32>),
    Seat {
        eligible: bool,
        denied: bool,
    },
}

#[derive(Debug, PartialEq, Eq)]
pub enum OrderResult {
    Verified,
    Pending,
    Rejected,
    Unknown,
}

impl OrderEvidence {
    #[must_use]
    pub fn outcome(self, cancel: bool, accepted: bool) -> OrderResult {
        use OrderResult::{Pending, Rejected, Unknown, Verified};
        match (self, cancel) {
            (
                Self::Beijing {
                    state: CgyyOrderState::Cancelled,
                    cancelled: true,
                }
                | Self::Hangzhou(Some(2), _),
                true,
            ) => Verified,
            (Self::Seat { denied: true, .. }, true) if accepted => Verified,
            (Self::Beijing { state, .. }, false) => match state {
                CgyyOrderState::Established => Verified,
                CgyyOrderState::Pending => Pending,
                CgyyOrderState::Rejected | CgyyOrderState::Cancelled => Rejected,
                CgyyOrderState::Unknown => Unknown,
            },
            (Self::Hangzhou(Some(2), _) | Self::Hangzhou(_, Some(..=-1)), false) => Rejected,
            (Self::Hangzhou(Some(1), Some(1)) | Self::Seat { eligible: true, .. }, false) => {
                Verified
            }
            (Self::Hangzhou(Some(1), Some(2..)), false) => Pending,
            _ => Unknown,
        }
    }
}
