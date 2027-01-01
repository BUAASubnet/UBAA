use super::{Result, SyncDomain, UbaaClient, remote};
use crate::{error::UbaaError, facade::BhpanItemKind};

#[derive(Clone, Debug, Eq, PartialEq)]
pub struct CloudSyncPresence {
    pub has_agenda: bool,
    pub has_preferences: bool,
    pub has_encrypted_vault: bool,
    pub available_domains: Vec<SyncDomain>,
}

impl UbaaClient {
    async fn probe_sync_folder(&self, base: &str, path: &str) -> Result<Option<String>> {
        match self
            .bhpan_info_by_path(&format!("{base}/UBAA/{path}"))
            .await
        {
            Ok(info) if info.kind() == BhpanItemKind::Folder => Ok(Some(info.docid)),
            Ok(_) => Ok(None),
            Err(e) if e.diagnostic().status == Some(404) => Ok(None),
            Err(e) => Err(e.into()),
        }
    }
    /// 首次登录探测只读取目录和文件名，无需开启本机同步。
    /// # Errors
    /// 账号变化或云盘读取不完整时不推断数据不存在。
    pub async fn detect_cloud_sync_presence(&self) -> Result<CloudSyncPresence> {
        let binding = self.bhpan_binding();
        let base = remote::personal_base(self).await?;
        let base = base.trim_end_matches('/');
        let has_agenda = self
            .probe_sync_folder(base, "agenda_snapshots")
            .await?
            .is_some();
        let state = self.probe_sync_folder(base, "sync/state").await?;
        let mut available_domains = Vec::new();
        if has_agenda {
            available_domains.push(SyncDomain::Agenda);
        }
        if let Some(id) = state {
            for item in self.bhpan_list_complete_docid(&id).await? {
                if item.bytes.is_none() {
                    continue;
                }
                if let Some((prefix, _, _)) = remote::identity(&item.name)
                    && let Some(d) = SyncDomain::ALL
                        .into_iter()
                        .find(|d| d.prefixes().contains(&prefix))
                    && !available_domains.contains(&d)
                {
                    available_domains.push(d);
                }
            }
        }
        if binding != self.bhpan_binding() {
            return Err(UbaaError::shared_account_conflict().into());
        }
        Ok(CloudSyncPresence {
            has_agenda,
            has_preferences: available_domains.contains(&SyncDomain::Preferences),
            has_encrypted_vault: available_domains.contains(&SyncDomain::SecretsVault),
            available_domains,
        })
    }
}
