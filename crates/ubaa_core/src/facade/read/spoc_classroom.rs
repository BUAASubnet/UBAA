use std::path::{Path, PathBuf};

use crate::{
    domain::{
        ReadonlyFeature,
        spoc_classroom::{
            ClassSummary, ClassroomCatalog, ClassroomSession, ClassroomSlideExportControl,
            ClassroomSlideExportPlan, ClassroomSlidePdfReceipt, SlideTimeline, Transcript,
        },
    },
    error::Result,
    facade::{RoutedResult, UbaaClient, types::Operation},
    features::msa,
};

impl UbaaClient {
    /// 按 SPOC 课程标识读取整学期的课堂节次。
    /// # Errors
    /// 身份不受支持、课程未开通、认证或上游协议异常时返回错误。
    pub async fn spoc_classroom_catalog(&mut self, kcid: &str) -> RoutedResult<ClassroomCatalog> {
        let resolution = self
            .resolve_operation(Operation::Feature(ReadonlyFeature::SpocClassroom))
            .await?;
        let (resolution, result) = crate::facade::routing::read_with_fallback!(
            self,
            resolution,
            msa::catalog(self.runtime_for(resolution.mode), kcid).await
        );
        self.finish_routed(resolution, result)
    }
    /// 读取一节课的回放或直播源。
    /// # Errors
    /// 标识、认证、媒体主机或上游响应无效时返回错误。
    pub async fn spoc_classroom_session(
        &mut self,
        course_id: &str,
        sub_id: &str,
    ) -> RoutedResult<ClassroomSession> {
        let resolution = self
            .resolve_operation(Operation::Feature(ReadonlyFeature::SpocClassroom))
            .await?;
        let (resolution, result) = crate::facade::routing::read_with_fallback!(
            self,
            resolution,
            msa::session(self.runtime_for(resolution.mode), course_id, sub_id).await
        );
        self.finish_routed(resolution, result)
    }
    /// 读取学校提供的逐字稿及毫秒时间轴。
    /// # Errors
    /// 标识、认证或上游响应无效时返回错误。
    pub async fn spoc_classroom_transcript(
        &mut self,
        sub_id: &str,
        resource_guid: &str,
    ) -> RoutedResult<Transcript> {
        let resolution = self
            .resolve_operation(Operation::Feature(ReadonlyFeature::SpocClassroom))
            .await?;
        let (resolution, result) = crate::facade::routing::read_with_fallback!(
            self,
            resolution,
            msa::transcript(self.runtime_for(resolution.mode), sub_id, resource_guid).await
        );
        self.finish_routed(resolution, result)
    }
    /// 读取课堂总结、关键词、问答和章节。
    /// # Errors
    /// 标识、认证或上游响应无效时返回错误。
    pub async fn spoc_classroom_summary(
        &mut self,
        sub_id: &str,
        resource_guid: &str,
    ) -> RoutedResult<ClassSummary> {
        let resolution = self
            .resolve_operation(Operation::Feature(ReadonlyFeature::SpocClassroom))
            .await?;
        let (resolution, result) = crate::facade::routing::read_with_fallback!(
            self,
            resolution,
            msa::summary(self.runtime_for(resolution.mode), sub_id, resource_guid).await
        );
        self.finish_routed(resolution, result)
    }
    /// 读取单节课的幻灯片截图时间轴。
    /// # Errors
    /// 标识、认证、图片主机或上游响应无效时返回错误。
    pub async fn spoc_classroom_slides(
        &mut self,
        course_id: &str,
        sub_id: &str,
        resource_guid: &str,
    ) -> RoutedResult<SlideTimeline> {
        let resolution = self
            .resolve_operation(Operation::Feature(ReadonlyFeature::SpocClassroom))
            .await?;
        let (resolution, result) = crate::facade::routing::read_with_fallback!(
            self,
            resolution,
            msa::slides(
                self.runtime_for(resolution.mode),
                course_id,
                sub_id,
                resource_guid,
            )
            .await
        );
        self.finish_routed(resolution, result)
    }

    /// 并发下载课堂 PPT 原图到 `work_dir`，并在本地完成签到页、黑屏与连续重复页分析。
    /// # Errors
    /// URL 无效、目录不安全、全部分片下载失败或编码解析失败时返回错误。
    pub async fn prepare_classroom_slide_export(
        urls: &[String],
        work_dir: &Path,
    ) -> Result<ClassroomSlideExportPlan> {
        msa::slides_export::prepare_export(urls, work_dir).await
    }

    /// 带实时进度与取消控制的并发下载与本地清洗分析入口。
    /// # Errors
    /// URL 无效、目录不安全、已取消、全部分片下载失败或编码解析失败时返回错误。
    pub async fn prepare_classroom_slide_export_with_progress(
        urls: &[String],
        work_dir: &Path,
        progress: Option<&ClassroomSlideExportControl>,
    ) -> Result<ClassroomSlideExportPlan> {
        msa::slides_export::prepare_export_with_progress(urls, work_dir, progress).await
    }

    /// 将选定的本地课堂 PPT 图片按原图比例无损打包写入 `dest_path`。
    /// # Errors
    /// 图片路径无效、包含符号链接或 PDF 写入失败时返回错误。
    pub async fn export_classroom_slides_pdf(
        image_paths: &[PathBuf],
        dest_path: &Path,
    ) -> Result<ClassroomSlidePdfReceipt> {
        msa::slides_export::export_pdf(image_paths, dest_path).await
    }

    /// 带实时进度与取消控制的课堂 PPT 打包写入 PDF 入口。
    /// # Errors
    /// 图片路径无效、已取消、包含符号链接或 PDF 写入失败时返回错误。
    pub async fn export_classroom_slides_pdf_with_progress(
        image_paths: &[PathBuf],
        dest_path: &Path,
        progress: Option<&ClassroomSlideExportControl>,
    ) -> Result<ClassroomSlidePdfReceipt> {
        msa::slides_export::export_pdf_with_progress(image_paths, dest_path, progress).await
    }
}
