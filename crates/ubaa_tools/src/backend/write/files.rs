use super::{CampusOutcome, CampusWrite, PreparedWrite, ReadError, ReadResult};
use crate::backend::{
    CampusClient, FileEntry, FilesRequest, FilesScope, FilesView, files::drive_entry, route,
};
use ubaa_core::facade::{
    BhpanItemKind, BhpanScope, BhpanShareSettings, BhpanWriteIntent as Intent,
    cloud_print::{PrintFile, PrintOptions},
};

#[derive(Clone, Copy, serde::Deserialize, serde::Serialize, PartialEq, Eq)]
#[serde(rename_all = "snake_case")]
pub enum FileAction {
    Upload,
    CreateFolder,
    Rename,
    Move,
    Copy,
    Recycle,
    Restore,
    DeleteForever,
    CancelShare,
    CreateShare,
    UpdateShare,
    PrintSubmit,
    PrintCancel,
    DeleteScan,
}
use FileAction::{
    CancelShare, Copy as CopyFile, CreateFolder, CreateShare, DeleteForever, DeleteScan, Move,
    PrintCancel, PrintSubmit, Recycle, Rename, Restore, UpdateShare,
};
#[derive(Clone, serde::Deserialize, serde::Serialize)]
pub struct FileChange {
    pub action: FileAction,
    pub target: Option<FileEntry>,
    pub destination: Option<FileEntry>,
    pub name: Option<String>,
    #[serde(skip)]
    pub source_path: Option<std::path::PathBuf>,
    pub source_name: Option<String>,
    pub source_size: Option<u64>,
    pub source_origin: Option<String>,
    pub resolved_name: Option<String>,
    #[serde(skip)]
    pub settings: Option<BhpanShareSettings>,
    #[serde(skip)]
    pub print_options: Option<PrintOptions>,
}
impl FileChange {
    fn intent(self) -> ReadResult<Intent> {
        let item = self.target.ok_or(ReadError::Stale)?.id;
        let name = || {
            self.name
                .filter(|text| !text.trim().is_empty())
                .ok_or(ReadError::Stale)
        };
        let destination = || {
            self.destination
                .filter(|folder| folder.folder)
                .map(|row| row.id)
                .ok_or(ReadError::Stale)
        };
        Ok(match self.action {
            CreateFolder => Intent::CreateFolder {
                parent: item,
                name: name()?,
            },
            Rename => Intent::Rename {
                item,
                name: name()?,
            },
            Move => Intent::Move {
                item,
                destination: destination()?,
            },
            CopyFile => Intent::Copy {
                item,
                destination: destination()?,
            },
            Recycle => Intent::Recycle { item },
            Restore => Intent::Restore { item },
            DeleteForever => Intent::DeleteForever { item },
            CancelShare => Intent::CancelShare { share: item },
            CreateShare => Intent::CreateShare {
                item,
                settings: self.settings.ok_or(ReadError::Stale)?,
            },
            UpdateShare => Intent::UpdateShare {
                share: item,
                settings: self.settings.ok_or(ReadError::Stale)?,
            },
            FileAction::Upload | PrintSubmit | PrintCancel | DeleteScan => {
                return Err(ReadError::Stale);
            }
        })
    }
}
impl CampusClient {
    async fn personal_root(&self) -> ReadResult<FileEntry> {
        let page = self.client.bhpan_personal_root().await?;
        let [root] = page.items.as_slice() else {
            return Err(ReadError::Stale);
        };
        if root.kind != BhpanItemKind::Folder
            || root.scope != BhpanScope::Personal
            || root.handle.is_empty()
        {
            return Err(ReadError::Stale);
        }
        Ok(FileEntry {
            id: root.handle.clone(),
            name: root.name.clone(),
            parent: String::new(),
            folder: true,
            kind: "folder".into(),
            available: true,
            view: FilesView::Directory,
            route: Some(route(page.route)),
            directory: None,
            size: None,
            updated_at: None,
            course: None,
            share_link: None,
            extract_code: None,
            expires_at: None,
            limited_times: None,
            permissions: None,
            has_extract_code: None,
        })
    }
    async fn check_file(&self, row: &FileEntry) -> ReadResult<()> {
        if row.view == FilesView::Directory && row.parent.is_empty() {
            return if self.personal_root().await? == *row {
                Ok(())
            } else {
                Err(ReadError::Stale)
            };
        }
        let scope = match row.view {
            FilesView::Documents | FilesView::Scans => FilesScope::CloudPrint,
            FilesView::Directory | FilesView::Trash | FilesView::Shares => FilesScope::Bhpan,
            FilesView::AssignmentAttachment
            | FilesView::AssignmentSubmission
            | FilesView::Assignments
            | FilesView::Courses
            | FilesView::Classroom => {
                return Err(ReadError::Stale);
            }
        };
        let target = (row.view == FilesView::Directory).then(|| FileEntry {
            id: row.parent.clone(),
            ..row.clone()
        });
        let rows = self
            .files(FilesRequest {
                scope,
                view: Some(row.view),
                target,
            })
            .await?;
        verify_listing(row, rows.items)
    }
    pub(super) async fn prepare_file(
        &self,
        mut change: Box<FileChange>,
    ) -> ReadResult<PreparedWrite> {
        if !self.online {
            return Err(ReadError::Unavailable);
        }
        if change.action == PrintSubmit {
            return prepare_print_submit(change);
        }
        if matches!(change.action, CreateFolder | FileAction::Upload) && change.target.is_none() {
            change.target = Some(self.personal_root().await?);
        }
        let file = change.target.as_ref().ok_or(ReadError::Stale)?;
        self.check_file(file).await?;
        let mut target = display_name(file).to_owned();
        let (action_label, consequence) = match change.action {
            FileAction::Upload if file.folder && file.view == FilesView::Directory => {
                change.resolved_name = match change.source_name.as_deref() {
                    Some(name) => Some(self.client.bhpan_suggest_name(&file.id, name).await?),
                    None => None,
                };
                let name = change
                    .resolved_name
                    .as_deref()
                    .unwrap_or("确认时选择的本地文件");
                ("上传文件到云盘", format!("将「{name}」上传至「{target}」"))
            }
            CreateFolder if file.folder => {
                let name = change.name.as_ref().ok_or(ReadError::Stale)?;
                let effect = format!("在「{target}」新建文件夹「{name}」");
                target = format!("{target} / {name}");
                ("新建文件夹", effect)
            }
            Rename => (
                "重命名",
                format!(
                    "重命名为「{}」",
                    change.name.as_ref().ok_or(ReadError::Stale)?
                ),
            ),
            Move | CopyFile => {
                let folder = change.destination.as_ref().ok_or(ReadError::Stale)?;
                if !folder.folder
                    || folder.route != file.route
                    || folder.view != FilesView::Directory
                {
                    return Err(ReadError::Stale);
                }
                self.check_file(folder).await?;
                let label = if change.action == Move {
                    "移动文件"
                } else {
                    "复制文件"
                };
                (label, format!("{label}到「{}」", display_name(folder)))
            }
            Recycle => ("移至回收站", "移至回收站".into()),
            Restore => ("从回收站恢复", "从回收站恢复".into()),
            DeleteForever => ("永久删除", "永久删除，无法恢复".into()),
            CancelShare => ("取消分享", "取消分享，原链接失效".into()),
            CreateShare | UpdateShare => {
                let settings = change.settings.as_ref().ok_or(ReadError::Stale)?;
                ubaa_core::facade::UbaaClient::validate_bhpan_share_settings(settings)?;
                let label = if change.action == CreateShare {
                    "创建分享"
                } else {
                    "更新分享"
                };
                (label, share_consequence(change.action, settings))
            }
            DeleteScan if file.view == FilesView::Scans => ("删除扫描件", "永久删除扫描件".into()),
            PrintCancel if file.view == FilesView::Documents => {
                ("取消打印", "取消云打印任务".into())
            }
            _ => return Err(ReadError::Stale),
        };
        Ok(PreparedWrite {
            action_label: action_label.into(),
            target,
            command: CampusWrite::Files(change),
            consequence,
            conflicts: vec![],
            baseline: None,
        })
    }
    async fn commit_upload(&self, change: FileChange) -> CampusOutcome {
        let Some(file) = change.target else {
            return CampusOutcome::Rejected(None);
        };
        let (Some(path), Some(name)) = (change.source_path, change.source_name) else {
            return CampusOutcome::Rejected(None);
        };
        let name = change.resolved_name.unwrap_or(name);
        let receipt = match self
            .client
            .bhpan_upload_file(
                &file.id,
                path,
                &name,
                ubaa_core::facade::bhpan::BhpanTransfer::new(),
            )
            .await
        {
            Ok(r) => r,
            Err(error) => return super::write_error_outcome(&error),
        };
        let item = if let Some(item) = receipt.item {
            item
        } else {
            let Ok(page) = self.client.bhpan_list(&file.id).await else {
                return CampusOutcome::Uncertain;
            };
            if Some(route(page.route)) != file.route {
                return CampusOutcome::Uncertain;
            }
            let mut matches = page.items.into_iter().filter(|row| {
                row.kind == BhpanItemKind::File
                    && row.name == name
                    && row
                        .bytes
                        .zip(change.source_size)
                        .is_none_or(|(a, b)| u64::try_from(a) == Ok(b))
            });
            let Some(item) = matches.next() else {
                return CampusOutcome::Uncertain;
            };
            if matches.next().is_some() {
                return CampusOutcome::Uncertain;
            }
            item
        };
        let created_file = Some(Box::new(drive_entry(
            item,
            FilesView::Directory,
            file.id.clone(),
            file.route.clone(),
        )));
        CampusOutcome::Applied {
            id: file.id,
            date: None,
            share_link: None,
            extract_code: None,
            created_file,
        }
    }
    async fn commit_print_submit(&self, change: FileChange) -> CampusOutcome {
        let (Some(path), Some(name)) = (change.source_path, change.source_name) else {
            return CampusOutcome::Rejected(None);
        };
        let options = change.print_options.unwrap_or(PrintOptions {
            color: false,
            paper: -1,
            duplex: 1,
            copies: 1,
            pages: None,
        });
        let result = match self
            .client
            .cloud_print_upload(
                vec![PrintFile {
                    path,
                    name: name.clone(),
                }],
                options,
            )
            .await
        {
            Ok(result) => result,
            Err(error) => return super::write_error_outcome(&error.error),
        };
        match result.data.as_slice() {
            [Ok(())] => {
                let Ok(after) = self.client.cloud_print_documents(false).await else {
                    return CampusOutcome::Uncertain;
                };
                if after.resolution.mode != result.resolution.mode {
                    return CampusOutcome::Uncertain;
                }
                if let Some(doc) = after
                    .data
                    .iter()
                    .find(|doc| !doc.expired && doc.name == name)
                {
                    CampusOutcome::applied(doc.id.clone(), None)
                } else {
                    CampusOutcome::Uncertain
                }
            }
            [Err(error)] => super::write_error_outcome(error),
            _ => CampusOutcome::Uncertain,
        }
    }
    pub(super) async fn commit_file(&self, change: FileChange) -> CampusOutcome {
        if change.action == FileAction::Upload {
            return self.commit_upload(change).await;
        }
        if change.action == PrintSubmit {
            return self.commit_print_submit(change).await;
        }
        let Some(file) = &change.target else {
            return CampusOutcome::Rejected(None);
        };
        let id = file.id.clone();
        let mut share_link = None;
        let mut extract_code = None;
        let mut created_file = None;
        if matches!(change.action, PrintCancel | DeleteScan) {
            let scans = change.action == DeleteScan;
            let Ok(result) = self
                .client
                .cloud_print_delete(scans, vec![id.clone()])
                .await
            else {
                return CampusOutcome::Uncertain;
            };
            if !matches!(result.data.as_slice(), [Ok(())])
                || !self
                    .client
                    .cloud_print_documents(scans)
                    .await
                    .is_ok_and(|after| {
                        after.resolution.mode == result.resolution.mode
                            && !after.data.iter().any(|doc| doc.id == id)
                    })
            {
                return CampusOutcome::Uncertain;
            }
        } else {
            let Ok(intent) = change.clone().intent() else {
                return CampusOutcome::Rejected(None);
            };
            let receipt = match self.client.bhpan_execute_write(intent).await {
                Ok(receipt) => receipt,
                Err(error) => return super::write_error_outcome(&error),
            };
            if let Some(share) = receipt.share
                && matches!(change.action, CreateShare | UpdateShare)
                && let Ok(delivery) = self.client.bhpan_share_delivery(&share.handle).await
            {
                share_link = Some(delivery.link);
                extract_code = delivery.extract_code;
            }
            let created = match change.action {
                CreateFolder => receipt.item.map(|item| (item, file)),
                CopyFile | Move => {
                    let Some((item, folder)) = receipt.item.zip(change.destination.as_ref()) else {
                        return CampusOutcome::Uncertain;
                    };
                    let Ok(after) = self.client.bhpan_list(&folder.id).await else {
                        return CampusOutcome::Uncertain;
                    };
                    if Some(route(after.route)) != folder.route {
                        return CampusOutcome::Uncertain;
                    }
                    let Some(current) = after
                        .items
                        .into_iter()
                        .find(|row| row.handle == item.handle && row.name == item.name)
                    else {
                        return CampusOutcome::Uncertain;
                    };
                    Some((current, folder))
                }
                _ => None,
            };
            created_file = created.map(|(item, folder)| {
                Box::new(drive_entry(
                    item,
                    FilesView::Directory,
                    folder.id.clone(),
                    folder.route.clone(),
                ))
            });
            if change.action == CancelShare
                && !self
                    .client
                    .bhpan_share_history()
                    .await
                    .is_ok_and(|rows| !rows.iter().any(|row| row.handle == id))
            {
                return CampusOutcome::Uncertain;
            }
        }
        CampusOutcome::Applied {
            id,
            date: None,
            share_link,
            extract_code,
            created_file,
        }
    }
}

fn verify_listing(expected: &FileEntry, items: Vec<FileEntry>) -> ReadResult<()> {
    let mut matches = items.into_iter().filter(|row| row.id == expected.id);
    let mut current = matches.next().ok_or(ReadError::Stale)?;
    // 新建目录回执没有修改时间，首次列目录时才有该字段。
    if expected.view == FilesView::Directory && expected.folder && expected.updated_at.is_none() {
        current.updated_at = None;
    }
    if current != *expected || matches.next().is_some() {
        return Err(ReadError::Stale);
    }
    Ok(())
}

fn display_name(entry: &FileEntry) -> &str {
    if entry.view == FilesView::Directory && entry.parent.is_empty() {
        "个人云盘"
    } else {
        &entry.name
    }
}

fn prepare_print_submit(mut change: Box<FileChange>) -> ReadResult<PreparedWrite> {
    let options = change.print_options.unwrap_or(PrintOptions {
        color: false,
        paper: -1,
        duplex: 1,
        copies: 1,
        pages: None,
    });
    validate_print_options(options)?;
    change.print_options = Some(options);
    let name = change
        .source_name
        .as_deref()
        .unwrap_or("确认时选择的本地文件");
    let consequence = print_consequence(name, options);
    Ok(PreparedWrite {
        action_label: "提交云打印".into(),
        target: "图书馆云打印".into(),
        command: CampusWrite::Files(change),
        consequence,
        conflicts: vec![],
        baseline: None,
    })
}

fn validate_print_options(options: PrintOptions) -> ReadResult<()> {
    if !matches!(options.paper, -1 | 8 | 9)
        || !matches!(options.duplex, 1..=3)
        || !(1..=999).contains(&options.copies)
        || options
            .pages
            .is_some_and(|(from, to)| from == 0 || from > to)
    {
        return Err(ReadError::Business(
            "打印参数无效，请检查纸张、单双面、份数和页码范围".into(),
        ));
    }
    Ok(())
}

fn print_consequence(name: &str, options: PrintOptions) -> String {
    let color = if options.color { "彩色" } else { "黑白" };
    let paper = match options.paper {
        9 => "A4",
        8 => "A3",
        _ => "原稿大小",
    };
    let duplex = match options.duplex {
        2 => "双面长边",
        3 => "双面短边",
        _ => "单面",
    };
    let pages = match options.pages {
        Some((from, to)) => format!(" · 第 {from}–{to} 页"),
        None => String::new(),
    };
    format!(
        "将「{name}」提交图书馆云打印（{color} · {paper} · {duplex} · {} 份{pages}）",
        options.copies
    )
}

fn share_consequence(action: FileAction, settings: &BhpanShareSettings) -> String {
    use ubaa_core::facade::BhpanPermission;
    let has_password = !settings.password.expose_secret().trim().is_empty();
    let policy = match (action, settings.keep_password, has_password) {
        (CreateShare, _, true) => "创建分享，需凭提取码访问",
        (CreateShare, _, false) => "创建分享，持有链接者无需提取码即可访问",
        (_, true, _) => "更新分享，保留原提取码设置",
        (_, false, true) => "更新分享，设置新提取码",
        (_, false, false) => "更新分享，清除提取码（持有链接者无需提取码即可访问）",
    };
    let expires = chrono::DateTime::parse_from_rfc3339(&settings.expires_at).map_or_else(
        |_| settings.expires_at.clone(),
        |dt| {
            dt.with_timezone(&chrono_tz::Asia::Shanghai)
                .format("%Y-%m-%d %H:%M")
                .to_string()
        },
    );
    let times = if settings.limited_times < 0 {
        "不限次数".to_owned()
    } else {
        format!("{} 次", settings.limited_times)
    };
    let perms = settings
        .permissions
        .iter()
        .map(|perm| match perm {
            BhpanPermission::Create => "上传/新建",
            BhpanPermission::Modify => "修改",
            BhpanPermission::Download => "下载",
            BhpanPermission::Preview => "预览",
            BhpanPermission::Display => "展示",
        })
        .collect::<Vec<_>>()
        .join("、");
    format!(
        "{policy}。标题「{}」，到期 {expires}，访问次数 {times}，权限 {perms}",
        settings.title
    )
}
#[test]
fn 无提取码分享必须提示访问范围() {
    use ubaa_core::facade::BhpanPermission;
    let settings = BhpanShareSettings {
        title: "讲义".into(),
        expires_at: "2026-12-27T18:00:00+08:00".into(),
        password: ubaa_core::facade::SecretValue::new(""),
        keep_password: false,
        limited_times: -1,
        permissions: vec![
            BhpanPermission::Display,
            BhpanPermission::Preview,
            BhpanPermission::Download,
        ],
    };
    let text = share_consequence(CreateShare, &settings);
    assert!(text.contains("持有链接者无需提取码即可访问"));
    assert!(text.contains("2026-12-27 18:00"));
    assert!(text.contains("不限次数"));
    assert!(text.contains("展示、预览、下载"));
    assert!(!text.contains("Display"));
}
#[test]
fn 个人根目录展示为个人云盘不暴露姓名学号() {
    let root = FileEntry {
        id: "root-handle".into(),
        name: "张三_23370001".into(),
        parent: String::new(),
        folder: true,
        kind: "folder".into(),
        available: true,
        view: FilesView::Directory,
        route: None,
        directory: None,
        size: None,
        updated_at: None,
        course: None,
        share_link: None,
        extract_code: None,
        expires_at: None,
        limited_times: None,
        permissions: None,
        has_extract_code: None,
    };
    assert_eq!(display_name(&root), "个人云盘");
    let child = FileEntry {
        parent: "root-handle".into(),
        name: "讲义".into(),
        ..root
    };
    assert_eq!(display_name(&child), "讲义");
}

#[test]
fn 新建目录可用首次查询补全的时间核对且不能误用同名目录() {
    let folder = |modified_at| {
        drive_entry(
            ubaa_core::facade::BhpanItem {
                rev: None,
                handle: "folder".into(),
                name: "作业".into(),
                kind: BhpanItemKind::Folder,
                scope: BhpanScope::Personal,
                bytes: None,
                created_at: None,
                modified_at,
            },
            FilesView::Directory,
            "root".into(),
            Some("direct".into()),
        )
    };
    let created = folder(None);
    let listed = folder(Some(100));
    assert!(verify_listing(&created, vec![listed.clone()]).is_ok());
    assert!(verify_listing(&listed, vec![folder(Some(200))]).is_err());
    let other = FileEntry {
        id: "other".into(),
        ..listed
    };
    assert!(verify_listing(&created, vec![other]).is_err());
}
