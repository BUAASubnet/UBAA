use uuid::Uuid;

#[derive(Clone, Copy, Debug, Eq, PartialEq, Hash)]
pub enum SyncDomain {
    Agenda,
    Preferences,
    AiMemory,
    AiHistory,
    PrivatePreferences,
    ImportedSchedules,
    SecretsVault,
}

impl SyncDomain {
    pub const ALL: [Self; 7] = [
        Self::Agenda,
        Self::Preferences,
        Self::AiMemory,
        Self::AiHistory,
        Self::PrivatePreferences,
        Self::ImportedSchedules,
        Self::SecretsVault,
    ];
    #[must_use]
    pub const fn slug(self) -> &'static str {
        match self {
            Self::Agenda => "agenda",
            Self::Preferences => "preferences",
            Self::AiMemory => "ai_memory",
            Self::AiHistory => "ai_history",
            Self::PrivatePreferences => "private_preferences",
            Self::ImportedSchedules => "imported_schedules",
            Self::SecretsVault => "secrets_vault",
        }
    }
    #[must_use]
    pub const fn prefix(self) -> &'static str {
        self.prefixes()[0]
    }

    #[must_use]
    pub const fn prefixes(self) -> &'static [&'static str] {
        match self {
            Self::Agenda => &["p"],
            Self::Preferences => &["pref"],
            Self::AiMemory => &["aimem"],
            Self::AiHistory => &["idx", "chk"],
            Self::PrivatePreferences => &["priv"],
            Self::ImportedSchedules => &["sched"],
            Self::SecretsVault => &["sec", "key"],
        }
    }
}

/// 字段顺序即最后写入优先的比较顺序。
#[derive(
    Clone, Copy, Debug, Eq, Ord, PartialEq, PartialOrd, serde::Serialize, serde::Deserialize,
)]
pub struct SyncVersion {
    pub updated_at: i64,
    pub device_id: Uuid,
    pub sequence: u64,
}

#[must_use]
pub fn next_timestamp(now_ms: i64, prev: i64) -> i64 {
    now_ms.max(prev.saturating_add(1))
}

#[derive(Clone, Debug, Eq, PartialEq)]
pub struct RemoteCursor {
    pub device_id: Uuid,
    pub publication: u64,
    pub docid: String,
    pub rev: String,
    pub sha256: Option<Vec<u8>>,
}

#[derive(Clone, Debug, Eq, PartialEq)]
pub struct FolderCursor {
    pub docid: String,
    pub dir_rev: String,
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub struct SyncDomainSummary {
    pub domain: SyncDomain,
    pub enabled: bool,
    pub status: SyncStatus,
    pub last_synced_at: Option<i64>,
    pub pending_count: u32,
    pub stray_count: u32,
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum SyncEvent {
    Phase {
        domain: SyncDomain,
        phase: SyncPhase,
    },
    Summary(SyncDomainSummary),
}
pub type SyncEventReceiver = tokio::sync::broadcast::Receiver<SyncEvent>;
pub type SyncPhaseReceiver = tokio::sync::watch::Receiver<SyncPhase>;

/// 同步作业当前阶段，供订阅和跨 FFI 查询。
#[derive(Clone, Copy, Debug, Default, Eq, PartialEq)]
#[repr(u8)]
pub enum SyncPhase {
    #[default]
    Idle = 0,
    Connecting = 1,
    Locating = 2,
    CreatingDirectory = 3,
    Downloading = 4,
    Uploading = 5,
    Verifying = 6,
}

impl SyncPhase {
    #[must_use]
    pub const fn from_u8(value: u8) -> Self {
        match value {
            1 => Self::Connecting,
            2 => Self::Locating,
            3 => Self::CreatingDirectory,
            4 => Self::Downloading,
            5 => Self::Uploading,
            6 => Self::Verifying,
            _ => Self::Idle,
        }
    }
}

/// 同步文件或本机记录的当前结果，不包含授权材料。
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum SyncStatus {
    UpToDate,
    Pending,
    NeedsCreation,
    LocationUnknown,
    Unverified,
    Failed,
    Conflict,
    OutcomeUnknown,
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn 时钟回退和并发写入仍有稳定顺序() {
        assert_eq!(next_timestamp(10, 20), 21);
        let a = SyncVersion {
            updated_at: 1,
            device_id: Uuid::from_u128(1),
            sequence: 2,
        };
        assert!(a < SyncVersion { sequence: 3, ..a });
        assert!(
            a < SyncVersion {
                device_id: Uuid::from_u128(2),
                sequence: 1,
                ..a
            }
        );
        assert!(
            a < SyncVersion {
                updated_at: 2,
                device_id: Uuid::nil(),
                ..a
            }
        );
    }
}
