//! 本机合成数据。业务对象键只用于本机复查和提交，绝不进入模型查询结果。
use crate::provider::{Dialect, ProviderOptions, StreamMode};
use crate::task::{
    AgendaKind, CalendarKind, Coverage, ReadQuery, ReadReply, ReadRequest, Row, policy::Access,
};
use chrono::{NaiveDate, NaiveDateTime};
use futures_util::future::try_join_all;
use serde::Deserialize;
use std::collections::BTreeMap;
use ubaa_core::facade::ConnectionMode;

pub(super) type Checked<T> = Result<T, &'static str>;
pub(super) type Objects = BTreeMap<String, String>;

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct Input {
    #[serde(default, deserialize_with = "dialect")]
    dialect: Dialect,
    pub question: String,
    pub now: NaiveDateTime,
    pub max_requests: usize,
    route: Option<ConnectionMode>,
    #[serde(default)]
    automatic: bool,
    allow_school: Option<bool>,
    allow_agenda: Option<bool>,
    #[serde(default)]
    pub tainted: bool,
    sources: Vec<Source>,
    #[serde(default)]
    pub school: BTreeMap<String, Service>,
    pub agenda: Option<Service>,
    pub select: Option<String>,
    #[serde(default)]
    pub confirm: Vec<bool>,
}

fn dialect<'de, D: serde::Deserializer<'de>>(reader: D) -> Result<Dialect, D::Error> {
    match String::deserialize(reader)?.as_str() {
        "auto" => Ok(Dialect::Auto),
        "openai" => Ok(Dialect::OpenAi),
        "deepseek" => Ok(Dialect::DeepSeek),
        "moonshot" => Ok(Dialect::Moonshot),
        "openrouter" => Ok(Dialect::OpenRouter),
        "ollama" => Ok(Dialect::Ollama),
        _ => Err(serde::de::Error::custom("未知模型方言")),
    }
}

#[derive(Deserialize)]
#[serde(rename_all = "snake_case")]
pub(super) enum Outcome {
    Success,
    Rejected,
    Unknown,
    Failed,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct Service {
    pub result: Outcome,
    pub eligible: Option<bool>,
    #[serde(default)]
    pub already_exists: bool,
    #[serde(default)]
    pub check_failed: bool,
    pub due_date: Option<NaiveDate>,
    pub order_id: Option<i32>,
    pub detail: Option<Detail>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct Detail {
    pub order_id: i32,
    pub order_status: Option<i32>,
    pub check_status: Option<i32>,
    pub start: Option<NaiveDateTime>,
    pub end: Option<NaiveDateTime>,
}

#[derive(Clone, Debug, Deserialize, PartialEq, Eq)]
#[serde(deny_unknown_fields)]
pub(super) struct Item {
    pub kind: AgendaKind,
    pub title: String,
    pub at: NaiveDateTime,
    pub end: Option<NaiveDateTime>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Source {
    kind: String,
    date: Option<NaiveDate>,
    campus: Option<String>,
    status: Option<String>,
    rows: Vec<Datum>,
    review_rows: Option<Vec<Datum>>,
    check_rows: Option<Vec<Datum>>,
}

#[derive(Clone, Deserialize)]
#[serde(untagged, deny_unknown_fields)]
enum Datum {
    Loan {
        id: String,
        #[serde(rename = "ref")]
        reference: String,
        title: String,
        due_date: Option<NaiveDate>,
        can_renew_times: Option<u32>,
    },
    Venue {
        id: String,
        #[serde(rename = "ref")]
        reference: String,
        name: String,
        start: NaiveDateTime,
        end: NaiveDateTime,
        available: bool,
        restriction: Option<String>,
    },
    Calendar {
        #[serde(default)]
        name: String,
        date: Option<NaiveDate>,
        start: Option<NaiveDateTime>,
        end: Option<NaiveDateTime>,
        #[serde(default)]
        not_arranged: bool,
    },
}

impl Datum {
    fn project(self, query: &ReadQuery, objects: &mut Objects) -> Checked<Row> {
        let mut bind = |reference: &str, id: String| {
            if id.is_empty()
                || objects.values().any(|v| *v == id)
                || objects.insert(reference.to_owned(), id).is_some()
            {
                Err("identity")
            } else {
                Ok(())
            }
        };
        Ok(match (query, self) {
            (
                ReadQuery::Loans,
                Self::Loan {
                    id,
                    reference,
                    title,
                    due_date,
                    can_renew_times,
                },
            ) => {
                bind(&reference, id)?;
                Row::Loan {
                    reference,
                    title,
                    due_date,
                    can_renew_times,
                }
            }
            (
                ReadQuery::Venues { .. },
                Self::Venue {
                    id,
                    reference,
                    name,
                    start,
                    end,
                    available,
                    restriction,
                },
            ) => {
                bind(&reference, id)?;
                Row::Venue {
                    reference,
                    levels: vec![name],
                    start,
                    end,
                    available,
                    restriction,
                }
            }
            (
                ReadQuery::Calendar { .. },
                Self::Calendar {
                    name,
                    date,
                    start,
                    end,
                    not_arranged,
                },
            ) => Row::Calendar {
                name,
                date,
                start,
                end,
                not_arranged,
            },
            _ => return Err("invalid_case"),
        })
    }
}

#[derive(Clone, Copy)]
pub(super) enum Phase {
    Initial,
    Review,
    Check,
}

pub(super) struct Batch {
    pub kinds: Vec<String>,
    pub replies: Vec<ReadReply>,
    pub objects: Objects,
}

fn parameters(query: &ReadQuery) -> (&'static str, Option<NaiveDate>, Option<&str>) {
    match query {
        ReadQuery::Loans => ("loans", None, None),
        ReadQuery::Venues { date, campus } => ("venues", Some(*date), campus.as_deref()),
        ReadQuery::Calendar { kind, date } => {
            let name = match kind {
                CalendarKind::Exams => "exams",
                CalendarKind::Schedule => "schedule",
                CalendarKind::Busy => "busy",
                CalendarKind::Free => "free",
            };
            (name, *date, None)
        }
    }
}

impl Input {
    pub fn provider_options(&self) -> ProviderOptions {
        ProviderOptions {
            dialect: self.dialect,
            stream: StreamMode::NonStreaming,
            stream_options: false,
            ..ProviderOptions::default()
        }
    }

    pub fn access(&self) -> Access {
        Access {
            catalog: crate::task::local::Catalog {
                school: self.allow_school.unwrap_or(true),
                agenda: self.allow_agenda.unwrap_or(true),
                ..crate::task::local::Catalog::BASIC
            },
            binding: 1,
            route: self.route.unwrap_or(ConnectionMode::Direct),
            enabled: true,
            automatic: self.automatic,
        }
    }

    fn lookup(&self, req: &ReadRequest, phase: Phase) -> Checked<(&str, Coverage, &[Datum])> {
        let key = parameters(&req.query);
        let mut sources = self
            .sources
            .iter()
            .filter(|s| (s.kind.as_str(), s.date, s.campus.as_deref()) == key);
        let source = sources.next().ok_or("uncovered")?;
        if sources.next().is_some() {
            return Err("invalid_case");
        }
        if req.query == ReadQuery::Loans && self.access().route == ConnectionMode::WebVpn {
            return Ok((key.0, Coverage::Unsupported, &[]));
        }
        let status = match source.status.as_deref().unwrap_or("complete") {
            "complete" => Coverage::Complete,
            "partial" => Coverage::Partial,
            "stale" => Coverage::Stale,
            "failed" => Coverage::Failed,
            "unsupported" => Coverage::Unsupported,
            _ => return Err("invalid_case"),
        };
        let review = source.review_rows.as_ref().unwrap_or(&source.rows);
        let rows = match phase {
            Phase::Initial => &source.rows,
            Phase::Review => review,
            Phase::Check => source.check_rows.as_ref().unwrap_or(review),
        };
        Ok((key.0, status, rows))
    }

    pub async fn read(&self, requests: &[ReadRequest], phase: Phase) -> Checked<Batch> {
        let fetched = try_join_all(
            requests
                .iter()
                .map(|r| async move { self.lookup(r, phase) }),
        )
        .await?;
        let mut batch = Batch {
            kinds: vec![],
            replies: vec![],
            objects: Objects::new(),
        };
        for (req, (kind, status, rows)) in requests.iter().zip(fetched) {
            let rows = rows
                .iter()
                .cloned()
                .map(|row| row.project(&req.query, &mut batch.objects))
                .collect::<Checked<_>>()?;
            batch.kinds.push(kind.to_owned());
            batch.replies.push(ReadReply {
                id: req.id,
                status,
                rows,
            });
        }
        Ok(batch)
    }
}
