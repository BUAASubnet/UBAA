use super::unique;
use crate::agent::protocol::{BeijingDateTime, IsoDate, RefId, ToolError};
use serde::Serialize;
use std::collections::HashMap;
use ubaa_tools::backend::{AcademicTarget, FileEntry, FilesScope, Loan, Space, TimelineRow};

#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
pub enum RefKind {
    Object(String),
    Receipt,
    Draft,
    Item,
}

#[derive(Clone, Debug)]
pub struct Receipt {
    pub start: Option<BeijingDateTime>,
    pub end: Option<BeijingDateTime>,
    pub date: Option<IsoDate>,
    pub agenda: Option<Box<TimelineRow>>,
}

#[derive(Clone, Debug)]
pub struct DraftItem {
    pub all_day: bool,
    pub item_ref: RefId,
    pub conflicts: Vec<String>,
    pub title: String,
    pub start: BeijingDateTime,
    pub end: BeijingDateTime,
}

#[derive(Clone)]
pub enum LocalObject {
    Academic {
        scope: String,
        target: AcademicTarget,
    },
    File {
        scope: FilesScope,
        entry: Box<FileEntry>,
    },
    Loan(Loan),
    Space(Box<Space>),
    Appeal {
        id: i64,
        mine: bool,
    },
    Assignment(Box<TimelineRow>),
    Agenda(Box<TimelineRow>),
    Slot {
        start: String,
    },
    RecordingCourse(String),
    RecordingSession {
        kcid: String,
        course_id: String,
        sub_id: String,
        status: &'static str,
    },
    Conversation(String),
    Memory {
        id: String,
        version: i64,
    },
    Info,
}
#[derive(Clone)]
pub enum OpaqueLocal {
    Object(LocalObject),
    Receipt(Receipt),
    Draft {
        draft_ref: RefId,
        items: Vec<DraftItem>,
    },
}

#[derive(Clone)]
pub struct RefRecord {
    pub ref_id: RefId,
    pub kind: RefKind,
    pub canonical_object_key: String,
    pub account_id: String,
    pub local_payload: OpaqueLocal,
}

impl RefRecord {
    #[must_use]
    pub fn new(kind: RefKind, key: String, payload: OpaqueLocal) -> Self {
        Self::with_id(fresh(&kind), kind, key, payload)
    }
    fn with_id(ref_id: RefId, kind: RefKind, key: String, payload: OpaqueLocal) -> Self {
        let mut local_payload = payload;
        if let OpaqueLocal::Draft { draft_ref, .. } = &mut local_payload {
            draft_ref.clone_from(&ref_id);
        }
        Self {
            ref_id,
            kind,
            canonical_object_key: key,
            local_payload,
            account_id: String::new(),
        }
    }
}

fn fresh(kind: &RefKind) -> RefId {
    let prefix = match kind {
        RefKind::Object(_) => "obj",
        RefKind::Receipt => "rcpt",
        RefKind::Draft => "draft",
        RefKind::Item => "item",
    };
    RefId(format!("{prefix}_{}", unique()))
}

#[derive(Serialize)]
pub struct HistoryClue {
    pub kind: RefKind,
    pub canonical_object_key: String,
    pub account_id: String,
}

#[derive(Default)]
pub struct RefStore {
    item_sequence: u64,
    draft_sequence: u64,
    records: HashMap<RefId, RefRecord>,
}

impl super::TurnContext {
    pub(crate) fn draft_record(&self, items: Vec<DraftItem>) -> Result<RefRecord, ToolError> {
        let draft_ref = self.state()?.refs.allocate(&RefKind::Draft);
        Ok(RefRecord::with_id(
            draft_ref.clone(),
            RefKind::Draft,
            draft_ref.as_str().into(),
            OpaqueLocal::Draft { draft_ref, items },
        ))
    }
    pub(crate) fn draft_item(&self, start: String) -> Result<RefRecord, ToolError> {
        let id = self.state()?.refs.allocate(&RefKind::Item);
        Ok(RefRecord::with_id(
            id.clone(),
            RefKind::Item,
            id.as_str().into(),
            OpaqueLocal::Object(LocalObject::Slot { start }),
        ))
    }
}
impl RefStore {
    fn allocate(&mut self, kind: &RefKind) -> RefId {
        match kind {
            RefKind::Draft => {
                self.draft_sequence += 1;
                RefId(format!("draft_{}", self.draft_sequence))
            }
            RefKind::Item => {
                self.item_sequence += 1;
                RefId(format!("item_{}", self.item_sequence))
            }
            RefKind::Object(_) | RefKind::Receipt => fresh(kind),
        }
    }
    pub(super) fn locate(&self, id: &RefId, account: &str) -> Result<&RefRecord, ToolError> {
        self.records
            .get(id)
            .filter(|record| record.account_id == account)
            .ok_or_else(ToolError::stale)
    }

    pub(super) fn insert(&mut self, mut record: RefRecord, account: &str) -> Result<(), ToolError> {
        if (!record.account_id.is_empty() && record.account_id != account)
            || self.records.contains_key(&record.ref_id)
        {
            return Err(ToolError::stale());
        }
        account.clone_into(&mut record.account_id);
        self.records.insert(record.ref_id.clone(), record);
        Ok(())
    }

    pub(super) fn snapshot(&self) -> Vec<HistoryClue> {
        self.records
            .values()
            .map(|record| HistoryClue {
                kind: record.kind.clone(),
                canonical_object_key: record.canonical_object_key.clone(),
                account_id: record.account_id.clone(),
            })
            .collect()
    }
}
