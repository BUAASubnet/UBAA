use std::path::{Path, PathBuf};

use crate::{
    domain::spoc_classroom::{
        ClassSummary, ClassroomNotesExportOptions, ClassroomNotesMetadata,
        ClassroomSlideExportControl, ClassroomSlideExportPlan, ClassroomSlidePdfReceipt,
        FormattedClassroomNotes, Transcript,
    },
    error::Result,
    facade::UbaaClient,
    features::msa,
};

impl UbaaClient {
    /// 将课堂摘要、章节与逐字稿格式化为 Markdown / TXT / SRT 文本并生成建议文件名。
    /// # Errors
    /// 选项冲突、未勾选任何内容或所选内容均为空时返回输入错误。
    pub fn format_classroom_notes(
        metadata: &ClassroomNotesMetadata,
        summary: Option<&ClassSummary>,
        transcript: Option<&Transcript>,
        options: ClassroomNotesExportOptions,
    ) -> Result<FormattedClassroomNotes> {
        msa::notes_export::format_notes(metadata, summary, transcript, options)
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
