use super::{
    CampusClient, Detail, ReadError, ReadResult,
    file_types::{FileEntry, FilesPage, FilesRequest, FilesScope, FilesView},
    route,
};
use std::{io::Read, path::PathBuf};
use ubaa_core::facade::{
    BhpanItemKind, BhpanListRange, BhpanPermission, BhpanScope, ClassroomStatus,
    SpocDownloadTarget, bhpan::BhpanTransfer,
};
fn permission_name(perm: BhpanPermission) -> String {
    match perm {
        BhpanPermission::Display => "display",
        BhpanPermission::Preview => "preview",
        BhpanPermission::Download => "download",
        BhpanPermission::Create => "create",
        BhpanPermission::Modify => "modify",
    }
    .into()
}
pub(super) fn entry(view: FilesView, id: String, name: String, kind: &str) -> FileEntry {
    FileEntry {
        view,
        id,
        name,
        kind: kind.into(),
        folder: matches!(kind, "course" | "folder"),
        parent: String::new(),
        directory: None,
        route: None,
        size: None,
        updated_at: None,
        course: None,
        share_link: None,
        extract_code: None,
        expires_at: None,
        limited_times: None,
        permissions: None,
        has_extract_code: None,
        available: true,
    }
}
pub(super) fn drive_entry(
    row: ubaa_core::facade::BhpanItem,
    view: FilesView,
    parent: String,
    route: Option<String>,
) -> FileEntry {
    FileEntry {
        route,
        parent,
        size: row.bytes.map(|size| size.to_string()),
        updated_at: row
            .modified_at
            .and_then(|seconds| chrono::DateTime::from_timestamp(seconds, 0))
            .map(|time| time.to_rfc3339_opts(chrono::SecondsFormat::Millis, true)),
        ..entry(
            view,
            row.handle,
            row.name,
            if row.kind == BhpanItemKind::Folder {
                "folder"
            } else {
                "file"
            },
        )
    }
}
impl CampusClient {
    pub(super) async fn files(&self, query: FilesRequest) -> ReadResult<FilesPage> {
        let view = query
            .view
            .or_else(|| query.target.as_ref().map(|target| target.view))
            .unwrap_or(match query.scope {
                FilesScope::Bhpan => FilesView::Directory,
                FilesScope::CloudPrint => FilesView::Documents,
                FilesScope::SpocFiles => FilesView::Courses,
            });
        let mut partial = false;
        let items = match view {
            FilesView::Courses | FilesView::Classroom => {
                self.spoc_files(view, query.target).await?
            }
            FilesView::AssignmentAttachment | FilesView::AssignmentSubmission => {
                return Err(ReadError::Stale);
            }
            FilesView::Assignments => {
                let data = self.client.scan_spoc_observed(None).await?;
                partial = !data.data.complete;
                data.data
                    .data
                    .assignments
                    .into_iter()
                    .map(|row| FileEntry {
                        route: Some(route(data.resolution.mode)),
                        parent: row.course_id,
                        ..entry(view, row.assignment_id, row.title, "assignment")
                    })
                    .collect()
            }
            FilesView::Documents | FilesView::Scans => {
                let scans = matches!(view, FilesView::Scans);
                self.client
                    .cloud_print_documents(scans)
                    .await?
                    .data
                    .into_iter()
                    .map(|doc| FileEntry {
                        updated_at: Some(doc.date),
                        available: !doc.expired,
                        ..entry(
                            view,
                            doc.id,
                            doc.name,
                            if scans { "scan" } else { "document" },
                        )
                    })
                    .collect()
            }
            FilesView::Shares => {
                let shares = if let Some(target) = query.target {
                    if target.view != FilesView::Directory {
                        return Err(ReadError::Stale);
                    }
                    self.client.bhpan_share_records(&target.id).await?
                } else {
                    self.client.bhpan_share_history().await?
                };
                let mut rows = Vec::with_capacity(shares.len());
                for row in shares {
                    let folder = row.item_kind == Some(BhpanItemKind::Folder);
                    let kind = match row.item_kind {
                        Some(BhpanItemKind::Folder) => "folder_share",
                        Some(BhpanItemKind::File) => "file_share",
                        None => "share",
                    };
                    let delivery = self.client.bhpan_share_delivery(&row.handle).await.ok();
                    let permissions: Vec<String> = row
                        .permissions
                        .iter()
                        .copied()
                        .map(permission_name)
                        .collect();
                    rows.push(FileEntry {
                        folder,
                        share_link: delivery.as_ref().map(|d| d.link.clone()),
                        extract_code: delivery.and_then(|d| d.extract_code),
                        expires_at: (!row.expires_at.is_empty()).then_some(row.expires_at),
                        limited_times: Some(row.limited_times),
                        permissions: (!permissions.is_empty()).then_some(permissions),
                        has_extract_code: Some(row.password_required),
                        ..entry(view, row.handle, row.title, kind)
                    });
                }
                rows
            }
            FilesView::Directory | FilesView::Trash => {
                return self.drive(view, query.target).await;
            }
        };
        Ok(FilesPage {
            items,
            partial,
            stale: false,
        })
    }
    async fn drive(&self, view: FilesView, target: Option<FileEntry>) -> ReadResult<FilesPage> {
        let trash = matches!(view, FilesView::Trash);
        let mut parent = target.map_or_else(String::new, |target| target.id);
        let mut mode = None;
        if !trash && parent.is_empty() {
            let root = self.client.bhpan_personal_root().await?;
            let [row] = root.items.as_slice() else {
                return Err(ReadError::Stale);
            };
            if row.kind != BhpanItemKind::Folder
                || row.scope != BhpanScope::Personal
                || row.handle.is_empty()
            {
                return Err(ReadError::Stale);
            }
            parent.clone_from(&row.handle);
            mode = Some(root.route);
        }
        let data = if trash {
            self.client.bhpan_recycle().await?
        } else {
            self.client.bhpan_list(&parent).await?
        };
        if mode.is_some_and(|mode| mode != data.route) {
            return Err(ReadError::Stale);
        }
        let partial = data.range == BhpanListRange::FirstHundred && data.items.len() >= 100;
        let items = data
            .items
            .into_iter()
            .filter(|row| {
                row.scope
                    == if trash {
                        BhpanScope::Recycle
                    } else {
                        BhpanScope::Personal
                    }
            })
            .map(|row| drive_entry(row, view, parent.clone(), Some(route(data.route))))
            .collect();
        Ok(FilesPage {
            items,
            partial,
            stale: false,
        })
    }
    pub(super) async fn spoc_files(
        &self,
        view: FilesView,
        target: Option<FileEntry>,
    ) -> ReadResult<Vec<FileEntry>> {
        let courses = self.client.spoc_courses().await?.data;
        let Some(target) = target else {
            return Ok(courses
                .into_iter()
                .filter(|row| !row.course_id.is_empty())
                .map(|row| FileEntry {
                    parent: row.course_id.clone(),
                    course: Some(row.name.clone()),
                    ..entry(view, row.course_id, row.name, "course")
                })
                .collect());
        };
        if !courses
            .iter()
            .any(|row| row.course_id == target.parent && Some(&row.name) == target.course.as_ref())
        {
            return Err(ReadError::Stale);
        }
        if matches!(view, FilesView::Classroom) {
            let result = self.client.spoc_classroom_catalog(&target.parent).await?;
            return Ok(result
                .data
                .sessions
                .into_iter()
                .map(|row| FileEntry {
                    parent: target.parent.clone(),
                    course: target.course.clone(),
                    route: Some(route(result.resolution.mode)),
                    available: row.status == ClassroomStatus::Replay,
                    ..entry(view, row.sub_id, row.title, "classroom")
                })
                .collect());
        }
        let directory = (target.kind != "course").then_some(target.id);
        let result = self
            .client
            .spoc_course_files(&target.parent, directory.as_deref())
            .await?;
        Ok(result
            .data
            .into_iter()
            .map(|row| FileEntry {
                parent: target.parent.clone(),
                directory: directory.clone(),
                course: target.course.clone(),
                route: Some(route(result.resolution.mode)),
                size: row.size_text,
                updated_at: row.uploaded_at_text,
                available: row.is_folder || row.download_allowed,
                ..entry(
                    view,
                    row.id,
                    row.name,
                    if row.is_folder { "folder" } else { "file" },
                )
            })
            .collect())
    }
    pub(super) async fn detail(&self, file: FileEntry) -> ReadResult<Detail> {
        if file.folder || !file.available {
            return Err(ReadError::Stale);
        }
        if matches!(file.view, FilesView::Assignments) {
            return self.assignment(&file.parent, &file.id, true).await;
        }
        if !matches!(
            file.name.to_lowercase().rsplit_once('.'),
            Some((_, "txt" | "csv" | "md"))
        ) {
            return Err(ReadError::Stale);
        }
        let temp = Download::new()?;
        let path = temp.0.join("body");
        match file.view {
            FilesView::Courses => {
                let result = self
                    .client
                    .spoc_course_files(&file.parent, file.directory.as_deref())
                    .await?;
                if Some(route(result.resolution.mode)) != file.route
                    || result
                        .data
                        .iter()
                        .filter(|item| {
                            item.id == file.id
                                && item.name == file.name
                                && item.download_allowed
                                && !item.is_folder
                        })
                        .count()
                        != 1
                {
                    return Err(ReadError::Stale);
                }
                self.client
                    .spoc_download(
                        &SpocDownloadTarget::CourseFile {
                            id: file.id,
                            name: file.name,
                        },
                        &path,
                    )
                    .await?;
            }
            FilesView::Directory => {
                let data = self.client.bhpan_list(&file.parent).await?;
                if Some(route(data.route)) != file.route
                    || !data.items.iter().any(|row| {
                        row.handle == file.id
                            && row.name == file.name
                            && row.kind == BhpanItemKind::File
                            && row.bytes.is_none_or(|size| size <= i64::from(LIMIT))
                    })
                {
                    return Err(ReadError::Stale);
                }
                self.client
                    .bhpan_download(
                        &[file.id],
                        &file.name,
                        path.clone(),
                        false,
                        BhpanTransfer::new(),
                    )
                    .await?;
            }
            FilesView::AssignmentAttachment
            | FilesView::AssignmentSubmission
            | FilesView::Shares
            | FilesView::Trash
            | FilesView::Documents
            | FilesView::Scans
            | FilesView::Assignments
            | FilesView::Classroom => return Err(ReadError::Stale),
        }
        let body = text(std::fs::File::open(path).map_err(|_| ReadError::Unavailable)?)?;
        Ok(Detail {
            file_entries: vec![],
            body,
            attachments: vec![],
            stale: false,
        })
    }
}
const LIMIT: u32 = 1024 * 1024;
fn text(reader: impl Read) -> ReadResult<String> {
    let mut body = String::new();
    let size = reader
        .take(u64::from(LIMIT) + 1)
        .read_to_string(&mut body)
        .map_err(|_| ReadError::Unavailable)?;
    if size > LIMIT as usize || body.contains('\0') {
        return Err(ReadError::Unavailable);
    }
    Ok(body)
}
struct Download(PathBuf);
impl Download {
    fn new() -> ReadResult<Self> {
        let path = std::env::temp_dir().join(format!(
            "ubaa-agent-{}-{}",
            std::process::id(),
            chrono::Utc::now()
                .timestamp_nanos_opt()
                .ok_or(ReadError::Unavailable)?
        ));
        let builder = std::fs::DirBuilder::new();
        #[cfg(unix)]
        let mut builder = builder;
        #[cfg(unix)]
        {
            use std::os::unix::fs::DirBuilderExt;
            builder.mode(0o700);
        }
        builder.create(&path).map_err(|_| ReadError::Unavailable)?;
        Ok(Self(path))
    }
}
impl Drop for Download {
    fn drop(&mut self) {
        let _ = std::fs::remove_dir_all(&self.0);
    }
}
#[test]
fn text_limit() {
    assert!(text(vec![b'a'; 1 << 20].as_slice()).is_ok());
    assert!(text(vec![b'a'; (1 << 20) + 1].as_slice()).is_err());
    assert!(text(&[0xff][..]).is_err());
}

impl CampusClient {
    pub(super) async fn materialize_file(
        &self,
        file: FileEntry,
        dest: PathBuf,
        transfer: BhpanTransfer,
    ) -> ReadResult<u64> {
        if !file.available || file.folder && file.view != FilesView::Directory {
            return Err(ReadError::Stale);
        }
        let target = match file.view {
            FilesView::Directory => {
                return self
                    .client
                    .bhpan_download(&[file.id], &file.name, dest, true, transfer)
                    .await?
                    .bytes
                    .try_into()
                    .map_err(|_| ReadError::Unavailable);
            }
            FilesView::Scans => {
                self.client
                    .cloud_print_scan_to_file(&file.id, &dest)
                    .await?;
                return std::fs::metadata(&dest)
                    .map(|meta| meta.len())
                    .map_err(|_| ReadError::Unavailable);
            }
            FilesView::Courses => SpocDownloadTarget::CourseFile {
                id: file.id,
                name: file.name,
            },
            FilesView::AssignmentAttachment | FilesView::AssignmentSubmission => {
                SpocDownloadTarget::AssignmentFile {
                    file_id: file.id,
                    file_name: Some(file.name),
                }
            }
            _ => return Err(ReadError::Stale),
        };
        self.client
            .spoc_download(&target, &dest)
            .await?
            .data
            .byte_len
            .try_into()
            .map_err(|_| ReadError::Unavailable)
    }
}
impl super::CampusBackend {
    /// # Errors
    /// 账号、授权、传输或目标路径失效时返回错误。
    pub async fn download_bhpan_batch(
        &self,
        binding: (&str, u64),
        ids: &[String],
        name: &str,
        dest: PathBuf,
        overwrite: bool,
        transfer: BhpanTransfer,
    ) -> ReadResult<u64> {
        let (account, generation) = binding;
        #[allow(clippy::infallible_destructuring_match)]
        let source = match &self.0 {
            super::BackendInner::Live(source) => source,
            #[cfg(any(test, feature = "test-support"))]
            super::BackendInner::Stub(..) => return Err(ReadError::Unavailable),
        };
        let current = source(account, generation)?;
        if !current.online {
            return Err(ReadError::Unavailable);
        }
        let receipt = current
            .client
            .bhpan_download(ids, name, dest, overwrite, transfer)
            .await?;
        if !std::sync::Arc::ptr_eq(&current.client, &source(account, generation)?.client) {
            return Err(ReadError::Stale);
        }
        receipt.bytes.try_into().map_err(|_| ReadError::Unavailable)
    }
}
