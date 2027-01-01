use flutter_rust_bridge::frb;
use std::collections::HashMap;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum BridgeSyncDomain {
    Agenda,
    Preferences,
    AiMemory,
    AiHistory,
    PrivatePreferences,
    ImportedSchedules,
    SecretsVault,
}
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum BridgeSyncStatus {
    UpToDate,
    Pending,
    NeedsCreation,
    LocationUnknown,
    Unverified,
    Failed,
    Conflict,
    OutcomeUnknown,
}
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum BridgeSyncPhase {
    Idle,
    Connecting,
    Locating,
    CreatingDirectory,
    Downloading,
    Uploading,
    Verifying,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct BridgeSyncDomainSummary {
    pub domain: BridgeSyncDomain,
    pub enabled: bool,
    pub status: BridgeSyncStatus,
    pub last_synced_at: Option<i64>,
    pub pending_count: u32,
    pub stray_count: u32,
}

#[derive(Clone, Copy, Debug)]
pub enum BridgeSyncEventKind {
    Phase,
    Summary,
}

/// 通过同步属性访问枚举负载，避免 Dart 侧生成联合类型依赖。
#[frb(opaque)]
#[derive(Clone, Debug)]
pub enum BridgeSyncEvent {
    Phase {
        domain: BridgeSyncDomain,
        phase: BridgeSyncPhase,
    },
    Summary(BridgeSyncDomainSummary),
}
impl BridgeSyncEvent {
    #[frb(sync, getter)]
    #[must_use]
    pub fn kind(&self) -> BridgeSyncEventKind {
        match self {
            Self::Phase { .. } => BridgeSyncEventKind::Phase,
            Self::Summary(_) => BridgeSyncEventKind::Summary,
        }
    }
    #[frb(sync, getter)]
    #[must_use]
    pub fn domain(&self) -> BridgeSyncDomain {
        match self {
            Self::Phase { domain, .. } => *domain,
            Self::Summary(s) => s.domain,
        }
    }
    #[frb(sync, getter)]
    #[must_use]
    pub fn phase(&self) -> Option<BridgeSyncPhase> {
        match self {
            Self::Phase { phase, .. } => Some(*phase),
            Self::Summary(_) => None,
        }
    }
    #[frb(sync, getter)]
    #[must_use]
    pub fn summary(&self) -> Option<BridgeSyncDomainSummary> {
        match self {
            Self::Phase { .. } => None,
            Self::Summary(s) => Some(*s),
        }
    }
}

pub struct BridgeSyncKvEntry {
    pub key: String,
    pub value_json: Option<String>,
    pub updated_at: i64,
    pub locally_modified: bool,
}
pub struct BridgeCloudSyncPresence {
    pub has_agenda: bool,
    pub has_preferences: bool,
    pub has_encrypted_vault: bool,
    pub available_domains: Vec<BridgeSyncDomain>,
}
pub struct BridgeRemoteVaultHead {
    pub vault_id: String,
    pub key_id: String,
    pub version: i64,
}
pub struct BridgeVaultIdentity {
    pub vault_id: String,
    pub key_id: String,
    pub version: i64,
}
pub struct BridgeSecretsSyncOutcome {
    pub summary: BridgeSyncDomainSummary,
    pub secrets_to_store: HashMap<String, String>,
    pub keys_to_delete: Vec<String>,
    pub apply_token_id: Option<String>,
}
#[derive(Debug)]
pub struct BridgeCloudSyncError {
    pub code: String,
    pub message: String,
    pub retryable: bool,
    pub outcome_unknown: bool,
    pub auth_required: bool,
    pub vault_ids: Vec<String>,
}
