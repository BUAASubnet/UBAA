use super::unique;
use crate::agent::protocol::{BeijingDateTime, IsoDate, RefId, ToolError};
use serde::Serialize;
use std::collections::HashMap;
use ubaa_tools::backend::{AcademicTarget, FileEntry, FilesScope, Loan, Space, TimelineRow};

#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
pub enum RefKind {
    Object(String),
    Receipt,
}

#[derive(Clone, Debug, Default)]
pub struct Receipt {
    pub created_file: Option<Box<FileEntry>>,
    pub start: Option<BeijingDateTime>,
    pub end: Option<BeijingDateTime>,
    pub date: Option<IsoDate>,
    pub agenda: Option<Box<TimelineRow>>,
    pub share_link: Option<String>,
    pub extract_code: Option<String>,
}

#[derive(Clone)]
pub enum LocalObject {
    Mail {
        target: ubaa_core::facade::MailTarget,
        binding_epoch: i64,
    },
    WorkspaceFile(String),
    Academic {
        scope: String,
        target: AcademicTarget,
    },
    Course {
        key: Option<String>,
        name: String,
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
        course_title: String,
        sub_id: String,
        title: String,
        start_secs: i64,
        end_secs: i64,
        room: String,
        lecturer: String,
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
    pub(crate) fn file(scope: FilesScope, entry: Box<FileEntry>) -> Self {
        let key = serde_json::json!([entry.view, entry.parent, entry.id]).to_string();
        Self::new(
            RefKind::Object("file".into()),
            key,
            OpaqueLocal::Object(LocalObject::File { scope, entry }),
        )
    }

    #[must_use]
    pub fn new(kind: RefKind, key: String, payload: OpaqueLocal) -> Self {
        Self {
            ref_id: fresh(&kind),
            kind,
            canonical_object_key: key,
            local_payload: payload,
            account_id: String::new(),
        }
    }
}

fn fresh(kind: &RefKind) -> RefId {
    let prefix = match kind {
        RefKind::Object(_) => "obj",
        RefKind::Receipt => "rcpt",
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
    records: HashMap<RefId, RefRecord>,
}

impl RefStore {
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
