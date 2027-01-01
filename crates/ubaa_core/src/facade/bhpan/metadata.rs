use super::{
    Authority, BhpanItemKind, BhpanPage, BhpanRootKind, BhpanScope, EFAST, HttpMethod, Result,
    UbaaClient, UbaaError, parse, wire,
};
use crate::domain::bhpan::{
    BhpanDirAttribute, BhpanFileRevision, BhpanPathInfo, BhpanQuota, BhpanRecyclePage,
    BhpanRecycleRetention, BhpanSearchHit, BhpanSearchResult,
};
use serde::{Deserialize, de::DeserializeOwned};
use serde_json::{Value, json};

#[derive(Deserialize)]
struct Search {
    files: Vec<Hit>,
    hits: u64,
    next: Value,
}

#[derive(Deserialize)]
struct Hit {
    doc_id: String,
    basename: String,
    extension: String,
    parent_path: Option<String>,
    size: i64,
    created_at: i64,
    modified_at: i64,
}

impl UbaaClient {
    fn personal_target(&self, handle: &str) -> Result<Authority> {
        self.bhpan_scope()?;
        let a = self.lock_bhpan().item(handle)?;
        a.personal()?;
        Ok(a)
    }

    async fn efast_read<T: DeserializeOwned>(
        &self,
        operation: &str,
        body: Option<Value>,
    ) -> Result<T> {
        let path = format!("{EFAST}/{operation}");
        let path = path.as_str();
        let method = if body.is_some() {
            HttpMethod::Post
        } else {
            HttpMethod::Get
        };
        let bytes = self
            .bhpan_call_read(None, |mut rt, token| {
                let body = body.clone();
                async move { wire::api(&mut rt, &token, method, path, body, None, false).await }
            })
            .await?;
        parse::json(&bytes)
    }

    /// 读取目录版本及修改时间。
    /// # Errors
    /// 目录句柄、授权或响应标识无效时失败。
    pub async fn bhpan_dir_attribute(&self, folder_handle: &str) -> Result<BhpanDirAttribute> {
        let target = self.personal_target(folder_handle)?;
        target.folder()?;
        self.bhpan_dir_attribute_docid(&target.item.id).await
    }

    pub(crate) async fn bhpan_dir_attribute_docid(&self, docid: &str) -> Result<BhpanDirAttribute> {
        let attr: BhpanDirAttribute = self
            .efast_read("dir/attribute", Some(json!({"docid":docid})))
            .await?;
        if attr.id != docid || attr.rev.is_empty() {
            return Err(parse::invalid());
        }
        Ok(attr)
    }

    /// 通过完整名称路径查询对象，保留上游的微秒时间。
    /// # Errors
    /// 路径为空、无权访问或返回的版本及大小无效时失败。
    pub async fn bhpan_info_by_path(&self, namepath: &str) -> Result<BhpanPathInfo> {
        if namepath.trim().is_empty() {
            return Err(UbaaError::invalid_input("云盘路径不能为空"));
        }
        let info: BhpanPathInfo = self
            .efast_read("file/getinfobypath", Some(json!({"namepath":namepath})))
            .await?;
        if info.docid.is_empty() || info.rev.is_empty() || info.size < -1 {
            return Err(parse::invalid());
        }
        Ok(info)
    }

    /// 取得当前对象的名称路径。
    /// # Errors
    /// 句柄无效、无权访问或响应缺少路径时失败。
    pub async fn bhpan_convert_path(&self, handle: &str) -> Result<String> {
        #[derive(Deserialize)]
        struct Path {
            namepath: String,
        }
        let target = self.personal_target(handle)?;
        let path: Path = self
            .efast_read("file/convertpath", Some(json!({"docid":target.item.id})))
            .await?;
        if path.namepath.is_empty() {
            return Err(parse::invalid());
        }
        Ok(path.namepath)
    }

    /// 读取用户的容量配额和已用字节数。
    /// # Errors
    /// 授权失败或返回的配额格式无效时失败。
    pub async fn bhpan_quota(&self) -> Result<BhpanQuota> {
        self.efast_read("quota/user", None).await
    }

    /// 读取句柄所属文档库的容量配额。
    /// # Errors
    /// 句柄、授权或响应无效时失败。
    pub async fn bhpan_doc_lib_quota(&self, handle: &str) -> Result<BhpanQuota> {
        let target = self.personal_target(handle)?;
        self.efast_read(
            &format!("quota/doc-lib/{}", wire::segment(&target.root_id)),
            None,
        )
        .await
    }

    /// 读取个人回收站保留天数和管理员控制状态。
    /// # Errors
    /// 个人文档库、授权或响应无效时失败。
    pub async fn bhpan_recycle_retention(&self) -> Result<BhpanRecycleRetention> {
        let (root, binding) = self.bhpan_personal_bound().await?;
        self.guard_bhpan_read_binding(&binding)?;
        self.efast_read("recycle/getretentiondays", Some(json!({"docid":root.id})))
            .await
    }

    pub(super) async fn recycle_page(
        &self,
        start: usize,
        limit: usize,
    ) -> Result<(BhpanPage, Option<i64>)> {
        if limit == 0 {
            return Err(UbaaError::invalid_input("回收站每页数量必须大于零"));
        }
        let ((items, time), binding) = self
            .bhpan_call_bound_read(None, |mut rt, token, binding| {
                let binding = binding.clone();
                async move {
                    let root = self.bhpan_personal_item(&mut rt, &token, &binding).await?;
                    let body = json!({
                        "docid": root.id, "by": "time", "sort": "desc", "start": start, "limit": limit
                    });
                    let bytes = wire::api(
                        &mut rt, &token, HttpMethod::Post, &format!("{EFAST}/recycle/list"),
                        Some(body), None, false,
                    ).await?;
                    parse::directory_page(&bytes)
                }
            })
            .await?;
        if items.len() > limit {
            return Err(parse::invalid());
        }
        let page = self.bhpan_page(
            (items, binding),
            BhpanScope::Recycle,
            BhpanRootKind::Personal,
            None,
            None,
            "",
        )?;
        Ok((page, time))
    }

    /// 读取回收站首批一百项。
    /// # Errors
    /// 文档库或回收站响应无效时失败。
    pub async fn bhpan_recycle_list(&self) -> Result<BhpanPage> {
        self.bhpan_recycle().await
    }

    /// 按时间倒序读取回收站，目录和文件共同占用分页名额。
    /// # Errors
    /// 每页数量为零、文档库或响应无效时失败。
    pub async fn bhpan_recycle_list_page(
        &self,
        start: usize,
        limit: usize,
    ) -> Result<BhpanRecyclePage> {
        let (page, server_time) = self.recycle_page(start, limit).await?;
        Ok(BhpanRecyclePage {
            start,
            limit,
            server_time,
            has_more: page.items.len() == limit,
            items: page.items,
        })
    }

    /// 在已授权目录下按文件名搜索，并为命中项签发同一文档库的句柄。
    /// # Errors
    /// 关键字为空、范围或分页无效、响应不完整时失败。
    pub async fn bhpan_search(
        &self,
        keyword: &str,
        scope_folder: &str,
        start: usize,
        rows: usize,
    ) -> Result<BhpanSearchResult> {
        if keyword.trim().is_empty() || rows == 0 {
            return Err(UbaaError::invalid_input("请输入搜索词和正数页大小"));
        }
        let a = self.personal_target(scope_folder)?;
        a.folder()?;
        let body = json!({
            "keyword": keyword, "start": start, "rows": rows, "range": [format!("{}/*", a.item.id)],
            "dimension": ["basename"], "type": "doc", "quick_search": true,
            "model": "phrase", "delimiter": ""
        });
        let (bytes, binding) = self
            .bhpan_call_bound_read(None, |mut rt, token, _| {
                let body = body.clone();
                async move {
                    wire::api(
                        &mut rt,
                        &token,
                        HttpMethod::Post,
                        "/api/ecosearch/v1/file-search",
                        Some(body),
                        None,
                        false,
                    )
                    .await
                }
            })
            .await?;
        let search: Search = parse::json(&bytes)?;
        let mut entries = Vec::with_capacity(search.files.len());
        let mut paths = Vec::with_capacity(search.files.len());
        for hit in search.files {
            let name = format!("{}{}", hit.basename, hit.extension);
            if hit.doc_id.is_empty() || name.is_empty() || hit.size < -1 {
                return Err(parse::invalid());
            }
            entries.push(parse::Item {
                id: hit.doc_id,
                name,
                rev: None,
                kind: if hit.size == -1 {
                    BhpanItemKind::Folder
                } else {
                    BhpanItemKind::File
                },
                bytes: (hit.size >= 0).then_some(hit.size),
                created: Some(hit.created_at / 1_000_000),
                modified: Some(hit.modified_at / 1_000_000),
            });
            paths.push(hit.parent_path);
        }
        let page = self.bhpan_page(
            (entries, binding),
            a.scope,
            a.root_kind,
            Some(&a.root_id),
            None,
            "",
        )?;
        let items = page
            .items
            .into_iter()
            .zip(paths)
            .map(|(item, parent_path)| BhpanSearchHit { item, parent_path })
            .collect();
        Ok(BhpanSearchResult {
            items,
            hits: search.hits,
            next: search.next,
        })
    }

    /// 读取文件版本历史，保留上游的微秒时间。
    /// # Errors
    /// 目标不是个人文件、授权或版本无效时失败。
    pub async fn bhpan_file_revisions(&self, file_handle: &str) -> Result<Vec<BhpanFileRevision>> {
        let a = self.personal_target(file_handle)?;
        if a.item.kind != BhpanItemKind::File {
            return Err(UbaaError::invalid_input("请选择文件"));
        }
        let revisions: Vec<BhpanFileRevision> = self
            .efast_read("file/revisions", Some(json!({"docid":a.item.id})))
            .await?;
        if revisions.iter().any(|r| r.rev.is_empty()) {
            return Err(parse::invalid());
        }
        Ok(revisions)
    }
}
