use super::{
    BridgeClient, BridgeError, c, error, metadata,
    models::{
        BridgeBhpanFileRevision, BridgeBhpanQuota, BridgeBhpanRecyclePage,
        BridgeBhpanRecycleRetention, BridgeBhpanSearchResult,
    },
};
use c::RecoveryTarget::Bhpan;

impl BridgeClient {
    pub async fn bhpan_recover_auth(&self) -> Result<(), BridgeError> {
        self.cancel_bhpan_transfers();
        let client = self.current_client()?;
        metadata(&client, Some(Bhpan), || client.bhpan_login()).await
    }

    pub async fn bhpan_quota(&self) -> Result<BridgeBhpanQuota, BridgeError> {
        let client = self.current_client()?;
        metadata(&client, Some(Bhpan), || client.bhpan_quota())
            .await
            .map(Into::into)
    }
    pub async fn bhpan_doc_lib_quota(
        &self,
        root_handle: String,
    ) -> Result<BridgeBhpanQuota, BridgeError> {
        let client = self.current_client()?;
        metadata(&client, None, || client.bhpan_doc_lib_quota(&root_handle))
            .await
            .map(Into::into)
    }
    pub async fn bhpan_recycle_retention(
        &self,
    ) -> Result<BridgeBhpanRecycleRetention, BridgeError> {
        let client = self.current_client()?;
        let r = metadata(&client, Some(Bhpan), || client.bhpan_recycle_retention()).await?;
        Ok(BridgeBhpanRecycleRetention {
            admin_control: r.admincontrol,
            days: r.days,
        })
    }
    pub async fn bhpan_recycle_list_page(
        &self,
        start: u32,
        limit: u32,
    ) -> Result<BridgeBhpanRecyclePage, BridgeError> {
        let client = self.current_client()?;
        let p = metadata(&client, Some(Bhpan), || {
            client.bhpan_recycle_list_page(start as usize, limit as usize)
        })
        .await?;
        Ok(BridgeBhpanRecyclePage {
            items: p.items,
            server_time: p.server_time,
            start,
            limit,
            has_more: p.has_more,
        })
    }

    /// 未指定目录时在个人根目录搜索。
    pub async fn bhpan_search(
        &self,
        keyword: String,
        scope_folder: Option<String>,
        start: u32,
        rows: u32,
    ) -> Result<BridgeBhpanSearchResult, BridgeError> {
        let client = self.current_client()?;
        let target = scope_folder.is_none().then_some(Bhpan);
        let result = metadata(&client, target, || async {
            let root;
            let folder = if let Some(folder) = &scope_folder {
                folder
            } else {
                root = client.bhpan_personal_root().await?;
                &root
                    .items
                    .first()
                    .ok_or_else(|| c::UbaaError::upstream_changed("云盘个人根目录缺失"))?
                    .handle
            };
            client
                .bhpan_search(&keyword, folder, start as usize, rows as usize)
                .await
        })
        .await?;
        result.try_into().map_err(error)
    }
    pub async fn bhpan_file_revisions(
        &self,
        file_handle: String,
    ) -> Result<Vec<BridgeBhpanFileRevision>, BridgeError> {
        let client = self.current_client()?;
        metadata(&client, None, || client.bhpan_file_revisions(&file_handle))
            .await?
            .into_iter()
            .map(TryInto::try_into)
            .collect::<Result<_, _>>()
            .map_err(error)
    }
}
