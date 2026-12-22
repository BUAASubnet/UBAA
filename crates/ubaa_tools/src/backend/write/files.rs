use super::{CampusOutcome, CampusWrite, PreparedWrite, ReadError, ReadResult};
use crate::backend::{CampusClient, FileEntry, FilesRequest, FilesScope, FilesView, route};
use ubaa_core::facade::{
    BhpanItemKind, BhpanScope, BhpanShareSettings, BhpanWriteIntent as Intent,
};

#[derive(Clone, Copy, serde::Deserialize, serde::Serialize, PartialEq, Eq)]
#[serde(rename_all = "snake_case")]
pub enum FileAction {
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
    PrintCancel,
    DeleteScan,
}
use FileAction::{
    CancelShare, Copy as CopyFile, CreateFolder, CreateShare, DeleteForever, DeleteScan, Move,
    PrintCancel, Recycle, Rename, Restore, UpdateShare,
};
#[derive(Clone, serde::Deserialize, serde::Serialize)]
pub struct FileChange {
    pub action: FileAction,
    pub target: Option<FileEntry>,
    pub destination: Option<FileEntry>,
    pub name: Option<String>,
    #[serde(skip)]
    pub settings: Option<BhpanShareSettings>,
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
            PrintCancel | DeleteScan => return Err(ReadError::Stale),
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
            FilesView::Assignments | FilesView::Courses | FilesView::Classroom => {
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
        if rows.items.iter().filter(|item| *item == row).count() != 1 {
            return Err(ReadError::Stale);
        }
        Ok(())
    }
    pub(super) async fn prepare_file(
        &self,
        mut change: Box<FileChange>,
    ) -> ReadResult<PreparedWrite> {
        if !self.online {
            return Err(ReadError::Unavailable);
        }
        if change.action == CreateFolder && change.target.is_none() {
            change.target = Some(self.personal_root().await?);
        }
        let file = change.target.as_ref().ok_or(ReadError::Stale)?;
        self.check_file(file).await?;
        let (target, consequence) = match change.action {
            CreateFolder if file.folder => {
                let name = change.name.as_ref().ok_or(ReadError::Stale)?;
                (
                    format!("{} / {name}", display_name(file)),
                    format!("在「{}」新建文件夹「{name}」", display_name(file)),
                )
            }
            Rename => (
                display_name(file).to_owned(),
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
                (
                    display_name(file).to_owned(),
                    format!(
                        "{}到「{}」",
                        if change.action == Move {
                            "移动"
                        } else {
                            "复制"
                        },
                        display_name(folder)
                    ),
                )
            }
            Recycle => (display_name(file).to_owned(), "移至回收站".into()),
            Restore => (display_name(file).to_owned(), "从回收站恢复".into()),
            DeleteForever => (display_name(file).to_owned(), "永久删除，无法恢复".into()),
            CancelShare => (display_name(file).to_owned(), "取消分享，原链接失效".into()),
            CreateShare | UpdateShare => {
                let settings = change.settings.as_ref().ok_or(ReadError::Stale)?;
                ubaa_core::facade::UbaaClient::validate_bhpan_share_settings(settings)?;
                (
                    display_name(file).to_owned(),
                    share_consequence(change.action, settings),
                )
            }
            DeleteScan if file.view == FilesView::Scans => {
                (display_name(file).to_owned(), "永久删除扫描件".into())
            }
            PrintCancel if file.view == FilesView::Documents => {
                (display_name(file).to_owned(), "取消云打印任务".into())
            }
            _ => return Err(ReadError::Stale),
        };
        Ok(PreparedWrite {
            target,
            command: CampusWrite::Files(change),
            consequence,
            conflicts: vec![],
            baseline: None,
        })
    }
    pub(super) async fn commit_file(&self, change: FileChange) -> CampusOutcome {
        let Some(file) = &change.target else {
            return CampusOutcome::Rejected;
        };
        let id = file.id.clone();
        let mut share_link = None;
        let mut extract_code = None;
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
                return CampusOutcome::Rejected;
            };
            let receipt = match self.client.bhpan_execute_write(intent).await {
                Ok(receipt) => receipt,
                Err(error) => return super::write_error_outcome(error.code),
            };
            if let Some(share) = receipt.share
                && matches!(change.action, CreateShare | UpdateShare)
                && let Ok(delivery) = self.client.bhpan_share_delivery(&share.handle).await
            {
                share_link = Some(delivery.link);
                extract_code = delivery.extract_code;
            }
            if let Some(folder) = change.destination {
                let Some(item) = receipt.item else {
                    return CampusOutcome::Uncertain;
                };
                if !self.client.bhpan_list(&folder.id).await.is_ok_and(|after| {
                    Some(route(after.route)) == folder.route
                        && after
                            .items
                            .iter()
                            .any(|row| row.handle == item.handle && row.name == item.name)
                }) {
                    return CampusOutcome::Uncertain;
                }
            }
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
        }
    }
}

fn display_name(entry: &FileEntry) -> &str {
    if entry.view == FilesView::Directory && entry.parent.is_empty() {
        "个人云盘"
    } else {
        &entry.name
    }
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
