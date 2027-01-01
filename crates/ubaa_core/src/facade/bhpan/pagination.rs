use super::{EFAST, HttpMethod, Result, UbaaClient, UbaaError, parse, wire};
use crate::domain::bhpan::{BhpanItem, BhpanItemKind, BhpanPathLookup};
use serde::Deserialize;
use std::collections::{HashMap, HashSet};

#[derive(Clone, Deserialize, Eq, PartialEq)]
struct Entry {
    id: String,
    name: String,
    rev: String,
    size: i64,
    created_at: String,
    modified_at: String,
}
/// 同步目录中的每项都有可直接下载或比较的版本。
pub(crate) struct ListedItem {
    pub docid: String,
    pub rev: String,
    pub name: String,
    pub kind: BhpanItemKind,
    pub bytes: Option<i64>,
    pub modified_at: i64,
    created_at: i64,
}

impl From<ListedItem> for parse::Item {
    fn from(item: ListedItem) -> Self {
        Self {
            id: item.docid,
            rev: Some(item.rev),
            name: item.name,
            kind: item.kind,
            bytes: item.bytes,
            created: Some(item.created_at),
            modified: Some(item.modified_at),
        }
    }
}

impl Entry {
    fn item(&self, kind: BhpanItemKind) -> Result<ListedItem> {
        if self.id.is_empty() || self.name.is_empty() || self.rev.is_empty() {
            return Err(parse::invalid());
        }
        let bytes = match (kind, self.size) {
            (BhpanItemKind::Folder, -1) => None,
            (BhpanItemKind::File, size) if size >= 0 => Some(size),
            _ => return Err(parse::invalid()),
        };
        let timestamp = |value: &str| {
            chrono::DateTime::parse_from_rfc3339(value)
                .map(|time| time.timestamp())
                .map_err(|_| parse::invalid())
        };
        Ok(ListedItem {
            docid: self.id.clone(),
            rev: self.rev.clone(),
            name: self.name.clone(),
            kind,
            bytes,
            created_at: timestamp(&self.created_at)?,
            modified_at: timestamp(&self.modified_at)?,
        })
    }
}
#[derive(Deserialize)]
struct Page {
    dirs: Vec<Entry>,
    files: Vec<Entry>,
    next_marker: String,
}

impl UbaaClient {
    /// 使用完整分页逐层定位个人路径，缺失仅在全部分页结束后确定。
    /// # Errors
    /// 名称非法、路径歧义、非目录或任一页失败时拒绝。
    pub async fn bhpan_lookup_personal_path_complete(
        &self,
        components: &[String],
    ) -> Result<BhpanPathLookup> {
        for name in components {
            super::write::name(name)?;
        }
        let mut current = self
            .bhpan_personal_root()
            .await?
            .items
            .into_iter()
            .next()
            .ok_or_else(parse::invalid)?;
        for (index, name) in components.iter().enumerate() {
            let items = self.bhpan_list_complete(&current.handle).await?;
            let mut matched = items.into_iter().filter(|item| item.name == *name);
            let next = matched.next();
            if matched.next().is_some() {
                return Err(UbaaError::invalid_input("个人路径存在同名歧义"));
            }
            let Some(next) = next else {
                return Ok(BhpanPathLookup::Missing {
                    parent: current,
                    remaining: components[index..].to_vec(),
                });
            };
            current = next;
        }
        Ok(BhpanPathLookup::Found(current))
    }
    /// 只列举已签发的个人目录，全部分页结束后才交付条目。
    /// # Errors
    /// 标记重复、条目冲突、字段缺失或任一页失败时不返回部分目录。
    pub async fn bhpan_list_complete(&self, parent: &str) -> Result<Vec<BhpanItem>> {
        self.bhpan_scope()?;
        let authority = self.lock_bhpan().item(parent)?;
        authority.personal()?;
        authority.folder()?;
        let binding = self.bhpan_binding();
        let items = self.bhpan_list_complete_docid(&authority.item.id).await?;
        Ok(self
            .bhpan_page(
                (items.into_iter().map(Into::into).collect(), binding),
                authority.scope,
                authority.root_kind,
                Some(&authority.root_id),
                None,
                "",
            )?
            .items)
    }

    /// 完整读取同步目录，保留每个对象的非空版本，不签发句柄。
    pub(crate) async fn bhpan_list_complete_docid(&self, docid: &str) -> Result<Vec<ListedItem>> {
        self.bhpan_scope()?;
        if docid.is_empty() {
            return Err(UbaaError::invalid_input("云盘目录标识不能为空"));
        }
        let path = format!(
            "{EFAST}/folders/{}/sub_objects?limit=1000",
            wire::segment(docid)
        );
        let binding = self.bhpan_binding();
        let mut marker = None;
        let mut markers = HashSet::new();
        let mut known = HashMap::<String, (Entry, BhpanItemKind)>::new();
        let mut items = Vec::new();
        loop {
            self.guard_bhpan_read_binding(&binding)?;
            let path = marker.as_ref().map_or_else(
                || path.clone(),
                |marker: &String| format!("{path}&marker={}", wire::segment(marker)),
            );
            let path = path.as_str();
            let bytes = self
                .bhpan_call_read(None, |mut rt, token| async move {
                    wire::api(&mut rt, &token, HttpMethod::Get, path, None, None, false).await
                })
                .await?;
            self.guard_bhpan_read_binding(&binding)?;
            let page: Page = parse::json(&bytes)?;
            for (entries, kind) in [
                (page.dirs, BhpanItemKind::Folder),
                (page.files, BhpanItemKind::File),
            ] {
                for entry in entries {
                    if let Some(previous) = known.get(&entry.id) {
                        if previous != &(entry, kind) {
                            return Err(parse::invalid());
                        }
                    } else {
                        items.push(entry.item(kind)?);
                        known.insert(entry.id.clone(), (entry, kind));
                    }
                }
            }
            if page.next_marker.is_empty() {
                break;
            }
            if !markers.insert(page.next_marker.clone()) {
                return Err(parse::invalid());
            }
            marker = Some(page.next_marker);
        }
        Ok(items)
    }
}

impl UbaaClient {
    /// 仅在个人同步目录已按缓存标识重新核对后恢复大文件传输和清理所需的句柄。
    pub(in crate::facade) async fn bhpan_sync_folder(
        &self,
        attr: crate::domain::bhpan::BhpanDirAttribute,
    ) -> Result<BhpanItem> {
        let (root, binding) = self.bhpan_personal_bound().await?;
        let item = parse::Item {
            id: attr.id,
            name: attr.name,
            rev: Some(attr.rev),
            kind: BhpanItemKind::Folder,
            bytes: None,
            created: None,
            modified: None,
        };
        self.bhpan_page(
            (vec![item], binding),
            super::BhpanScope::Personal,
            super::BhpanRootKind::Personal,
            Some(&root.id),
            None,
            "",
        )?
        .items
        .into_iter()
        .next()
        .ok_or_else(parse::invalid)
    }

    pub(in crate::facade) fn bhpan_listed_version(
        &self,
        file: &BhpanItem,
    ) -> Result<crate::domain::bhpan::BhpanFileVersion> {
        self.bhpan_scope()?;
        let authority = self.lock_bhpan().item(&file.handle)?;
        authority.personal()?;
        let rev = file.rev.clone().ok_or_else(parse::invalid)?;
        let bytes = file.bytes.ok_or_else(parse::invalid)?;
        Ok(self.publish_bhpan_version(authority, rev, bytes, file.name.clone()))
    }
}
