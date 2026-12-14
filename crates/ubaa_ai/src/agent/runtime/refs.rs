use super::{DataCategory, unique};
use crate::agent::protocol::{BeijingDateTime, IsoDate, RefId, ToolError};
use serde::Serialize;
use serde_json::Value;
use std::collections::HashMap;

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
    pub local: Value,
}

#[derive(Clone, Debug)]
pub struct DraftItem {
    pub item_ref: RefId,
    pub conflicts: Vec<String>,
    pub title: String,
    pub start: BeijingDateTime,
    pub end: BeijingDateTime,
}

#[derive(Clone, Debug)]
pub enum OpaqueLocal {
    Object(Value),
    Receipt(Receipt),
    Draft {
        draft_ref: RefId,
        items: Vec<DraftItem>,
    },
}

#[derive(Clone, Debug)]
pub struct RefRecord {
    pub ref_id: RefId,
    pub kind: RefKind,
    pub canonical_object_key: String,
    pub origin_categories: Vec<DataCategory>,
    pub ephemeral_once: bool,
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
            origin_categories: vec![],
            ephemeral_once: false,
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

#[derive(Clone)]
pub struct SessionAnchor(RefRecord);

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
    previous: Vec<RefId>,
    issued: Vec<RefId>,
    current: HashMap<RefId, RefRecord>,
    anchors: HashMap<RefId, SessionAnchor>,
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
    pub(crate) fn draft_item(&self, local: Value) -> Result<RefRecord, ToolError> {
        let id = self.state()?.refs.allocate(&RefKind::Item);
        Ok(RefRecord::with_id(
            id.clone(),
            RefKind::Item,
            id.as_str().into(),
            OpaqueLocal::Object(local),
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
    pub(super) fn previous(&self) -> &[RefId] {
        &self.previous
    }

    pub(super) fn rotate(&mut self) {
        self.previous = std::mem::take(&mut self.issued);
        self.anchors.extend(
            self.current
                .drain()
                .map(|(id, record)| (id, SessionAnchor(record))),
        );
    }

    pub(super) fn locate(
        &self,
        id: &RefId,
        account: &str,
    ) -> Result<(&RefRecord, bool), ToolError> {
        self.current
            .get(id)
            .map(|record| (record, false))
            .or_else(|| self.anchors.get(id).map(|anchor| (&anchor.0, true)))
            .filter(|(record, _)| record.account_id == account)
            .ok_or_else(ToolError::stale)
    }

    pub(super) fn renew(
        &mut self,
        mut record: RefRecord,
        payload: OpaqueLocal,
        categories: &[DataCategory],
        once: bool,
    ) -> Result<RefRecord, ToolError> {
        record.ref_id = self.allocate(&record.kind);
        record.local_payload = payload;
        if let OpaqueLocal::Draft { draft_ref, .. } = &mut record.local_payload {
            draft_ref.clone_from(&record.ref_id);
        }
        for category in categories {
            if !record.origin_categories.contains(category) {
                record.origin_categories.push(category.clone());
            }
        }
        let account = record.account_id.clone();
        self.insert(record.clone(), &account, categories, once)?;
        self.current
            .get(&record.ref_id)
            .cloned()
            .ok_or_else(ToolError::stale)
    }

    pub(super) fn insert(
        &mut self,
        mut record: RefRecord,
        account: &str,
        categories: &[DataCategory],
        once: bool,
    ) -> Result<(), ToolError> {
        if (!record.account_id.is_empty() && record.account_id != account)
            || record
                .origin_categories
                .iter()
                .any(|origin| !categories.contains(origin))
            || (record.ephemeral_once && categories.is_empty())
            || self.current.contains_key(&record.ref_id)
            || self.anchors.contains_key(&record.ref_id)
        {
            return Err(ToolError::stale());
        }
        account.clone_into(&mut record.account_id);
        record.ephemeral_once |= once;
        if record.origin_categories.is_empty() {
            for category in categories {
                if !record.origin_categories.contains(category) {
                    record.origin_categories.push(category.clone());
                }
            }
        }
        self.issued.push(record.ref_id.clone());
        self.current.insert(record.ref_id.clone(), record);
        Ok(())
    }

    pub(super) fn snapshot(&self) -> Vec<HistoryClue> {
        self.current
            .values()
            .chain(self.anchors.values().map(|anchor| &anchor.0))
            .filter(|record| !record.ephemeral_once)
            .map(|record| HistoryClue {
                kind: record.kind.clone(),
                canonical_object_key: record.canonical_object_key.clone(),
                account_id: record.account_id.clone(),
            })
            .collect()
    }
}
