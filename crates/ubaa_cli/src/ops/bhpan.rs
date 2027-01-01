//! 云盘路径按本次读取结果逐层解析，操作句柄留在当前客户端内。
use super::{Empty, OpError, OpRegistry, OpSuccess, OperationContext};
use crate::session::Binding;
use schemars::JsonSchema;
use serde::{Deserialize, Serialize};
use std::{path::PathBuf, sync::Arc};
use ubaa_core::facade::{
    BhpanCapability, BhpanDownloadPreparation, BhpanDupPolicy, BhpanFileVersion, BhpanItem,
    BhpanItemKind, BhpanListRange, BhpanPage, BhpanPermission, BhpanRootKind, BhpanScope,
    BhpanShare, BhpanShareSettings, BhpanSize, BhpanVersionUploadOutcome,
    BhpanWriteIntent as Intent, BhpanWriteReceipt, RecoveryTarget, Result, Routed, RoutedError,
    RoutedResult, SecretValue, UbaaClient, UbaaError,
    bhpan::{BhpanTransfer, BhpanUploadSource},
};

type Context = Arc<OperationContext>;
type Output<T> = std::result::Result<OpSuccess<T>, OpError>;

pub fn register(r: &mut OpRegistry) {
    define_op!(r;
        bhpan.login, ["bhpan", "login"], "激活云盘会话", Auth, false, None, login;
        bhpan.capabilities, ["bhpan", "capabilities"], "查询云盘功能支持情况", LocalRead, false, None, capabilities;
        bhpan.roots, ["bhpan", "roots"], "按分类列北航云盘文档库，按名称选库", SchoolRead, false, Some(RecoveryTarget::Bhpan), roots;
        bhpan.quota, ["bhpan","quota"], "查询个人或指定文档库的配额", SchoolRead, false, Some(RecoveryTarget::Bhpan), quota;
        bhpan.recycle.retention, ["bhpan","recycle","retention"], "查询回收站保留天数", SchoolRead, false, Some(RecoveryTarget::Bhpan), retention;
        bhpan.search, ["bhpan","search"], "在指定目录内按名称搜索", SchoolRead, false, Some(RecoveryTarget::Bhpan), search;
        bhpan.revisions, ["bhpan","revisions"], "查询文件版本历史", SchoolRead, false, Some(RecoveryTarget::Bhpan), revisions;
        bhpan.restore_revision, ["bhpan","restore-revision"], "恢复指定文件版本", SchoolWrite, true, None, restore_revision;
        bhpan.list, ["bhpan", "list"], "列云盘文件夹，检查 complete 和读取范围", SchoolRead, false, Some(RecoveryTarget::Bhpan), list;
        bhpan.stat, ["bhpan", "stat"], "查询对象信息、文件数和大小", SchoolRead, false, Some(RecoveryTarget::Bhpan), stat;
        bhpan.suggest_name, ["bhpan", "suggest-name"], "建议目录下可用的名称", SchoolRead, false, Some(RecoveryTarget::Bhpan), suggest_name;
        bhpan.mkdir, ["bhpan", "mkdir"], "在指定目录创建文件夹", SchoolWrite, false, None, mkdir;
        bhpan.rename, ["bhpan", "rename"], "重命名文件或文件夹", SchoolWrite, true, None, rename;
        bhpan.move, ["bhpan", "move"], "移动文件或文件夹", SchoolWrite, true, None, move_item;
        bhpan.copy, ["bhpan", "copy"], "复制文件或文件夹", SchoolWrite, false, None, copy;
        bhpan.delete, ["bhpan", "delete"], "移入云盘回收站，可查 recycle_list 定位", SchoolWrite, true, None, delete;
        bhpan.recycle.list, ["bhpan", "recycle", "list"], "列出回收站内容", SchoolRead, false, Some(RecoveryTarget::Bhpan), recycle_list;
        bhpan.recycle.restore, ["bhpan", "recycle", "restore"], "按唯一名称或定位值恢复回收站对象", SchoolWrite, false, None, restore;
        bhpan.recycle.delete_forever, ["bhpan", "recycle", "delete-forever"], "永久删除回收站指定对象，无法恢复", SchoolWrite, true, None, delete_forever;
        bhpan.share.history, ["bhpan", "share", "history"], "列出分享历史", SchoolRead, false, Some(RecoveryTarget::Bhpan), history;
        bhpan.share.records, ["bhpan", "share", "records"], "查询指定对象的分享记录", SchoolRead, false, Some(RecoveryTarget::Bhpan), records;
        bhpan.share.delivery, ["bhpan", "share", "delivery"], "按完整链接或唯一标题取分享信息，保护提取码", SchoolReadNoRetry, false, None, delivery;
        bhpan.share.create, ["bhpan", "share", "create"], "创建云盘分享，先核对对象、有效期和权限", SchoolWrite, false, None, share_create;
        bhpan.share.update, ["bhpan", "share", "update"], "按完整链接更新分享设置", SchoolWrite, true, None, update;
        bhpan.share.cancel, ["bhpan", "share", "cancel"], "按完整链接取消分享", SchoolWrite, true, None, cancel;
        bhpan.share.open, ["bhpan", "share", "open"], "打开分享并查看指定路径", SchoolReadNoRetry, false, None, open;
        bhpan.share.save, ["bhpan", "share", "save"], "将分享对象保存到指定目录", SchoolWrite, false, None, save;
        bhpan.upload, ["bhpan", "upload"], "上传本机文件到云盘或分享目录，重名默认失败", SchoolWrite, true, None, upload;
        bhpan.upload_version, ["bhpan","upload-version"], "上传本机文件并返回云盘登记的版本", SchoolWrite, false, None, upload_version;
        bhpan.upload_fast, ["bhpan", "upload-fast"], "尝试秒传本机文件", SchoolWrite, false, None, upload_fast;
        bhpan.download, ["bhpan", "download"], "下载云盘或分享文件，多项打包保存", SchoolReadNoRetry, false, None, download, writes_local;
        bhpan.download_prepare, ["bhpan", "download-prepare"], "查看云盘下载准备摘要，不保存文件", SchoolReadNoRetry, false, None, download_prepare;
        bhpan.version.show, ["bhpan", "version", "show"], "查询当前或指定的文件版本", SchoolRead, false, Some(RecoveryTarget::Bhpan), version_show;
        bhpan.version.download, ["bhpan", "version", "download"], "下载当前或指定的文件版本", SchoolReadNoRetry, false, None, version_download, writes_local;
    );
}

// 云盘的业务方法返回普通 Result，读取恢复需要保留本次 Core 选择的路线。
async fn routed<T>(client: &UbaaClient, work: impl Future<Output = Result<T>>) -> RoutedResult<T> {
    let resolution = client.resolve_bhpan_route()?.resolution;
    let data = Box::pin(work).await.map_err(|error| RoutedError {
        error,
        resolution: Some(resolution),
    })?;
    Ok(Routed { data, resolution })
}
async fn read<T, Fut>(ctx: Context, work: impl Fn(Arc<UbaaClient>) -> Fut + Sync) -> Output<T>
where
    Fut: Future<Output = Result<T>> + Send,
{
    let work = &work;
    ctx.run_routed_read(|client| async move { routed(&client, work(client.clone())).await })
        .await
}
async fn login(ctx: Context, _: Empty) -> Output<()> {
    let bound = ctx.bind_online(Binding::Read).await?;
    Ok(routed(&bound.client, bound.client.bhpan_login())
        .await?
        .into())
}

#[derive(Serialize, JsonSchema)]
#[serde(rename_all = "snake_case")]
enum Capability {
    Available,
    Unverified,
    Unavailable,
}
impl From<BhpanCapability> for Capability {
    fn from(value: BhpanCapability) -> Self {
        match value {
            BhpanCapability::Available => Self::Available,
            BhpanCapability::Unverified => Self::Unverified,
            BhpanCapability::Unavailable => Self::Unavailable,
        }
    }
}
#[derive(Serialize, JsonSchema)]
struct Capabilities {
    direct_metadata: Capability,
    fast_upload: Capability,
    webvpn: Capability,
    object_transfer: Capability,
    conditional_replace: Capability,
    limitations: Vec<String>,
}
async fn capabilities(ctx: Context, _: Empty) -> Output<Capabilities> {
    let v = ctx.client()?.bhpan_capabilities();
    Ok(OpSuccess::new(Capabilities {
        direct_metadata: v.direct_metadata.into(),
        fast_upload: v.fast_upload.into(),
        webvpn: v.webvpn.into(),
        object_transfer: v.object_transfer.into(),
        conditional_replace: v.conditional_replace.into(),
        limitations: v.limitations,
    }))
}

#[derive(Default, Clone, Copy, Deserialize, Serialize, JsonSchema)]
#[serde(rename_all = "lowercase", deny_unknown_fields)]
enum Root {
    #[default]
    Personal,
    All,
    Shared,
    Department,
    Group,
}
impl From<Root> for BhpanRootKind {
    fn from(v: Root) -> Self {
        match v {
            Root::Personal => Self::Personal,
            Root::All => Self::All,
            Root::Shared => Self::Shared,
            Root::Department => Self::Department,
            Root::Group => Self::Group,
        }
    }
}
#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
struct Library {
    /// 文档库分类，默认个人库。
    #[serde(default)]
    root: Root,
    /// 取 `bhpan_roots` 的文档库名称，操作时须能唯一定位。
    library: Option<String>,
}
fn unique<T>(items: impl IntoIterator<Item = T>) -> Result<T> {
    let mut it = items.into_iter();
    match (it.next(), it.next()) {
        (Some(item), None) => Ok(item),
        _ => Err(UbaaError::invalid_input(
            "本次读取范围内未找到唯一目标，请核对名称、路径或定位值",
        )),
    }
}
impl Library {
    async fn root(&self, client: &UbaaClient) -> Result<BhpanItem> {
        let page = if matches!(self.root, Root::Personal) && self.library.is_none() {
            client.bhpan_personal_root().await?
        } else {
            client.bhpan_roots(self.root.into()).await?
        };
        unique(
            page.items
                .into_iter()
                .filter(|item| self.library.as_ref().is_none_or(|name| *name == item.name)),
        )
    }
    async fn item(&self, client: &UbaaClient, path: &str) -> Result<BhpanItem> {
        descend(client, self.root(client).await?, path, false).await
    }
    async fn transfer_root(
        &self,
        client: &UbaaClient,
        link: Option<&str>,
        password: Option<&str>,
    ) -> Result<BhpanItem> {
        if let Some(link) = link {
            return shared_root(client, link, password).await;
        }
        if password.is_some() {
            return Err(UbaaError::invalid_input("分享密码需要对应的分享链接"));
        }
        self.root(client).await
    }
}
async fn shared_root(client: &UbaaClient, link: &str, password: Option<&str>) -> Result<BhpanItem> {
    let page = client
        .bhpan_open_share(link, password.map(SecretValue::new))
        .await?;
    unique(page.items)
}
async fn descend(
    client: &UbaaClient,
    mut item: BhpanItem,
    path: &str,
    complete: bool,
) -> Result<BhpanItem> {
    for part in validate_path(path)? {
        if item.kind != BhpanItemKind::Folder {
            return Err(UbaaError::invalid_input("路径中的对象不是目录"));
        }
        let children = if complete {
            client.bhpan_list_complete(&item.handle).await?
        } else {
            client.bhpan_list(&item.handle).await?.items
        };
        item = unique(children.into_iter().filter(|v| v.name == part))?;
    }
    Ok(item)
}
fn validate_path(path: &str) -> Result<Vec<&str>> {
    if !path.starts_with('/') || path.contains(['\\', '\0', '\r', '\n']) {
        return Err(UbaaError::invalid_input("云盘路径需要以 / 开头"));
    }
    let parts: Vec<_> = path.split('/').skip(1).filter(|s| !s.is_empty()).collect();
    for part in &parts {
        UbaaClient::validate_bhpan_name(part)?;
    }
    Ok(parts)
}

/// 可跨进程查询的定位值，不包含 Core 操作句柄。
#[derive(Serialize, JsonSchema)]
struct BhpanEntry {
    locator: String,
    name: String,
    kind: BhpanItemKind,
    scope: BhpanScope,
    bytes: Option<i64>,
    created_at: Option<i64>,
    modified_at: Option<i64>,
}
fn entry(client: &UbaaClient, item: BhpanItem) -> Result<BhpanEntry> {
    Ok(BhpanEntry {
        locator: client.bhpan_item_locator(&item.handle)?,
        name: item.name,
        kind: item.kind,
        scope: item.scope,
        bytes: item.bytes,
        created_at: item.created_at,
        modified_at: item.modified_at,
    })
}
#[derive(Serialize, JsonSchema)]
struct Entries {
    items: Vec<BhpanEntry>,
    range: Option<BhpanListRange>,
    complete: bool,
}
impl Entries {
    fn new(
        client: &UbaaClient,
        items: Vec<BhpanItem>,
        range: Option<BhpanListRange>,
    ) -> Result<Self> {
        Ok(Self {
            items: items
                .into_iter()
                .map(|v| entry(client, v))
                .collect::<Result<_>>()?,
            range,
            complete: range.is_none(),
        })
    }
    fn page(client: &UbaaClient, page: BhpanPage) -> Result<Self> {
        Self::new(client, page.items, Some(page.range))
    }
}
async fn roots(ctx: Context, input: Library) -> Output<Entries> {
    let input = &input;
    read(ctx, |c| async move {
        let mut page = c.bhpan_roots(input.root.into()).await?;
        if let Some(name) = &input.library {
            page.items.retain(|v| v.name == *name);
        }
        Entries::page(&c, page)
    })
    .await
}
fn slash() -> String {
    "/".into()
}
#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
struct List {
    #[serde(flatten)]
    library: Library,
    /// 以 / 开头的目录路径，默认根目录。
    #[serde(default = "slash")]
    path: String,
    /// 读取完整分页，目录较大时按需开启。
    #[serde(default)]
    complete: bool,
}
async fn list(ctx: Context, input: List) -> Output<Entries> {
    let input = &input;
    read(ctx, |c| async move {
        let root = input.library.root(&c).await?;
        let parent = descend(&c, root, &input.path, input.complete).await?;
        if input.complete {
            Entries::new(&c, c.bhpan_list_complete(&parent.handle).await?, None)
        } else {
            Entries::page(&c, c.bhpan_list(&parent.handle).await?)
        }
    })
    .await
}

#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
struct Path {
    #[serde(flatten)]
    library: Library,
    /// 文档库内以 / 开头的路径，逐级匹配名称。
    path: String,
}
#[derive(Serialize, JsonSchema)]
struct Stat {
    item: BhpanEntry,
    size: BhpanSize,
}
async fn stat(ctx: Context, input: Path) -> Output<Stat> {
    let input = &input;
    read(ctx, |c| async move {
        let item = input.library.item(&c, &input.path).await?;
        let size = c.bhpan_size(&item.handle).await?;
        Ok(Stat {
            item: entry(&c, item)?,
            size,
        })
    })
    .await
}
#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
struct Named {
    #[serde(flatten)]
    library: Library,
    /// 以 / 开头的父目录路径。
    parent: String,
    /// 单个名称，不含路径分隔符。
    name: String,
}
#[derive(Serialize, JsonSchema)]
struct Suggestion {
    name: String,
}
async fn suggest_name(ctx: Context, input: Named) -> Output<Suggestion> {
    let input = &input;
    read(ctx, |c| async move {
        let parent = input.library.item(&c, &input.parent).await?;
        Ok(Suggestion {
            name: c.bhpan_suggest_name(&parent.handle, &input.name).await?,
        })
    })
    .await
}

#[derive(Serialize, JsonSchema)]
struct Receipt {
    item: Option<BhpanEntry>,
    share: Option<Share>,
}
async fn receipt(c: &UbaaClient, value: BhpanWriteReceipt) -> Result<Receipt> {
    let item = value.item.map(|v| entry(c, v)).transpose()?;
    let share = match value.share {
        Some(v) => Some(share_entry(c, v).await?),
        None => None,
    };
    Ok(Receipt { item, share })
}
async fn write<Fut>(ctx: Context, prepare: impl FnOnce(Arc<UbaaClient>) -> Fut) -> Output<Receipt>
where
    Fut: Future<Output = Result<Intent>>,
{
    ctx.run_routed_write(|c| async move {
        routed(&c, async {
            let intent = prepare(c.clone()).await?;
            let value = Box::pin(c.bhpan_execute_write(intent)).await?;
            receipt(&c, value).await
        })
        .await
    })
    .await
}
async fn mkdir(ctx: Context, input: Named) -> Output<Receipt> {
    write(ctx, |c| async move {
        let parent = input.library.item(&c, &input.parent).await?.handle;
        Ok(Intent::CreateFolder {
            parent,
            name: input.name,
        })
    })
    .await
}
#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
struct Rename {
    #[serde(flatten)]
    library: Library,
    /// 文档库内以 / 开头的路径，逐级匹配名称。
    path: String,
    /// 新名称，不含路径分隔符。
    name: String,
}
async fn rename(ctx: Context, input: Rename) -> Output<Receipt> {
    write(ctx, |c| async move {
        let item = input.library.item(&c, &input.path).await?.handle;
        Ok(Intent::Rename {
            item,
            name: input.name,
        })
    })
    .await
}
#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
struct Relocate {
    #[serde(flatten)]
    library: Library,
    /// 文档库内以 / 开头的路径，逐级匹配名称。
    path: String,
    /// 目标文档库内的目录路径，以 / 开头。
    destination: String,
    /// 目标库分类，跨库时指定。
    destination_root: Option<Root>,
    /// 目标文档库名称，两项目标库参数都省略时沿用源库。
    destination_library: Option<String>,
}
async fn relocate(ctx: Context, input: Relocate, moving: bool) -> Output<Receipt> {
    write(ctx, |c| async move {
        let root = input.library.root(&c).await?;
        let item = descend(&c, root.clone(), &input.path, false).await?.handle;
        let destination_root =
            if input.destination_root.is_some() || input.destination_library.is_some() {
                Library {
                    root: input.destination_root.unwrap_or(Root::All),
                    library: input.destination_library,
                }
                .root(&c)
                .await?
            } else {
                root
            };
        let destination = descend(&c, destination_root, &input.destination, false)
            .await?
            .handle;
        Ok(if moving {
            Intent::Move { item, destination }
        } else {
            Intent::Copy { item, destination }
        })
    })
    .await
}
async fn move_item(ctx: Context, input: Relocate) -> Output<Receipt> {
    relocate(ctx, input, true).await
}
async fn copy(ctx: Context, input: Relocate) -> Output<Receipt> {
    relocate(ctx, input, false).await
}
async fn delete(ctx: Context, input: Path) -> Output<Receipt> {
    write(ctx, |c| async move {
        let item = input.library.item(&c, &input.path).await?.handle;
        Ok(Intent::Recycle { item })
    })
    .await
}
#[derive(Serialize, JsonSchema)]
struct Quota {
    allocated: i64,
    used: i64,
}
async fn quota(ctx: Context, input: Library) -> Output<Quota> {
    let input = &input;
    read(ctx, |c| async move {
        let q = if input.library.is_some() {
            c.bhpan_doc_lib_quota(&input.root(&c).await?.handle).await?
        } else {
            c.bhpan_quota().await?
        };
        Ok(Quota {
            allocated: q.allocated,
            used: q.used,
        })
    })
    .await
}

#[derive(Serialize, JsonSchema)]
struct Retention {
    admincontrol: bool,
    days: i64,
}
async fn retention(ctx: Context, _: Empty) -> Output<Retention> {
    read(ctx, |c| async move {
        let r = c.bhpan_recycle_retention().await?;
        Ok(Retention {
            admincontrol: r.admincontrol,
            days: r.days,
        })
    })
    .await
}

#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
struct Search {
    #[serde(flatten)]
    library: Library,
    keyword: String,
    #[serde(default = "slash")]
    scope: String,
    #[serde(default)]
    start: usize,
    rows: Option<usize>,
}
#[derive(Serialize, JsonSchema)]
struct Hit {
    #[serde(flatten)]
    item: BhpanEntry,
    parent_path: Option<String>,
}
#[derive(Serialize, JsonSchema)]
struct SearchPage {
    items: Vec<Hit>,
    hits: u64,
    next: serde_json::Value,
}
async fn search(ctx: Context, input: Search) -> Output<SearchPage> {
    let input = &input;
    read(ctx, |c| async move {
        let scope = input.library.item(&c, &input.scope).await?;
        let page = c
            .bhpan_search(
                &input.keyword,
                &scope.handle,
                input.start,
                input.rows.unwrap_or(100),
            )
            .await?;
        let items = page
            .items
            .into_iter()
            .map(|h| {
                Ok(Hit {
                    item: entry(&c, h.item)?,
                    parent_path: h.parent_path,
                })
            })
            .collect::<Result<_>>()?;
        Ok(SearchPage {
            items,
            hits: page.hits,
            next: page.next,
        })
    })
    .await
}

#[derive(Serialize, JsonSchema)]
struct Revision {
    rev: String,
    name: String,
    size: u64,
    modified: i64,
    client_mtime: i64,
    editor: serde_json::Value,
}
async fn revisions(ctx: Context, input: Path) -> Output<Vec<Revision>> {
    let input = &input;
    read(ctx, |c| async move {
        let file = input.library.item(&c, &input.path).await?;
        Ok(c.bhpan_file_revisions(&file.handle)
            .await?
            .into_iter()
            .map(|r| Revision {
                rev: r.rev,
                name: r.name,
                size: r.size,
                modified: r.modified,
                client_mtime: r.client_mtime,
                editor: r.editor,
            })
            .collect())
    })
    .await
}

#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
struct RestoreRevision {
    #[serde(flatten)]
    library: Library,
    path: String,
    rev: String,
}
async fn restore_revision(ctx: Context, input: RestoreRevision) -> Output<Receipt> {
    write(ctx, |c| async move {
        let item = input.library.item(&c, &input.path).await?.handle;
        Ok(Intent::RestoreRevision {
            item,
            rev: input.rev,
        })
    })
    .await
}

#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
struct Pagination {
    start: Option<usize>,
    limit: Option<usize>,
}
#[derive(Serialize, JsonSchema)]
struct RecyclePage {
    #[serde(flatten)]
    entries: Entries,
    #[serde(flatten, skip_serializing_if = "Option::is_none")]
    pagination: Option<PageInfo>,
}
#[derive(Serialize, JsonSchema)]
struct PageInfo {
    start: usize,
    limit: usize,
    has_more: bool,
    server_time: Option<i64>,
}
async fn recycle_list(ctx: Context, input: Pagination) -> Output<RecyclePage> {
    read(ctx, |c| async move {
        if input.start.is_none() && input.limit.is_none() {
            return Ok(RecyclePage {
                entries: Entries::page(&c, c.bhpan_recycle().await?)?,
                pagination: None,
            });
        }
        let page = c
            .bhpan_recycle_list_page(input.start.unwrap_or(0), input.limit.unwrap_or(100))
            .await?;
        let mut entries = Entries::new(&c, page.items, Some(BhpanListRange::Unknown))?;
        entries.complete = page.start == 0 && !page.has_more;
        Ok(RecyclePage {
            entries,
            pagination: Some(PageInfo {
                start: page.start,
                limit: page.limit,
                has_more: page.has_more,
                server_time: page.server_time,
            }),
        })
    })
    .await
}
#[derive(Default, Deserialize, Serialize, JsonSchema)]
#[serde(rename_all = "lowercase")]
enum RestorePolicy {
    #[default]
    Fail,
    Rename,
}
#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
struct Restore {
    #[serde(flatten)]
    target: Selector,
    #[serde(default)]
    ondup: RestorePolicy,
}
#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
struct Selector {
    /// 取回收站条目的 `locator` 或唯一名称。
    selector: String,
}
async fn recycle(ctx: Context, input: Selector, restore: Option<RestorePolicy>) -> Output<Receipt> {
    write(ctx, |c| async move {
        let mut matched = Vec::new();
        for item in c.bhpan_recycle().await?.items {
            if item.scope == BhpanScope::Recycle
                && (item.name == input.selector
                    || c.bhpan_item_locator(&item.handle)? == input.selector)
            {
                matched.push(item.handle);
            }
        }
        let item = unique(matched)?;
        Ok(match restore {
            None => Intent::DeleteForever { item },
            Some(RestorePolicy::Fail) => Intent::Restore { item },
            Some(RestorePolicy::Rename) => Intent::RestoreWithPolicy {
                item,
                policy: BhpanDupPolicy::Rename,
            },
        })
    })
    .await
}
async fn restore(ctx: Context, input: Restore) -> Output<Receipt> {
    recycle(ctx, input.target, Some(input.ondup)).await
}
async fn delete_forever(ctx: Context, input: Selector) -> Output<Receipt> {
    recycle(ctx, input, None).await
}

#[derive(Serialize, JsonSchema)]
struct Share {
    link: String,
    title: String,
    item_kind: Option<BhpanItemKind>,
    expires_at: String,
    password_required: bool,
    limited_times: i64,
    permissions: Vec<BhpanPermission>,
    can_update: bool,
}
impl Share {
    fn new(link: String, v: BhpanShare) -> Self {
        Self {
            link,
            title: v.title,
            item_kind: v.item_kind,
            expires_at: v.expires_at,
            password_required: v.password_required,
            limited_times: v.limited_times,
            permissions: v.permissions,
            can_update: v.can_update,
        }
    }
}
async fn share_entry(c: &UbaaClient, v: BhpanShare) -> Result<Share> {
    Ok(Share::new(c.bhpan_share_link(&v.handle).await?, v))
}
async fn shares(c: &UbaaClient, values: Vec<BhpanShare>) -> Result<Vec<Share>> {
    let mut out = Vec::new();
    for v in values {
        out.push(share_entry(c, v).await?);
    }
    Ok(out)
}
async fn history(ctx: Context, _: Empty) -> Output<Vec<Share>> {
    read(ctx, |c| async move {
        shares(&c, c.bhpan_share_history().await?).await
    })
    .await
}
async fn records(ctx: Context, input: Path) -> Output<Vec<Share>> {
    let input = &input;
    read(ctx, |c| async move {
        let item = input.library.item(&c, &input.path).await?;
        shares(&c, c.bhpan_share_records(&item.handle).await?).await
    })
    .await
}
async fn share_target(c: &UbaaClient, selector: &str, allow_title: bool) -> Result<BhpanShare> {
    if !allow_title {
        UbaaClient::validate_bhpan_share_link(selector, true)?;
    }
    let mut matched = Vec::new();
    for share in c.bhpan_share_history().await? {
        if (allow_title && share.title == selector)
            || c.bhpan_share_link(&share.handle).await? == selector
        {
            matched.push(share);
        }
    }
    unique(matched)
}
#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
struct DeliveryInput {
    /// 完整链接，与 selector 二选一。
    link: Option<String>,
    /// 分享历史中唯一的标题或完整链接。
    selector: Option<String>,
}
#[derive(Serialize, JsonSchema)]
struct Delivery {
    #[serde(flatten)]
    share: Share,
    extract_code: Option<String>,
}
async fn delivery(ctx: Context, input: DeliveryInput) -> Output<Delivery> {
    let (selector, allow_title) = match (input.link.as_deref(), input.selector.as_deref()) {
        (Some(link), None) => (link, false),
        (None, Some(selector)) => (selector, true),
        _ => {
            return Err(OpError::invalid(
                "请指定分享链接或唯一选择条件，两者只填一项",
            ));
        }
    };
    read(ctx, |c| async move {
        let target = share_target(&c, selector, allow_title).await?;
        let value = c.bhpan_share_delivery(&target.handle).await?;
        Ok(Delivery {
            share: Share::new(value.link, target),
            extract_code: value.extract_code,
        })
    })
    .await
}
const fn unlimited() -> i64 {
    BhpanShareSettings::UNLIMITED_TIMES
}
#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
struct Settings {
    /// 非空分享标题。
    title: String,
    /// 到期时间，带时区偏移的 RFC 3339。
    expires_at: String,
    /// 新提取码，与 `keep_password` 互斥。
    password: Option<String>,
    /// 仅更新时可保留原提取码。
    #[serde(default)]
    keep_password: bool,
    /// 允许访问的次数，正数或 -1 不限。
    #[serde(default = "unlimited")]
    limited_times: i64,
    /// 至少选一项分享权限。
    permissions: Vec<BhpanPermission>,
}
impl Settings {
    fn settings(self, update: bool) -> Result<BhpanShareSettings> {
        if self.keep_password && (!update || self.password.is_some()) {
            return Err(UbaaError::invalid_input(
                "仅在更新分享且未指定新密码时可保留原密码",
            ));
        }
        Ok(BhpanShareSettings {
            title: self.title,
            expires_at: self.expires_at,
            password: SecretValue::new(self.password.unwrap_or_default()),
            keep_password: self.keep_password,
            limited_times: self.limited_times,
            permissions: self.permissions,
        })
    }
}
#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
struct CreateShare {
    #[serde(flatten)]
    library: Library,
    /// 文档库内以 / 开头的路径，逐级匹配名称。
    path: String,
    /// 分享的有效期、访问限制和权限。
    settings: Settings,
}
async fn share_create(ctx: Context, input: CreateShare) -> Output<Receipt> {
    write(ctx, |c| async move {
        let settings = input.settings.settings(false)?;
        let item = input.library.item(&c, &input.path).await?.handle;
        Ok(Intent::CreateShare { item, settings })
    })
    .await
}
#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
struct UpdateShare {
    /// 完整分享链接。
    link: String,
    /// 核对权限及是否保留原提取码。
    settings: Settings,
}
async fn update(ctx: Context, input: UpdateShare) -> Output<Receipt> {
    write(ctx, |c| async move {
        let settings = input.settings.settings(true)?;
        let share = share_target(&c, &input.link, false).await?.handle;
        Ok(Intent::UpdateShare { share, settings })
    })
    .await
}
#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
struct Link {
    /// 完整分享链接。
    link: String,
}
async fn cancel(ctx: Context, input: Link) -> Output<Receipt> {
    write(ctx, |c| async move {
        let share = share_target(&c, &input.link, false).await?.handle;
        Ok(Intent::CancelShare { share })
    })
    .await
}
#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
struct Open {
    /// 完整分享链接。
    link: String,
    /// 该分享的提取码（如有）。
    password: Option<String>,
    /// 分享内以 / 开头的路径，默认分享根目录。
    #[serde(default = "slash")]
    path: String,
}
async fn open(ctx: Context, input: Open) -> Output<Entries> {
    let input = &input;
    read(ctx, |c| async move {
        let root = shared_root(&c, &input.link, input.password.as_deref()).await?;
        let item = descend(&c, root, &input.path, false).await?;
        if item.kind == BhpanItemKind::Folder {
            Entries::page(&c, c.bhpan_list(&item.handle).await?)
        } else {
            Entries::new(&c, vec![item], Some(BhpanListRange::Unknown))
        }
    })
    .await
}
#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
struct Save {
    #[serde(flatten)]
    library: Library,
    /// 完整分享链接。
    link: String,
    /// 该分享的提取码（如有）。
    password: Option<String>,
    /// 分享内以 / 开头的路径，默认分享根目录。
    #[serde(default = "slash")]
    path: String,
    /// 保存到自己文档库内的目录路径，以 / 开头。
    destination: String,
}
async fn save(ctx: Context, input: Save) -> Output<Receipt> {
    write(ctx, |c| async move {
        let root = shared_root(&c, &input.link, input.password.as_deref()).await?;
        let item = descend(&c, root, &input.path, false).await?.handle;
        let destination = input.library.item(&c, &input.destination).await?.handle;
        Ok(Intent::Copy { item, destination })
    })
    .await
}

#[derive(Default)]
struct Transfer(BhpanTransfer);
impl Drop for Transfer {
    fn drop(&mut self) {
        self.0.cancel();
    }
}

#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
struct Upload {
    #[serde(default)]
    ondup: UploadPolicy,
    #[serde(flatten)]
    library: Library,
    /// 以 / 开头的目标目录路径。
    parent: String,
    /// 要上传的本机文件路径。
    file: PathBuf,
    /// 目标文件名，不含路径分隔符。
    name: String,
    /// 操作分享目录时填完整链接，路径相对分享根目录。
    share_link: Option<String>,
    /// 仅配合 `share_link` 传入提取码。
    password: Option<String>,
}
#[derive(Default, Deserialize, Serialize, JsonSchema)]
#[serde(rename_all = "lowercase")]
enum UploadPolicy {
    #[default]
    Fail,
    Rename,
    Overwrite,
}
async fn upload(ctx: Context, input: Upload) -> Output<Receipt> {
    let source = BhpanUploadSource::capture(input.file)?;
    ctx.run_routed_write(|c| async move {
        routed(&c, async {
            let root = input
                .library
                .transfer_root(&c, input.share_link.as_deref(), input.password.as_deref())
                .await?;
            let parent = descend(&c, root, &input.parent, false).await?;
            let transfer = Transfer::default();
            let value = Box::pin(c.bhpan_upload_file_with_policy(
                &parent.handle,
                source,
                &input.name,
                transfer.0.clone(),
                match input.ondup {
                    UploadPolicy::Fail => BhpanDupPolicy::Fail,
                    UploadPolicy::Rename => BhpanDupPolicy::Rename,
                    UploadPolicy::Overwrite => BhpanDupPolicy::Overwrite,
                },
            ))
            .await?;
            receipt(&c, value).await
        })
        .await
    })
    .await
}
#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
struct LibraryUpload {
    #[serde(flatten)]
    library: Library,
    /// 以 / 开头的目标目录路径。
    parent: String,
    /// 要上传的本机文件路径。
    file: PathBuf,
    /// 目标文件名，不含路径分隔符。
    name: String,
}
#[derive(Serialize, JsonSchema)]
#[serde(tag = "status", rename_all = "snake_case")]
enum VersionUpload {
    Committed { version: Version },
    OutcomeUnknown { version: Option<Version> },
}
async fn upload_version(ctx: Context, input: LibraryUpload) -> Output<VersionUpload> {
    let source = BhpanUploadSource::capture(input.file)?;
    let result = ctx
        .run_routed_write(|c| async move {
            routed(&c, async {
                let parent = input.library.item(&c, &input.parent).await?;
                let transfer = Transfer::default();
                let prepared = Box::pin(c.bhpan_prepare_upload(
                    &parent.handle,
                    source,
                    &input.name,
                    transfer.0.clone(),
                ))
                .await?;
                Box::pin(c.bhpan_commit_upload_version(&prepared.handle)).await
            })
            .await
        })
        .await?;
    let mut output = result.map(|outcome| match outcome {
        BhpanVersionUploadOutcome::Committed { version } => VersionUpload::Committed {
            version: version.into(),
        },
        BhpanVersionUploadOutcome::OutcomeUnknown { version } => VersionUpload::OutcomeUnknown {
            version: version.map(Into::into),
        },
    });
    if matches!(output.data, VersionUpload::OutcomeUnknown { .. }) {
        output.partial_error =
            Some(UbaaError::outcome_unknown("云盘版本登记结果未知，请先核对文件版本").into());
    }
    Ok(output)
}

async fn upload_fast(ctx: Context, input: LibraryUpload) -> Output<Receipt> {
    let source = BhpanUploadSource::capture(input.file)?;
    ctx.run_routed_write(|c| async move {
        routed(&c, async {
            let parent = input.library.item(&c, &input.parent).await?;
            let transfer = Transfer::default();
            let prepared = Box::pin(c.bhpan_prepare_fast_upload(
                &parent.handle,
                source,
                &input.name,
                transfer.0.clone(),
            ))
            .await?;
            let value = Box::pin(c.bhpan_commit_write(&prepared.handle)).await?;
            receipt(&c, value).await
        })
        .await
    })
    .await
}
fn download_name() -> String {
    "download".into()
}
#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
struct Download {
    #[serde(flatten)]
    library: Library,
    /// 待下载的路径列表，每项以 / 开头。
    paths: Vec<String>,
    /// 下载任务使用的文件名。
    #[serde(default = "download_name")]
    name: String,
    /// 操作分享目录时填完整链接，路径相对分享根目录。
    share_link: Option<String>,
    /// 仅配合 `share_link` 传入提取码。
    password: Option<String>,
    /// 本机目标文件路径。
    output_path: PathBuf,
    /// 允许覆盖已有文件。
    #[serde(default)]
    overwrite: bool,
}
#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
struct Prepare {
    #[serde(flatten)]
    library: Library,
    /// 待下载的路径列表，每项以 / 开头。
    paths: Vec<String>,
    /// 下载任务使用的文件名。
    #[serde(default = "download_name")]
    name: String,
}
async fn handles(c: &UbaaClient, root: &BhpanItem, paths: &[String]) -> Result<Vec<String>> {
    let mut out = Vec::new();
    for path in paths {
        out.push(descend(c, root.clone(), path, false).await?.handle);
    }
    Ok(out)
}
#[derive(Serialize, JsonSchema)]
struct Downloaded {
    output_path: PathBuf,
    bytes: i64,
    batch: bool,
}
async fn download(ctx: Context, input: Download) -> Output<Downloaded> {
    let input = &input;
    read(ctx, |c| async move {
        let root = input
            .library
            .transfer_root(&c, input.share_link.as_deref(), input.password.as_deref())
            .await?;
        let handles = handles(&c, &root, &input.paths).await?;
        let transfer = Transfer::default();
        let value = Box::pin(c.bhpan_download(
            &handles,
            &input.name,
            input.output_path.clone(),
            input.overwrite,
            transfer.0.clone(),
        ))
        .await?;
        Ok(Downloaded {
            output_path: input.output_path.clone(),
            bytes: value.bytes,
            batch: value.batch,
        })
    })
    .await
}
async fn download_prepare(ctx: Context, input: Prepare) -> Output<BhpanDownloadPreparation> {
    let input = &input;
    read(ctx, |c| async move {
        let root = input.library.root(&c).await?;
        let handles = handles(&c, &root, &input.paths).await?;
        c.bhpan_download_preparation(&handles, &input.name).await
    })
    .await
}

#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
struct VersionInput {
    #[serde(flatten)]
    library: Library,
    /// 文档库内以 / 开头的路径，逐级匹配名称。
    path: String,
    /// 云盘版本标识，省略取当前版本。
    revision: Option<String>,
}
impl VersionInput {
    async fn resolve(&self, c: &UbaaClient) -> Result<BhpanFileVersion> {
        let item = self.library.item(c, &self.path).await?;
        c.bhpan_file_version(&item.handle, self.revision.as_deref())
            .await
    }
}
#[derive(Serialize, JsonSchema)]
struct Version {
    docid: String,
    rev: String,
    name: String,
    bytes: i64,
}
impl From<BhpanFileVersion> for Version {
    fn from(v: BhpanFileVersion) -> Self {
        Self {
            docid: v.docid,
            rev: v.rev,
            name: v.name,
            bytes: v.bytes,
        }
    }
}
async fn version_show(ctx: Context, input: VersionInput) -> Output<Version> {
    let input = &input;
    read(
        ctx,
        |c| async move { input.resolve(&c).await.map(Into::into) },
    )
    .await
}
#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
struct VersionDownload {
    #[serde(flatten)]
    library: Library,
    /// 文档库内以 / 开头的路径，逐级匹配名称。
    path: String,
    /// 云盘版本标识，省略取当前版本。
    revision: Option<String>,
    /// 本机目标文件路径。
    output_path: PathBuf,
    /// 允许覆盖已有文件。
    #[serde(default)]
    overwrite: bool,
}
#[derive(Serialize, JsonSchema)]
struct VersionDownloaded {
    version: Version,
    download: Downloaded,
}
async fn version_download(ctx: Context, input: VersionDownload) -> Output<VersionDownloaded> {
    let target = VersionInput {
        library: input.library,
        path: input.path,
        revision: input.revision,
    };
    let target = &target;
    let output_path = &input.output_path;
    read(ctx, |c| async move {
        let version = target.resolve(&c).await?;
        let transfer = Transfer::default();
        let value = Box::pin(c.bhpan_download_file_version(
            &version,
            output_path.clone(),
            input.overwrite,
            transfer.0.clone(),
        ))
        .await?;
        Ok(VersionDownloaded {
            version: value.version.into(),
            download: Downloaded {
                output_path: output_path.clone(),
                bytes: value.download.bytes,
                batch: value.download.batch,
            },
        })
    })
    .await
}

#[test]
fn 云盘目录可按文档库完整列举且分享交付不恢复重试() {
    use serde_json::json;
    let spec = super::find_by_id("bhpan.list").unwrap();
    let schema = jsonschema::validator_for(&(spec.input_schema)()).unwrap();
    assert!(schema.is_valid(&json!({"root":"group","library":"资料","path":"/","complete":true})));
    assert!(!schema.is_valid(&json!({"root":"unknown","path":"/"})));
    let delivery = super::find_by_id("bhpan.share.delivery").unwrap();
    assert_eq!(delivery.kind, super::OpKind::SchoolReadNoRetry);
    assert!(delivery.recovery_target.is_none());
}

#[test]
fn 下载版本可按库和路径定位且拒绝额外字段() {
    use serde_json::json;
    let mut args = json!({"path":"/资料","library":"文档","revision":"v1","output_path":"file"});
    let schema = jsonschema::validator_for(&(super::find_by_id("bhpan.version.download")
        .unwrap()
        .input_schema)())
    .unwrap();
    assert!(schema.is_valid(&args));
    assert!(serde_json::from_value::<VersionDownload>(args.clone()).is_ok());
    args["extra"] = json!(1);
    assert!(!schema.is_valid(&args));
    assert!(serde_json::from_value::<VersionDownload>(args).is_err());
}
