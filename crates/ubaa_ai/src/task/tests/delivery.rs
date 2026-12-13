//! 仅从宿主交给界面的结构化卡片取实际值。目标、日期和分组留在本机核对。
use super::fixture::Checked;
use crate::task::{Coverage, ReadQuery, Row, host::Delivery, policy::Finding};
use chrono::{NaiveDate, NaiveDateTime};
use serde::{Deserialize, Serialize};
use std::collections::BTreeMap;

type Groups = BTreeMap<String, Vec<String>>;

#[derive(Default, Deserialize, PartialEq, Eq)]
#[serde(default, deny_unknown_fields)]
pub(super) struct Facts {
    next_exam: Option<String>,
    boundary: Option<NaiveDate>,
    calendar: Groups,
    loans: Groups,
    venues: Groups,
}

impl Facts {
    pub fn count(&self, group: &str) -> usize {
        [&self.loans, &self.venues]
            .iter()
            .filter_map(|g| g.get(group))
            .map(Vec::len)
            .sum()
    }

    pub fn sort(&mut self) {
        for groups in [&mut self.calendar, &mut self.loans, &mut self.venues] {
            for group in groups.values_mut() {
                group.sort();
            }
        }
    }
}

#[derive(Default)]
pub(super) struct Screen {
    pub cards: Vec<String>,
    pub facts: Facts,
}

fn label(value: impl Serialize) -> String {
    serde_json::to_value(value)
        .unwrap()
        .as_str()
        .unwrap()
        .to_owned()
}

fn local_time(at: NaiveDateTime) -> String {
    at.format("%Y-%m-%dT%H:%M:%S").to_string()
}

fn calendar_item(item: &Row) -> Checked<String> {
    let Row::Calendar {
        date,
        start,
        end,
        not_arranged,
        ..
    } = item
    else {
        return Err("cards");
    };
    if *not_arranged {
        return Ok("unarranged".into());
    }
    Ok(match (*start, *end) {
        (Some(start), Some(end)) => format!("{}/{}", local_time(start), local_time(end)),
        (Some(start), None) => local_time(start),
        (None, _) => date.map_or_else(|| "unknown".into(), |d| d.to_string()),
    })
}

fn classify(groups: &mut Groups, findings: &[(String, Finding)], reference: &str) -> Checked<()> {
    let (_, finding) = findings
        .iter()
        .find(|(r, _)| r == reference)
        .ok_or("facts")?;
    groups
        .entry(label(finding))
        .or_default()
        .push(reference.to_owned());
    Ok(())
}

impl Screen {
    pub fn show(&mut self, delivery: &Delivery) -> Checked<()> {
        let summary = &delivery.summary;
        self.facts.next_exam = summary
            .next_exam
            .map(|(day, at)| at.map_or_else(|| day.to_string(), local_time));
        self.facts.boundary = summary.boundary;
        for card in &delivery.cards {
            let rows = &card.data.rows;
            let mut name = match &card.source {
                ReadQuery::Calendar { kind, .. } => {
                    let key = label(kind);
                    let times = self.facts.calendar.entry(key.clone()).or_default();
                    for item in rows {
                        times.push(calendar_item(item)?);
                    }
                    key
                }
                ReadQuery::Loans => {
                    for item in rows {
                        let Row::Loan { reference, .. } = item else {
                            return Err("cards");
                        };
                        classify(&mut self.facts.loans, &summary.loans, reference)?;
                    }
                    "loans".to_owned()
                }
                ReadQuery::Venues { .. } => {
                    for item in rows {
                        let Row::Venue { reference, .. } = item else {
                            return Err("cards");
                        };
                        classify(&mut self.facts.venues, &summary.venues, reference)?;
                    }
                    "venues".to_owned()
                }
            };
            if card.data.status != Coverage::Complete {
                name.push(':');
                name.push_str(&label(card.data.status));
            }
            self.cards.push(name);
        }
        self.facts.sort();
        Ok(())
    }
}
