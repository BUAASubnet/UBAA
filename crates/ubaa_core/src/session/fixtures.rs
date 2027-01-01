//! 跨实例并发测试的独立目录与合成账号。
use super::{
    AccountId, AccountKey, EncryptedFileSessionStore, Path, Result, SessionStore, fs,
    session_error, validate_directory,
};
use crate::session::file_safety::restrict_directory;
use crate::session::{DualSessionMutation, RouteSessions, VersionedRoutes};

impl EncryptedFileSessionStore {
    /// # Errors
    /// 测试目录不可用时失败。
    pub fn fixture(root: impl AsRef<Path>) -> Result<Self> {
        let dir = root.as_ref();
        fs::create_dir_all(dir).map_err(|_| session_error("无法创建测试目录"))?;
        validate_directory(dir)?;
        restrict_directory(dir)?;
        Ok(Self::at(
            dir.join("session.enc"),
            AccountId::parse("0123456789abcdef0123456789abcdef")?,
            &AccountKey::from_bytes([17; 32]),
        ))
    }
    #[must_use]
    pub fn path(&self) -> &Path {
        &self.path
    }
    /// # Errors
    /// 无法读取合成会话时失败。
    pub fn versioned_routes(&self) -> Result<VersionedRoutes> {
        let s = self.load()?;
        Ok(VersionedRoutes {
            revision: s.revision,
            snapshot: (s.direct.is_some() || s.webvpn.is_some())
                .then_some(RouteSessions::new(s.direct, s.webvpn)),
        })
    }
    /// # Errors
    /// 无法读取合成会话时失败。
    pub fn routes(&self) -> Result<Option<RouteSessions>> {
        Ok(self.versioned_routes()?.snapshot)
    }
    /// # Errors
    /// 无法替换合成会话时失败。
    pub fn replace_routes(
        &self,
        expected: u64,
        routes: Option<&RouteSessions>,
    ) -> Result<DualSessionMutation> {
        let mut s = self.load()?;
        if s.revision != expected {
            return Ok(DualSessionMutation::Conflict);
        }
        s.advance()?;
        s.direct_revision += 1;
        s.webvpn_revision += 1;
        if let Some(r) = routes {
            s.direct.clone_from(&r.direct);
            s.webvpn.clone_from(&r.webvpn);
        }
        if self.compare_exchange(expected, routes.map(|_| &s))? {
            Ok(DualSessionMutation::Applied {
                revision: s.revision,
            })
        } else {
            Ok(DualSessionMutation::Conflict)
        }
    }
    /// # Errors
    /// 无法写入合成会话时失败。
    pub fn save_routes(&self, routes: &RouteSessions) -> Result<RouteSessions> {
        loop {
            if let DualSessionMutation::Applied { .. } =
                self.replace_routes(self.load()?.revision, Some(routes))?
            {
                return Ok(routes.clone());
            }
        }
    }
}
