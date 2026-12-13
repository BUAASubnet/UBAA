use super::{SyncError, Uuid};
use crate::{MemoryKind, MemoryStudy};
use serde::{Deserialize, Serialize};
use std::collections::{BTreeMap, BTreeSet};

pub(super) type Rows = BTreeMap<String, Record>;

#[derive(Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct Document {
    pub format: u8,
    pub rows: Rows,
}

// 每次同步只为有实际改动的记录签发版本。设备时钟只影响界面排序，不决定胜负。
#[derive(Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct Version {
    pub head: Uuid,
    parents: BTreeSet<Uuid>,
}
impl Version {
    pub fn covers(&self, previous: &Self) -> bool {
        self.head.is_nil() || self.head == previous.head || self.parents.contains(&previous.head)
    }
    pub fn advance(&mut self) {
        if !self.head.is_nil() {
            self.parents.insert(self.head);
        }
        self.head = Uuid::new_v4();
    }
}
#[derive(Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct Record {
    pub version: Version,
    pub value: Option<Value>,
}
impl Record {
    pub fn deleted() -> Self {
        Self {
            version: Version::default(),
            value: None,
        }
    }

    // 旧快照与旧本地记录都可能含有凭据。改过正文就签发新版本，避免同一版本出现两份内容。
    fn mask_history(&mut self) {
        let Some(Value::Conversation { title, turns, .. }) = &mut self.value else {
            return;
        };
        let mut changed = false;
        for text in std::iter::once(title).chain(turns.iter_mut().flat_map(|(q, a)| [q, a])) {
            if let std::borrow::Cow::Owned(masked) = crate::history::input::history_text(text) {
                *text = masked;
                changed = true;
            }
        }
        if changed {
            self.version.advance();
        }
    }
}

// 白名单只包含可见问答和用户记忆，绝不序列化数据库、服务、授权或工具调用。
#[derive(Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "type", rename_all = "snake_case", deny_unknown_fields)]
pub(super) enum Value {
    Conversation {
        title: String,
        updated: i64,
        turns: Vec<(String, String)>,
    },
    Memory {
        kind: MemoryKind,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        study: Option<MemoryStudy>,
        topic: String,
        text: String,
        updated: i64,
    },
}

impl Document {
    pub fn validate(&self) -> Result<(), SyncError> {
        if self.format != 1 {
            return Err(SyncError::InvalidData);
        }
        for (id, item) in &self.rows {
            if Uuid::parse_str(id)
                .ok()
                .is_none_or(|u| u.is_nil() || u.simple().to_string() != *id)
                || item.version.head.is_nil() != item.value.is_none()
                || item.version.parents.contains(&item.version.head)
            {
                return Err(SyncError::InvalidData);
            }
            let valid = match &item.value {
                Some(Value::Memory {
                    kind,
                    study,
                    topic,
                    text,
                    ..
                }) => {
                    !topic.trim().is_empty()
                        && !text.trim().is_empty()
                        && study.as_ref().is_none_or(|data| data.valid_for(*kind))
                }
                Some(Value::Conversation { turns, .. }) => !turns.is_empty(),
                None => item.version.parents.is_empty(),
            };
            if !valid {
                return Err(SyncError::InvalidData);
            }
        }
        Ok(())
    }
}

// 删除永久压过同一 ID 的旧版本。并发编辑保留独立副本，避免把两条问答分支串成虚假上下文。
pub(super) fn merge(local: &Rows, remote: &[Document]) -> Result<(Rows, usize), SyncError> {
    let mut groups: BTreeMap<&str, Vec<&Record>> = BTreeMap::new();
    for rows in std::iter::once(local).chain(remote.iter().map(|doc| &doc.rows)) {
        for (id, record) in rows {
            groups.entry(id).or_default().push(record);
        }
    }
    let mut merged = Rows::new();
    let mut copies = Rows::new();
    for (id, items) in groups {
        if items.iter().any(|r| r.value.is_none()) {
            merged.insert(id.into(), Record::deleted());
            continue;
        }
        let mut parents = BTreeSet::new();
        let mut heads = BTreeMap::new();
        for item in items {
            parents.extend(&item.version.parents);
            if let Some(other) = heads.insert(item.version.head, item)
                && item.value != other.value
            {
                return Err(SyncError::InvalidData);
            }
        }
        heads.retain(|id, _| !parents.contains(id));
        let (_, winner) = heads.pop_last().ok_or(SyncError::InvalidData)?;
        let mut record = winner.clone();
        for (head, branch) in heads {
            parents.insert(head);
            if branch.value != record.value {
                copies.insert(head.simple().to_string(), branch.clone());
            }
        }
        record.version.parents = parents;
        merged.insert(id.into(), record);
    }
    let mut conflicts = 0;
    for (id, copy) in copies {
        if let std::collections::btree_map::Entry::Vacant(entry) = merged.entry(id) {
            entry.insert(copy);
            conflicts += 1;
        }
    }
    for record in merged.values_mut() {
        record.mask_history();
    }
    Ok((merged, conflicts))
}
