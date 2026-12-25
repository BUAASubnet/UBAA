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
