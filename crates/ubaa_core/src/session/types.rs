//! 会话持久化快照和比较交换类型。

use serde::{Deserialize, Serialize};

use super::cookies::StoredCookie;

/// 会话文件中的一个持久化路线槽位。
#[derive(Clone, Debug, Deserialize, Eq, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct RouteSessionSnapshot {
    /// 作用域限定在此路线的过滤后上游 Cookie。
    pub cookies: Vec<StoredCookie>,
    /// 认证成功时的 Unix 时间戳。
    pub authenticated_at: i64,
    /// 最近一次成功校验的 Unix 时间戳。
    pub last_activity: i64,
}

#[derive(Clone, Default, Serialize, Deserialize)]
pub struct SessionSnapshot {
    pub account_id: Option<crate::account::AccountId>,
    pub revision: u64,
    pub direct_revision: u64,
    pub webvpn_revision: u64,
    pub direct: Option<RouteSessionSnapshot>,
    pub webvpn: Option<RouteSessionSnapshot>,
    pub business: super::BusinessSessionSnapshot,
    pub ibuaa: Option<IbuaaSessionSnapshot>,
}
impl SessionSnapshot {
    pub(super) fn advance(&mut self) -> crate::error::Result<()> {
        // 删除后新建的会话不能复用上一代的修订号。
        self.revision = if self.revision == 0 {
            use rand::{TryRng, rngs::SysRng};
            use std::sync::atomic::{AtomicU64, Ordering};
            static LAST_INITIAL: AtomicU64 = AtomicU64::new(0);
            let nanos = std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)
                .map_or(0, |duration| {
                    u64::try_from(duration.as_nanos()).unwrap_or(u64::MAX)
                });
            let mut entropy = [0_u8; 2];
            let jitter = SysRng
                .try_fill_bytes(&mut entropy)
                .map_or(1, |()| u64::from(u16::from_le_bytes(entropy)).max(1));
            let base = nanos.saturating_add(jitter).max(1);
            let prev = LAST_INITIAL
                .try_update(Ordering::AcqRel, Ordering::Acquire, |last| {
                    Some(base.max(last.saturating_add(1)))
                })
                .unwrap_or(0);
            base.max(prev.saturating_add(1))
        } else {
            self.revision
                .checked_add(1)
                .ok_or_else(crate::error::UbaaError::session_conflict)?
        };
        Ok(())
    }
}

#[derive(Clone, Serialize, Deserialize)]
pub struct IbuaaSessionSnapshot {
    pub(crate) account: String,
    pub(crate) alias: Option<String>,
    pub(crate) user_id: u64,
    pub(crate) corp_id: u64,
    pub(crate) device_id: uuid::Uuid,
    pub(crate) tgt: zeroize::Zeroizing<Vec<u8>>,
    pub(crate) key: zeroize::Zeroizing<[u8; 16]>,
}

#[cfg(any(test, feature = "test-support"))]
#[derive(Clone, Debug, Eq, PartialEq)]
pub struct VersionedRoutes {
    pub snapshot: Option<RouteSessions>,
    pub revision: u64,
}
#[cfg(any(test, feature = "test-support"))]
#[derive(Clone, Debug, Eq, PartialEq, Serialize)]
pub struct RouteSessions {
    pub direct: Option<RouteSessionSnapshot>,
    pub webvpn: Option<RouteSessionSnapshot>,
}
#[cfg(any(test, feature = "test-support"))]
impl RouteSessions {
    #[must_use]
    pub const fn new(
        direct: Option<RouteSessionSnapshot>,
        webvpn: Option<RouteSessionSnapshot>,
    ) -> Self {
        Self { direct, webvpn }
    }
    #[must_use]
    pub fn direct(&self) -> Option<&RouteSessionSnapshot> {
        self.direct.as_ref()
    }
    #[must_use]
    pub fn webvpn(&self) -> Option<&RouteSessionSnapshot> {
        self.webvpn.as_ref()
    }
}
/// 双路线会话比较交换的结果。
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum DualSessionMutation {
    /// 变更已应用，版本号已前进。
    Applied { revision: u64 },
    /// 另一进程修改了某个路线槽位。
    Conflict,
}
