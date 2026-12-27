use crate::{
    domain::{
        ReadonlyFeature, SpocCourse, SpocCourseFile, SpocDownloadReceipt, SpocDownloadTarget,
        bhpan::{BhpanTransferPhase, transfer::BhpanTransfer},
    },
    facade::{RoutedResult, UbaaClient, types::Operation},
    features::spoc::{course_files, files},
};
use std::path::Path;

impl UbaaClient {
    /// 读取当前学期的 SPOC 课程。
    /// # Errors
    /// 路线、认证或课程读取失败时返回错误。
    pub async fn spoc_courses(&self) -> RoutedResult<Vec<SpocCourse>> {
        let resolution = self
            .resolve_operation(Operation::Feature(ReadonlyFeature::Spoc))
            .await?;
        let (resolution, result) = crate::facade::routing::read_with_fallback!(
            self,
            resolution,
            course_files::courses(&mut self.runtime_for(resolution.mode)).await
        );
        self.finish_routed(resolution, result)
    }
    /// 读完课程根目录或指定文件夹的全部课件页。
    /// # Errors
    /// 路线、认证、分页或目录标识无效时返回错误。
    pub async fn spoc_course_files(
        &self,
        course_id: &str,
        folder_id: Option<&str>,
    ) -> RoutedResult<Vec<SpocCourseFile>> {
        let resolution = self
            .resolve_operation(Operation::Feature(ReadonlyFeature::Spoc))
            .await?;
        let (resolution, result) = crate::facade::routing::read_with_fallback!(
            self,
            resolution,
            course_files::list(&mut self.runtime_for(resolution.mode), course_id, folder_id).await
        );
        self.finish_routed(resolution, result)
    }
    /// 将附件、个人已提交文件或课件交付到宿主选择的路径。
    /// # Errors
    /// 认证、上游下载、大小检查或本机交付失败时返回错误。
    pub async fn spoc_download(
        &self,
        target: &SpocDownloadTarget,
        dest_path: &Path,
    ) -> RoutedResult<SpocDownloadReceipt> {
        let resolution = self
            .resolve_operation(Operation::Feature(ReadonlyFeature::Spoc))
            .await?;
        let (resolution, result) = crate::facade::routing::read_with_fallback!(
            self,
            resolution,
            files::download(&mut self.runtime_for(resolution.mode), target, dest_path).await
        );
        self.finish_routed(resolution, result)
    }

    /// 按课程文件列表的条目标识请求 SPOC 打包并下载 ZIP。
    /// # Errors
    /// 选择无效、预检未通过、下载取消或交付失败时返回错误。
    pub async fn spoc_download_course_zip(
        &self,
        ids: &[String],
        dest_path: &Path,
        transfer: &BhpanTransfer,
    ) -> RoutedResult<SpocDownloadReceipt> {
        let resolution = self
            .resolve_operation(Operation::Feature(ReadonlyFeature::Spoc))
            .await?;
        transfer
            .claim()
            .map_err(|error| crate::facade::routing::routed_error(error, resolution.resolution))?;
        let initial_resolution = resolution.resolution;
        let result = tokio::select! {
            biased;
            error = transfer.cancelled() => {
                Err(crate::facade::routing::routed_error(error, initial_resolution))
            }
            (resolution, result) = async {
                crate::facade::routing::read_with_fallback!(
                    self,
                    resolution,
                    files::download_course_zip(
                        &mut self.runtime_for(resolution.mode),
                        ids,
                        dest_path,
                        transfer,
                    )
                    .await
                )
            } => self.finish_routed(resolution, result),
        };
        let progress = transfer.progress();
        if progress.phase != BhpanTransferPhase::Cancelled {
            let phase = if result.is_ok() {
                BhpanTransferPhase::Completed
            } else {
                BhpanTransferPhase::Failed
            };
            transfer.set(phase, progress.bytes, progress.total);
        }
        result
    }
}
