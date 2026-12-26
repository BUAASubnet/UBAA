use super::{BridgeReadMeta, BridgeReadMode};
use crate::api::bhpan::BridgeBhpanTransfer;
use crate::api::client::{BridgeClient, BridgeError};
use crate::api::mirrors::{SpocCourse, SpocCourseFile, SpocDownloadReceipt};
use core::SpocDownloadTarget;
use ubaa_core::facade::{self as core, RecoveryTarget};

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum BridgeSpocDownloadKind {
    AssignmentFile,
    CourseFile,
}

impl BridgeClient {
    pub async fn spoc_courses(&self) -> Result<(Vec<SpocCourse>, BridgeReadMeta), BridgeError> {
        let client = self.current_client()?;
        BridgeReadMode::Auto
            .read(&client, Some(RecoveryTarget::Spoc), || {
                client.spoc_courses()
            })
            .await
    }

    pub async fn spoc_course_files(
        &self,
        course_id: String,
        folder_id: Option<String>,
    ) -> Result<(Vec<SpocCourseFile>, BridgeReadMeta), BridgeError> {
        let client = self.current_client()?;
        BridgeReadMode::Auto
            .read(&client, Some(RecoveryTarget::Spoc), || {
                client.spoc_course_files(&course_id, folder_id.as_deref())
            })
            .await
    }

    pub async fn spoc_download_course_zip(
        &self,
        ids: Vec<String>,
        dest_path: String,
        transfer: &BridgeBhpanTransfer,
    ) -> Result<(SpocDownloadReceipt, BridgeReadMeta), BridgeError> {
        let _guard = self.register_bhpan_transfer(transfer.control.clone())?;
        let client = self.current_client()?;
        BridgeReadMode::Auto
            .read(&client, None, || {
                client.spoc_download_course_zip(
                    &ids,
                    std::path::Path::new(&dest_path),
                    &transfer.control,
                )
            })
            .await
    }

    pub async fn spoc_download(
        &self,
        kind: BridgeSpocDownloadKind,
        id: String,
        name: Option<String>,
        dest_path: String,
    ) -> Result<(SpocDownloadReceipt, BridgeReadMeta), BridgeError> {
        let target = match kind {
            BridgeSpocDownloadKind::AssignmentFile => SpocDownloadTarget::AssignmentFile {
                file_id: id,
                file_name: name,
            },
            BridgeSpocDownloadKind::CourseFile => SpocDownloadTarget::CourseFile {
                id,
                name: name.ok_or_else(|| {
                    BridgeError::local(
                        crate::api::client::BridgeErrorCode::InvalidInput,
                        crate::api::client::BridgeErrorKind::Input,
                        false,
                        "课程文件缺少文件名",
                    )
                })?,
            },
        };
        let client = self.current_client()?;
        BridgeReadMode::Auto
            .read(&client, None, || {
                client.spoc_download(&target, std::path::Path::new(&dest_path))
            })
            .await
    }
}
