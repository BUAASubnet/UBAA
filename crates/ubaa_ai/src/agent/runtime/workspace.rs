use super::{
    AgentBinding, AgentSession, LocalFileInput, LocalObject, OpaqueLocal, RefKind, RefRecord,
    TurnContext, unique,
};
use crate::{
    AiError,
    agent::{
        document::{DocumentExtractor, ParsedDocument},
        protocol::{ErrorCode, ToolError},
        tools::web,
    },
};
use serde_json::{Value, json};
use std::{
    collections::{HashMap, HashSet, VecDeque},
    fs,
    path::{Path, PathBuf},
    sync::{Arc, Mutex},
};
use ubaa_core::facade::bhpan::BhpanTransfer;
use ubaa_tools::backend::{CampusFacts, FileEntry, FilesScope, FilesView, ReadError, ReadQuery};

const BUDGET: u64 = 512 << 20;

#[derive(Clone, Debug)]
pub struct DeliveryEntry {
    pub delivery_id: String,
    pub name: String,
    pub source_label: String,
    pub size_bytes: Option<u64>,
    pub size_text: Option<String>,
    pub is_folder: bool,
    pub can_batch_zip: bool,
}
pub struct FileDeliveryCard {
    pub items: Vec<DeliveryEntry>,
}
pub struct DownloadedFileReceipt {
    pub bytes: u64,
    pub batch: bool,
}

pub(crate) enum FileSource {
    MailAttachment {
        target: ubaa_core::facade::MailTarget,
        binding_epoch: i64,
        attachment_index: u32,
        filename: String,
        content_type: String,
        size_bytes: u32,
    },
    Local {
        path: PathBuf,
        name: String,
        size: u64,
    },
    Generated {
        path: PathBuf,
        name: String,
        size: u64,
        label: &'static str,
    },
    Bhpan(Box<FileEntry>),
    Spoc(Box<FileEntry>),
    CloudPrintScan(Box<FileEntry>),
    RemoteUrl {
        url: String,
        name: String,
        via_campus: bool,
        size: Option<u64>,
    },
}
impl FileSource {
    pub fn local(path: PathBuf, name: String) -> Result<Self, ToolError> {
        let meta = fs::File::open(&path)
            .and_then(|f| f.metadata())
            .map_err(|_| ToolError::new(ErrorCode::InvalidArgs, "无法读取本地文件"))?;
        if !meta.is_file() || meta.len() == 0 || !valid_name(&name) {
            return Err(ToolError::new(
                ErrorCode::InvalidArgs,
                "请选择名称有效的非空文件",
            ));
        }
        Ok(Self::Local {
            path,
            name,
            size: meta.len(),
        })
    }
    pub fn name(&self) -> &str {
        match self {
            Self::MailAttachment { filename, .. } => filename,
            Self::Local { name, .. }
            | Self::Generated { name, .. }
            | Self::RemoteUrl { name, .. } => name,
            Self::Bhpan(e) | Self::Spoc(e) | Self::CloudPrintScan(e) => &e.name,
        }
    }
    pub fn size(&self) -> Option<u64> {
        match self {
            Self::Local { size, .. } | Self::Generated { size, .. } => Some(*size),
            Self::MailAttachment { size_bytes, .. } => Some(u64::from(*size_bytes)),
            Self::RemoteUrl { size, .. } => *size,
            Self::Bhpan(e) | Self::Spoc(e) | Self::CloudPrintScan(e) => {
                e.size.as_ref()?.parse().ok()
            }
        }
    }
    pub fn label(&self) -> &'static str {
        match self {
            Self::MailAttachment { .. } => "邮件附件",
            Self::Local { .. } => "本地文件",
            Self::Generated { label, .. } => label,
            Self::Bhpan(_) => "北航云盘",
            Self::Spoc(e) => match e.view {
                FilesView::AssignmentAttachment => "SPOC 作业附件",
                FilesView::AssignmentSubmission => "SPOC 已提交文件",
                _ => "SPOC 课件",
            },
            Self::CloudPrintScan(_) => "图书馆扫描件",
            Self::RemoteUrl {
                via_campus: true, ..
            } => "校园网页链接",
            Self::RemoteUrl { .. } => "网页链接",
        }
    }
    fn check_binding(&self, binding: &AgentBinding) -> Result<(), ToolError> {
        if let Self::MailAttachment { binding_epoch, .. } = self {
            binding.check_mail(*binding_epoch)?;
        }
        Ok(())
    }
    pub fn folder(&self) -> bool {
        matches!(self, Self::Bhpan(e) if e.folder)
    }
}
pub(crate) fn valid_name(name: &str) -> bool {
    !matches!(name.trim(), "" | "." | "..") && !name.contains(['/', '\\', '\0', '\n', '\r'])
}

pub(crate) struct WorkspaceFile {
    pub source: FileSource,
    key: String,
    gate: tokio::sync::Mutex<()>,
}

struct DeliveryRecord {
    entry: DeliveryEntry,
    file: Arc<WorkspaceFile>,
}
#[derive(Default)]
struct Index {
    files: HashMap<String, Arc<WorkspaceFile>>,
    deliveries: HashMap<String, DeliveryRecord>,
    cache: VecDeque<(String, Arc<CachedFile>)>,
}
#[derive(Default)]
pub(super) struct FileWorkspace {
    directory: std::sync::OnceLock<Option<Arc<WorkspaceDir>>>,
    index: Mutex<Index>,
}
pub(crate) struct CachedFile {
    pub path: PathBuf,
    pub(super) bytes: u64,
    directory: Option<Arc<WorkspaceDir>>,
    parsed: tokio::sync::OnceCell<Result<Arc<ParsedDocument>, ToolError>>,
}
impl CachedFile {
    fn cache_bytes(&self) -> u64 {
        if self.directory.is_some() {
            self.bytes
        } else {
            0
        }
    }
}
impl Drop for CachedFile {
    fn drop(&mut self) {
        if self.directory.is_some() {
            let _ = fs::remove_file(&self.path);
        }
    }
}
struct WorkspaceDir(PathBuf);
impl Drop for WorkspaceDir {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.0);
    }
}
impl FileWorkspace {
    fn index(&self) -> std::sync::MutexGuard<'_, Index> {
        self.index
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
    }
    fn allocate(&self, name: &str) -> Result<CachedFile, ToolError> {
        let dir = self
            .directory
            .get_or_init(|| {
                let path = std::env::temp_dir().join(format!(
                    "ubaa-ai-ws-{}-{}",
                    std::process::id(),
                    unique()
                ));
                let builder = fs::DirBuilder::new();
                #[cfg(unix)]
                let mut builder = builder;
                #[cfg(unix)]
                {
                    use std::os::unix::fs::DirBuilderExt;
                    builder.mode(0o700);
                }
                builder.create(&path).ok()?;
                Some(Arc::new(WorkspaceDir(path)))
            })
            .as_ref()
            .ok_or_else(ToolError::unavailable)?;
        let mut path = dir.0.join(unique().to_string());
        if let Some(ext) = Path::new(name).extension() {
            path.set_extension(ext);
        }
        Ok(CachedFile {
            path,
            bytes: 0,
            directory: Some(dir.clone()),
            parsed: tokio::sync::OnceCell::new(),
        })
    }
    fn insert(&self, key: String, source: FileSource) -> Arc<WorkspaceFile> {
        self.index()
            .files
            .entry(key.clone())
            .or_insert_with(|| {
                Arc::new(WorkspaceFile {
                    key,
                    source,
                    gate: tokio::sync::Mutex::new(()),
                })
            })
            .clone()
    }
    fn register(&self, source: FileSource) -> (RefRecord, Arc<WorkspaceFile>) {
        let key = format!("file_{}", unique());
        let file = self.insert(key.clone(), source);
        (
            RefRecord::new(
                RefKind::Object("file".into()),
                key.clone(),
                OpaqueLocal::Object(LocalObject::WorkspaceFile(key)),
            ),
            file,
        )
    }
    fn cached(&self, key: &str) -> Option<Arc<CachedFile>> {
        self.index()
            .cache
            .iter()
            .find(|(k, _)| k == key)
            .map(|(_, v)| v.clone())
    }
    fn save(&self, key: &str, file: CachedFile) -> Result<Arc<CachedFile>, ToolError> {
        let mut idx = self.index();
        let mut total =
            idx.cache.iter().map(|(_, f)| f.cache_bytes()).sum::<u64>() + file.cache_bytes();
        while total > BUDGET {
            let Some(pos) = idx
                .cache
                .iter()
                .position(|(_, v)| v.directory.is_some() && Arc::strong_count(v) == 1)
            else {
                return Err(ToolError::new(
                    ErrorCode::Unavailable,
                    "会话文件缓存空间不足",
                ));
            };
            if let Some((_, removed)) = idx.cache.remove(pos) {
                total -= removed.cache_bytes();
            }
        }
        let file = Arc::new(file);
        idx.cache.push_back((key.into(), file.clone()));
        Ok(file)
    }
    async fn materialize(
        &self,
        binding: &AgentBinding,
        file: &WorkspaceFile,
    ) -> Result<Arc<CachedFile>, ToolError> {
        let _guard = file.gate.lock().await;
        file.source.check_binding(binding)?;
        if let Some(cached) = self.cached(&file.key) {
            return Ok(cached);
        }
        if let FileSource::Local { path, size, .. } | FileSource::Generated { path, size, .. } =
            &file.source
        {
            return self.save(
                &file.key,
                CachedFile {
                    path: path.clone(),
                    bytes: *size,
                    directory: None,
                    parsed: tokio::sync::OnceCell::new(),
                },
            );
        }
        if file.source.size().is_some_and(|size| size > BUDGET) {
            return Err(ToolError::new(ErrorCode::Unsupported, "文件超过缓存容量"));
        }
        let mut cached = self.allocate(file.source.name())?;
        let query = match &file.source {
            FileSource::MailAttachment {
                target,
                binding_epoch,
                attachment_index,
                ..
            } => ReadQuery::MaterializeMailAttachment {
                target: target.clone(),
                binding_epoch: Some(*binding_epoch),
                attachment_index: *attachment_index,
                dest_path: cached.path.clone(),
            },
            FileSource::Bhpan(entry)
            | FileSource::Spoc(entry)
            | FileSource::CloudPrintScan(entry) => ReadQuery::MaterializeFile {
                target: *entry.clone(),
                dest_path: cached.path.clone(),
            },
            FileSource::RemoteUrl { url, .. } => {
                cached.bytes = web::download(binding, url, &cached.path).await?;
                return self.save(&file.key, cached);
            }
            FileSource::Local { .. } | FileSource::Generated { .. } => unreachable!(),
        };
        let facts = binding
            .backend
            .as_ref()
            .ok_or_else(ToolError::unavailable)?
            .read(&binding.account_id, binding.auth_generation, query)
            .await
            .map_err(read_error)?;
        let CampusFacts::MaterializedFile { bytes } = facts else {
            return Err(ToolError::unavailable());
        };
        cached.bytes = bytes;
        self.save(&file.key, cached)
    }
}

pub(crate) fn read_error(error: ReadError) -> ToolError {
    match error {
        ReadError::AuthRequired => ToolError::new(ErrorCode::AuthRequired, "请重新登录"),
        ReadError::Business(message) => ToolError::new(ErrorCode::Unavailable, &message),
        ReadError::Stale => ToolError::stale(),
        ReadError::Unavailable => ToolError::unavailable(),
    }
}

impl TurnContext {
    pub(super) fn register_inputs(&self, inputs: &[LocalFileInput]) -> Result<Value, AiError> {
        let files = inputs
            .iter()
            .map(|f| FileSource::local(f.path.clone(), f.name.clone()))
            .collect::<Result<Vec<_>, _>>()
            .map_err(|_| AiError::Configuration)?;
        let mut state = self.state().map_err(|_| AiError::Cancelled)?;
        let account = state.binding.account_id.clone();
        let mut items = vec![];
        for source in files {
            let (record, file) = state.workspace.register(source);
            items.push(json!({"ref_id":record.ref_id,"name":file.source.name(),"size_bytes":file.source.size()}));
            state
                .refs
                .insert(record, &account)
                .map_err(|_| AiError::Workspace)?;
        }
        Ok(Value::Array(items))
    }
    pub(crate) fn register_images(&self, images: &[Vec<u8>]) -> Result<Value, AiError> {
        let mut state = self.state().map_err(|_| AiError::Cancelled)?;
        let account = state.binding.account_id.clone();
        let workspace = state.workspace.clone();
        let mut items = vec![];
        for (idx, bytes) in images.iter().enumerate() {
            let ext = if bytes.starts_with(b"\x89PNG\r\n\x1a\n") {
                "png"
            } else if bytes.starts_with(&[0xff, 0xd8, 0xff]) {
                "jpg"
            } else {
                return Err(AiError::Configuration);
            };
            let name = format!("图片{}.{ext}", idx + 1);
            let mut cached = workspace.allocate(&name).map_err(|_| AiError::Workspace)?;
            fs::write(&cached.path, bytes).map_err(|_| AiError::Workspace)?;
            let size = bytes.len() as u64;
            cached.bytes = size;
            let path = cached.path.clone();
            let (record, file) = workspace.register(FileSource::Generated {
                path,
                name: name.clone(),
                size,
                label: "聊天图片",
            });
            workspace
                .save(&file.key, cached)
                .map_err(|_| AiError::Workspace)?;
            items.push(json!({"ref_id":record.ref_id,"name":name,"size_bytes":size}));
            state
                .refs
                .insert(record, &account)
                .map_err(|_| AiError::Workspace)?;
        }
        Ok(Value::Array(items))
    }
    pub(crate) fn allocate_workspace_file(&self, name: &str) -> Result<CachedFile, ToolError> {
        self.state()?.workspace.allocate(name)
    }
    pub(crate) fn register_generated_file(
        &self,
        mut cached: CachedFile,
        name: String,
        size: u64,
        label: &'static str,
    ) -> Result<(RefRecord, Arc<WorkspaceFile>), ToolError> {
        let actual_size = fs::metadata(&cached.path).map_or(size, |meta| meta.len());
        cached.bytes = actual_size;
        let path = cached.path.clone();
        let mut state = self.state()?;
        let account = state.binding.account_id.clone();
        let workspace = state.workspace.clone();
        let (record, file) = workspace.register(FileSource::Generated {
            path,
            name,
            size: actual_size,
            label,
        });
        workspace.save(&file.key, cached)?;
        state.refs.insert(record.clone(), &account)?;
        Ok((record, file))
    }
    pub(crate) fn register_attachment(&self, source: FileSource) -> Result<RefRecord, ToolError> {
        Ok(self.state()?.workspace.register(source).0)
    }
    pub(crate) async fn compose_attachment(
        &self,
        record: &RefRecord,
    ) -> Result<(ubaa_core::facade::MailComposeAttachment, Arc<CachedFile>), ToolError> {
        let file = self.resolve_file(record, false)?;
        let cached = match &file.source {
            FileSource::Local { .. } | FileSource::Generated { .. } => {
                self.materialize(&file).await?
            }
            _ => self.state()?.workspace.cached(&file.key).ok_or_else(|| {
                ToolError::new(ErrorCode::InvalidArgs, "请先用 files_read 读取附件")
            })?,
        };
        let content_type = match &file.source {
            FileSource::MailAttachment { content_type, .. } => Some(content_type.clone()),
            _ => None,
        };
        let attachment = ubaa_core::facade::MailComposeAttachment {
            filename: file.source.name().into(),
            content_type,
            path: cached
                .path
                .to_str()
                .ok_or_else(ToolError::unavailable)?
                .into(),
        };
        Ok((attachment, cached))
    }
    pub(crate) fn resolve_file(
        &self,
        record: &RefRecord,
        allow_folder: bool,
    ) -> Result<Arc<WorkspaceFile>, ToolError> {
        let workspace = self.state()?.workspace.clone();
        let file = match &record.local_payload {
            OpaqueLocal::Object(LocalObject::WorkspaceFile(id)) => workspace
                .index()
                .files
                .get(id)
                .cloned()
                .ok_or_else(ToolError::stale)?,
            OpaqueLocal::Object(LocalObject::File { scope, entry }) if entry.available => {
                let source = match (scope, entry.view) {
                    (FilesScope::Bhpan, FilesView::Directory) => FileSource::Bhpan(entry.clone()),
                    (
                        FilesScope::SpocFiles,
                        FilesView::Courses
                        | FilesView::AssignmentAttachment
                        | FilesView::AssignmentSubmission,
                    ) if !entry.folder => FileSource::Spoc(entry.clone()),
                    (FilesScope::CloudPrint, FilesView::Scans) if !entry.folder => {
                        FileSource::CloudPrintScan(entry.clone())
                    }
                    _ => return Err(ToolError::new(ErrorCode::Unsupported, "该引用不支持下载")),
                };
                let key = json!([
                    record.canonical_object_key,
                    entry.name,
                    entry.size,
                    entry.updated_at
                ])
                .to_string();
                workspace.insert(key, source)
            }
            _ => return Err(ToolError::stale()),
        };
        file.source.check_binding(&self.binding()?)?;
        if file.source.folder() && !allow_folder {
            return Err(ToolError::new(ErrorCode::InvalidArgs, "请选择文件"));
        }
        Ok(file)
    }
    pub(crate) async fn delivery_url(&self, url: &str) -> Result<Arc<WorkspaceFile>, ToolError> {
        let ws = self.state()?.workspace.clone();
        let cached = {
            let index = ws.index();
            index
                .cache
                .iter()
                .rev()
                .filter_map(|(key, _)| index.files.get(key))
                .find(
                    |f| matches!(&f.source,FileSource::RemoteUrl{url:original,..} if original==url),
                )
                .cloned()
        };
        if let Some(file) = cached {
            return Ok(file);
        }
        let source = web::delivery_source(url).await?;
        Ok(ws.register(source).1)
    }

    pub(crate) async fn register_url(
        &self,
        mut source: FileSource,
        page: web::RawPage,
    ) -> Result<(RefRecord, Arc<WorkspaceFile>), ToolError> {
        let ws = self.state()?.workspace.clone();
        let mut cached = ws.allocate(source.name())?;
        cached.bytes = page.save(&cached.path).await?;
        if let FileSource::RemoteUrl { size, .. } = &mut source {
            *size = Some(cached.bytes);
        }
        let (record, file) = ws.register(source);
        ws.save(&file.key, cached)?;
        Ok((record, file))
    }
    pub(crate) async fn materialize(
        &self,
        file: &WorkspaceFile,
    ) -> Result<Arc<CachedFile>, ToolError> {
        let binding = self.binding()?;
        let ws = self.state()?.workspace.clone();
        let cached = ws.materialize(&binding, file).await?;
        if self.binding()?.auth_generation != binding.auth_generation {
            return Err(ToolError::stale());
        }
        Ok(cached)
    }
    pub(crate) async fn document(
        &self,
        file: &WorkspaceFile,
    ) -> Result<Arc<ParsedDocument>, ToolError> {
        if file
            .source
            .size()
            .is_some_and(|size| size > crate::agent::document::MAX_FILE as u64)
        {
            return Err(ToolError::new(ErrorCode::Unsupported, "文件超过 50 MiB"));
        }
        let cached = self.materialize(file).await?;
        cached
            .parsed
            .get_or_init(|| async {
                let name = file.source.name().to_owned();
                let pin = cached.clone();
                tokio::task::spawn_blocking(move || {
                    DocumentExtractor::parse(&pin.path, &name).map(Arc::new)
                })
                .await
                .map_err(|_| ToolError::unavailable())?
            })
            .await
            .clone()
    }
    pub(crate) fn deliver(
        &self,
        file: Arc<WorkspaceFile>,
        name: Option<String>,
    ) -> Result<DeliveryEntry, ToolError> {
        let source = &file.source;
        let size_bytes = source.size();
        let entry = DeliveryEntry {
            delivery_id: uuid::Uuid::new_v4().to_string(),
            name: name.unwrap_or_else(|| source.name().to_owned()),
            source_label: source.label().into(),
            size_bytes,
            size_text: match source {
                FileSource::Spoc(e) | FileSource::Bhpan(e) if size_bytes.is_none() => {
                    e.size.clone()
                }
                _ => None,
            },
            is_folder: source.folder(),
            can_batch_zip: matches!(source, FileSource::Bhpan(_)),
        };
        self.state()?.workspace.index().deliveries.insert(
            entry.delivery_id.clone(),
            DeliveryRecord {
                entry: entry.clone(),
                file,
            },
        );
        Ok(entry)
    }
}

impl AgentSession {
    fn live_workspace(&self) -> Result<(AgentBinding, Arc<FileWorkspace>), AiError> {
        let mut state = self.lock();
        if state.closed || !state.binding.valid() {
            state.stop();
            return Err(AiError::Cancelled);
        }
        Ok((state.binding.clone(), state.workspace.clone()))
    }
    /// # Errors
    /// 会话失效或交付编号不存在。
    pub fn delivery_entry(&self, delivery_id: &str) -> Result<DeliveryEntry, AiError> {
        self.live_workspace()?
            .1
            .index()
            .deliveries
            .get(delivery_id)
            .map(|r| r.entry.clone())
            .ok_or(AiError::Unavailable)
    }
    /// # Errors
    /// 会话、文件授权、传输或本地路径失效。
    pub async fn download_delivery(
        &self,
        delivery_id: &str,
        dest_path: &Path,
        overwrite: bool,
        transfer: BhpanTransfer,
    ) -> Result<DownloadedFileReceipt, AiError> {
        let (binding, ws) = self.live_workspace()?;
        let file = ws
            .index()
            .deliveries
            .get(delivery_id)
            .map(|r| r.file.clone())
            .ok_or(AiError::Unavailable)?;
        let cached = if let FileSource::Bhpan(entry) = &file.source {
            let _lock = tokio::select! {
                biased;
                _ = transfer.cancelled() => return Err(AiError::Cancelled),
                guard = file.gate.lock() => guard,
            };
            let (binding, _) = self.live_workspace()?;
            if let Some(cached) = ws.cached(&file.key) {
                cached
            } else {
                let backend = binding.backend.as_ref().ok_or(AiError::Unavailable)?;
                let bytes = tokio::select! {
                    biased;
                    _ = transfer.cancelled() => return Err(AiError::Cancelled),
                    result = backend.download_bhpan_batch(
                        (&binding.account_id, binding.auth_generation),
                        std::slice::from_ref(&entry.id),
                        &entry.name,
                        dest_path.to_owned(),
                        overwrite,
                        transfer.clone(),
                    ) => result.map_err(|_| AiError::Unavailable)?,
                };
                self.live_workspace()?;
                return Ok(DownloadedFileReceipt {
                    bytes,
                    batch: entry.folder,
                });
            }
        } else {
            tokio::select! {
                biased;
                _ = transfer.cancelled() => return Err(AiError::Cancelled),
                result = ws.materialize(&binding, &file) => result.map_err(|_| AiError::Workspace)?,
            }
        };
        self.live_workspace()?;
        let bytes = copy_file(self, &cached.path, dest_path, overwrite, &transfer).await?;
        Ok(DownloadedFileReceipt {
            bytes,
            batch: false,
        })
    }
    /// # Errors
    /// 仅允许同一有效会话中至少两个云盘项目打包下载。
    pub async fn download_bhpan_deliveries_zip(
        &self,
        delivery_ids: &[String],
        zip_name: &str,
        dest_path: &Path,
        overwrite: bool,
        transfer: BhpanTransfer,
    ) -> Result<DownloadedFileReceipt, AiError> {
        let (binding, ws) = self.live_workspace()?;
        if !(2..=20).contains(&delivery_ids.len())
            || delivery_ids.iter().collect::<HashSet<_>>().len() != delivery_ids.len()
        {
            return Err(AiError::Unavailable);
        }
        let ids = {
            let index = ws.index();
            delivery_ids
                .iter()
                .map(
                    |id| match index.deliveries.get(id).map(|r| &r.file.source) {
                        Some(FileSource::Bhpan(entry)) => Ok(entry.id.clone()),
                        _ => Err(AiError::Unavailable),
                    },
                )
                .collect::<Result<Vec<_>, _>>()?
        };
        let download = binding
            .backend
            .as_ref()
            .ok_or(AiError::Unavailable)?
            .download_bhpan_batch(
                (&binding.account_id, binding.auth_generation),
                &ids,
                zip_name.strip_suffix(".zip").unwrap_or(zip_name),
                dest_path.to_owned(),
                overwrite,
                transfer.clone(),
            );
        let bytes = tokio::select! {
            biased;
            _ = transfer.cancelled() => return Err(AiError::Cancelled),
            result = download => result.map_err(|_| AiError::Unavailable)?,
        };
        self.live_workspace()?;
        Ok(DownloadedFileReceipt { bytes, batch: true })
    }
}

async fn copy_file(
    session: &AgentSession,
    source: &Path,
    dest: &Path,
    overwrite: bool,
    transfer: &BhpanTransfer,
) -> Result<u64, AiError> {
    struct Pending<'a>(Option<&'a Path>);
    impl Drop for Pending<'_> {
        fn drop(&mut self) {
            if let Some(path) = self.0 {
                let _ = fs::remove_file(path);
            }
        }
    }
    let path = if overwrite {
        dest.with_file_name(format!(".ubaa-{}.part", uuid::Uuid::new_v4()))
    } else {
        dest.to_owned()
    };
    let mut input = tokio::fs::File::open(source)
        .await
        .map_err(|_| AiError::Workspace)?;
    let output = tokio::fs::OpenOptions::new()
        .write(true)
        .create_new(true)
        .open(&path)
        .await
        .map_err(|_| AiError::Workspace)?;
    let mut pending = Pending(Some(&path));
    let mut output = output;
    let bytes = tokio::select! {
        biased;
        _ = transfer.cancelled() => return Err(AiError::Cancelled),
        result = async {
            let bytes = tokio::io::copy(&mut input, &mut output).await?;
            tokio::io::AsyncWriteExt::flush(&mut output).await?;
            std::io::Result::Ok(bytes)
        } => result.map_err(|_| AiError::Workspace)?,
    };
    drop(output);
    session.live_workspace()?;
    if overwrite {
        fs::rename(&path, dest).map_err(|_| AiError::Workspace)?;
    }
    pending.0 = None;
    Ok(bytes)
}

#[test]
fn 缓存只淘汰最早且无人使用的文件并在会话结束时清理() {
    let ws = FileWorkspace::default();
    assert!(ws.directory.get().is_none());
    let cache = |key: &str| {
        let mut file = ws.allocate("a.txt").unwrap();
        fs::write(&file.path, key).unwrap();
        file.bytes = BUDGET / 2;
        ws.save(key, file).unwrap()
    };
    let pinned = cache("1");
    let dir = pinned.path.parent().unwrap().to_owned();
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        assert_eq!(
            fs::metadata(&dir).unwrap().permissions().mode() & 0o777,
            0o700
        );
    }
    let old = cache("2").path.clone();
    drop(cache("3"));
    assert!(pinned.path.exists());
    assert!(!old.exists());
    assert!(ws.cached("3").is_some());
    drop(ws);
    assert_eq!(fs::read(&pinned.path).unwrap(), b"1");
    drop(pinned);
    assert!(!dir.exists());
}
