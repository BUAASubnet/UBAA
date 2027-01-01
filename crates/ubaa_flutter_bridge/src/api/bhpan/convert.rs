use super::models::{BridgeBhpanMutationKind, BridgeBhpanShareSettings, BridgeBhpanWrite};
use ubaa_core::facade as c;
impl From<BridgeBhpanShareSettings> for c::BhpanShareSettings {
    fn from(s: BridgeBhpanShareSettings) -> Self {
        Self {
            title: s.title,
            expires_at: s.expires_at,
            password: c::SecretValue::new(s.password),
            keep_password: s.keep_password,
            limited_times: s.limited_times,
            permissions: s.permissions,
        }
    }
}
impl TryFrom<BridgeBhpanWrite> for c::BhpanWriteIntent {
    type Error = c::UbaaError;
    fn try_from(w: BridgeBhpanWrite) -> Result<Self, Self::Error> {
        let required = |v: Option<String>| {
            v.filter(|s| !s.is_empty())
                .ok_or_else(|| c::UbaaError::invalid_input("云盘操作输入缺失"))
        };
        let settings = || {
            w.settings
                .ok_or_else(|| c::UbaaError::invalid_input("分享设置缺失"))
                .map(Into::into)
        };
        Ok(match w.kind {
            BridgeBhpanMutationKind::CreateFolder => Self::CreateFolder {
                parent: w.target,
                name: required(w.name)?,
            },
            BridgeBhpanMutationKind::Rename => Self::Rename {
                item: w.target,
                name: required(w.name)?,
            },
            BridgeBhpanMutationKind::Move => Self::Move {
                item: w.target,
                destination: required(w.destination)?,
            },
            BridgeBhpanMutationKind::Copy => Self::Copy {
                item: w.target,
                destination: required(w.destination)?,
            },
            BridgeBhpanMutationKind::Recycle => Self::Recycle { item: w.target },
            BridgeBhpanMutationKind::Restore => Self::Restore { item: w.target },
            BridgeBhpanMutationKind::RestoreWithPolicy => Self::RestoreWithPolicy {
                item: w.target,
                policy: w
                    .policy
                    .ok_or_else(|| c::UbaaError::invalid_input("还原策略缺失"))?
                    .into(),
            },
            BridgeBhpanMutationKind::RestoreRevision => Self::RestoreRevision {
                item: w.target,
                rev: required(w.rev)?,
            },
            BridgeBhpanMutationKind::DeleteForever => Self::DeleteForever { item: w.target },
            BridgeBhpanMutationKind::CreateShare => Self::CreateShare {
                item: w.target,
                settings: settings()?,
            },
            BridgeBhpanMutationKind::UpdateShare => Self::UpdateShare {
                share: w.target,
                settings: settings()?,
            },
            BridgeBhpanMutationKind::CancelShare => Self::CancelShare { share: w.target },
        })
    }
}

use super::models::{
    BridgeBhpanDupPolicy, BridgeBhpanFileRevision, BridgeBhpanQuota, BridgeBhpanSearchHit,
    BridgeBhpanSearchResult,
};
impl From<BridgeBhpanDupPolicy> for c::BhpanDupPolicy {
    fn from(value: BridgeBhpanDupPolicy) -> Self {
        match value {
            BridgeBhpanDupPolicy::Fail => Self::Fail,
            BridgeBhpanDupPolicy::Rename => Self::Rename,
            BridgeBhpanDupPolicy::Overwrite => Self::Overwrite,
        }
    }
}
impl From<c::BhpanQuota> for BridgeBhpanQuota {
    fn from(q: c::BhpanQuota) -> Self {
        Self {
            allocated_bytes: q.allocated,
            used_bytes: q.used,
        }
    }
}
impl TryFrom<c::BhpanSearchResult> for BridgeBhpanSearchResult {
    type Error = c::UbaaError;
    fn try_from(r: c::BhpanSearchResult) -> Result<Self, Self::Error> {
        let next = r
            .next
            .as_i64()
            .or_else(|| r.next.as_bool().map(i64::from))
            .ok_or_else(|| c::UbaaError::upstream_changed("云盘搜索分页值无效"))?;
        Ok(Self {
            hits: r
                .items
                .into_iter()
                .map(|h| BridgeBhpanSearchHit {
                    item: h.item,
                    parent_path: h.parent_path,
                })
                .collect(),
            total_hits: i64::try_from(r.hits)
                .map_err(|_| c::UbaaError::upstream_changed("云盘搜索命中数超限"))?,
            next,
        })
    }
}
impl TryFrom<c::BhpanFileRevision> for BridgeBhpanFileRevision {
    type Error = c::UbaaError;
    fn try_from(r: c::BhpanFileRevision) -> Result<Self, Self::Error> {
        let serde_json::Value::String(editor) = r.editor else {
            return Err(c::UbaaError::upstream_changed("云盘版本编辑者格式无效"));
        };
        Ok(Self {
            rev: r.rev,
            name: r.name,
            size: i64::try_from(r.size)
                .map_err(|_| c::UbaaError::upstream_changed("云盘版本大小超限"))?,
            modified_at: r.modified,
            client_mtime: Some(r.client_mtime),
            editor,
        })
    }
}
