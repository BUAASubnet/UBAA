use super::{FolderCursor, FolderLocation, ListedSyncObject, Result, UbaaClient, remote};

impl UbaaClient {
    /// # Errors
    /// 目录定位失败或路径无效。
    pub async fn locate_sync_folder(
        &self,
        path: &[&str],
        cached: Option<&FolderCursor>,
    ) -> Result<FolderLocation> {
        Ok(remote::locate_folder_fast(self, path, cached).await?)
    }
    /// # Errors
    /// 目录创建失败或回执无法确认。
    pub async fn ensure_sync_folder(&self, path: &[&str]) -> Result<FolderCursor> {
        Ok(remote::ensure_folder_path(self, path).await?)
    }
    /// # Errors
    /// 云端列举不完整时拒绝返回部分结果。
    pub async fn list_sync_objects(
        &self,
        folder: &FolderCursor,
        prefix: &str,
    ) -> Result<(Vec<ListedSyncObject>, u32)> {
        Ok(remote::list_domain_objects(self, &folder.docid, prefix).await?)
    }
    /// # Errors
    /// 上传失败或版本冲突。调用方负责核对未决回执。
    pub async fn upload_sync_state_object(
        &self,
        folder: &FolderCursor,
        name: &str,
        bytes: &[u8],
        base: Option<(&str, &str)>,
        force: bool,
    ) -> Result<(String, String)> {
        Ok(remote::upload_state_object(self, &folder.docid, name, bytes, base, force).await?)
    }
    /// # Errors
    /// 同名冲突或写入失败。
    pub async fn upload_immutable_sync_object(
        &self,
        folder: &FolderCursor,
        name: &str,
        bytes: &[u8],
    ) -> Result<(String, String)> {
        Ok(remote::upload_immutable_object(self, &folder.docid, name, bytes).await?)
    }
}

impl UbaaClient {
    /// 按分块引用下载指定版本，沿用同步对象的内存上限。
    /// # Errors
    /// 文件过大、版本失效或传输失败。
    pub async fn download_sync_object(&self, docid: &str, rev: &str) -> Result<Vec<u8>> {
        Ok(remote::download_object(self, docid, rev, super::MAX_SYNC_MEMORY_BYTES).await?)
    }
}
