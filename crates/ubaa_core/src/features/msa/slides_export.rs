//! 课堂 PPT 并发拉取、本地智能清洗（签到页/黑屏/连续重复页）与无损 PDF 打包。

use std::fs::{self, File, OpenOptions};
use std::io::Cursor;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};
use std::time::Duration;

use futures_util::stream::{self, StreamExt as _};
use image::codecs::jpeg::JpegEncoder;
use image::imageops::FilterType;
use image::metadata::Orientation;
use image::{
    ColorType, DynamicImage, GrayImage, ImageDecoder as _, ImageFormat, ImageReader, Limits,
};
use lopdf::content::{Content, Operation};
use lopdf::{Document, Object, Stream, dictionary};
use url::Url;

use crate::domain::spoc_classroom::{
    ClassroomSlideExportControl, ClassroomSlideExportItem, ClassroomSlideExportPhase,
    ClassroomSlideExportPlan, ClassroomSlidePdfReceipt,
};
use crate::error::{ErrorCode, ErrorKind, Result, UbaaError};
use crate::features::signin::parse_scan_qr;

const MAX_SLIDES: usize = 1000;
const MAX_SINGLE_IMAGE_BYTES: usize = 16 * 1024 * 1024;
const MAX_TOTAL_IMAGE_BYTES: usize = 512 * 1024 * 1024;
const MAX_IMAGE_DIMENSION: u32 = 8192;
const MAX_IMAGE_ALLOC: u64 = 128 * 1024 * 1024;
const DOWNLOAD_CONCURRENCY: usize = 6;
const DOWNLOAD_ATTEMPTS: usize = 3;
const ANALYZE_THREADS: usize = 4;
const DHASH_DUPLICATE_THRESHOLD: u32 = 6;
const DARK_LUMA_THRESHOLD: u8 = 32;
const DARK_RATIO_THRESHOLD: f64 = 0.92;
const DARK_MEAN_THRESHOLD: f64 = 24.0;
const MAX_TEMP_ATTEMPTS: usize = 128;

static NEXT_TEMP_SEQ: AtomicU64 = AtomicU64::new(0);

#[derive(Clone, Copy)]
struct AnalyzedMetrics {
    width: u32,
    height: u32,
    is_iclass_signin: bool,
    has_other_qr: bool,
    is_dark_blank: bool,
    dhash: u64,
}

struct DownloadedItem {
    index: u32,
    path: PathBuf,
    bytes: Vec<u8>,
}

struct TempFileGuard {
    path: PathBuf,
    persisted: bool,
}

impl TempFileGuard {
    fn new(path: PathBuf) -> Self {
        Self {
            path,
            persisted: false,
        }
    }

    fn persist(mut self) {
        self.persisted = true;
    }
}

impl Drop for TempFileGuard {
    fn drop(&mut self) {
        if !self.persisted {
            let _ = fs::remove_file(&self.path);
        }
    }
}

pub(crate) fn validate_slide_image_url(raw: &str) -> Result<Url> {
    let url = super::parse_media_url(raw)
        .ok_or_else(|| UbaaError::invalid_input("课堂 PPT 图片地址无效"))?;
    if !super::origin(&url, super::RESOURCE) {
        return Err(UbaaError::invalid_input(
            "课堂 PPT 图片地址不在受信任主机范围内",
        ));
    }
    Ok(url)
}

fn validate_non_symlink_dir(path: &Path, message: &str) -> Result<()> {
    let meta = fs::symlink_metadata(path).map_err(|_| UbaaError::invalid_input(message))?;
    if meta.file_type().is_symlink() || !meta.is_dir() {
        return Err(UbaaError::invalid_input(message));
    }
    Ok(())
}

fn validate_non_symlink_existing_file(path: &Path, message: &str) -> Result<()> {
    let meta = fs::symlink_metadata(path).map_err(|_| UbaaError::invalid_input(message))?;
    if meta.file_type().is_symlink() || !meta.is_file() {
        return Err(UbaaError::invalid_input(message));
    }
    Ok(())
}

fn build_slide_http_client() -> Result<reqwest::Client> {
    let redirect = reqwest::redirect::Policy::custom(|attempt| {
        if attempt.previous().len() >= 3 {
            return attempt.error("重定向次数过多");
        }
        let url = attempt.url();
        if url.scheme() == "https"
            && url.host_str() == Some(super::RESOURCE)
            && url.port().is_none()
            && url.username().is_empty()
            && url.password().is_none()
        {
            attempt.follow()
        } else {
            attempt.error("拒绝跳转到非受信任地址")
        }
    });
    reqwest::Client::builder()
        .redirect(redirect)
        .connect_timeout(Duration::from_secs(10))
        .timeout(Duration::from_secs(20))
        .build()
        .map_err(|_| {
            UbaaError::new(
                ErrorCode::InternalError,
                ErrorKind::Internal,
                false,
                "无法初始化 PPT 下载客户端",
            )
        })
}

fn detect_supported_image_ext(bytes: &[u8]) -> Option<&'static str> {
    match image::guess_format(bytes).ok()? {
        ImageFormat::Jpeg => Some("jpg"),
        ImageFormat::Png => Some("png"),
        _ => None,
    }
}

async fn download_one_slide(
    client: &reqwest::Client,
    url: &Url,
) -> std::result::Result<(Vec<u8>, &'static str), ()> {
    for attempt in 0..DOWNLOAD_ATTEMPTS {
        if attempt > 0 {
            tokio::time::sleep(Duration::from_millis(
                150 * u64::try_from(attempt).unwrap_or(1),
            ))
            .await;
        }
        let Ok(resp) = client.get(url.clone()).send().await else {
            continue;
        };
        if !resp.status().is_success() {
            if resp.status().is_client_error() {
                return Err(());
            }
            continue;
        }
        if resp
            .content_length()
            .is_some_and(|len| len > u64::try_from(MAX_SINGLE_IMAGE_BYTES).unwrap_or(u64::MAX))
        {
            return Err(());
        }
        let Ok(body) = resp.bytes().await else {
            continue;
        };
        if body.is_empty() || body.len() > MAX_SINGLE_IMAGE_BYTES {
            return Err(());
        }
        let Some(ext) = detect_supported_image_ext(&body) else {
            return Err(());
        };
        return Ok((body.to_vec(), ext));
    }
    Err(())
}

pub(crate) async fn prepare_export(
    urls: &[String],
    work_dir: &Path,
) -> Result<ClassroomSlideExportPlan> {
    prepare_export_with_progress(urls, work_dir, None).await
}

fn check_export_cancelled(progress: Option<&ClassroomSlideExportControl>) -> Result<()> {
    if progress.is_some_and(ClassroomSlideExportControl::is_cancelled) {
        return Err(UbaaError::invalid_input("已取消导出 PPT"));
    }
    Ok(())
}

fn mark_export_failed(progress: Option<&ClassroomSlideExportControl>) {
    if let Some(ctrl) = progress {
        let current = ctrl.progress();
        ctrl.set_stage(
            ClassroomSlideExportPhase::Failed,
            current.completed,
            current.total,
        );
    }
}

async fn download_slides_with_progress(
    client: reqwest::Client,
    items_input: Vec<(u32, Url)>,
    progress: Option<&ClassroomSlideExportControl>,
) -> Result<Vec<Option<(Vec<u8>, &'static str)>>> {
    let count = items_input.len();
    if let Some(ctrl) = progress {
        ctrl.set_stage(
            ClassroomSlideExportPhase::Downloading,
            0,
            u32::try_from(count).unwrap_or(u32::MAX),
        );
    }
    let mut ordered_results: Vec<Option<(Vec<u8>, &'static str)>> = vec![None; count];
    let mut downloads = stream::iter(items_input)
        .map(|(idx, url)| {
            let client = client.clone();
            async move {
                let result = download_one_slide(&client, &url).await;
                (idx, result)
            }
        })
        .buffer_unordered(DOWNLOAD_CONCURRENCY);

    while let Some((idx, result)) = downloads.next().await {
        check_export_cancelled(progress)?;
        if let Some(ctrl) = progress {
            ctrl.increment_completed();
        }
        let pos = usize::try_from(idx).unwrap_or(usize::MAX);
        if let Some(slot) = ordered_results.get_mut(pos) {
            *slot = result.ok();
        }
    }
    Ok(ordered_results)
}

async fn write_downloaded_slides(
    ordered_results: Vec<Option<(Vec<u8>, &'static str)>>,
    work_dir: &Path,
    progress: Option<&ClassroomSlideExportControl>,
) -> Result<Vec<DownloadedItem>> {
    let mut total_bytes = 0_usize;
    let mut ready = Vec::new();
    for (idx, maybe_image) in ordered_results.into_iter().enumerate() {
        check_export_cancelled(progress)?;
        let Some((bytes, ext)) = maybe_image else {
            continue;
        };
        let next_total = total_bytes.saturating_add(bytes.len());
        if next_total > MAX_TOTAL_IMAGE_BYTES {
            return Err(UbaaError::invalid_input("课堂 PPT 总大小超过 512 MiB 上限"));
        }
        total_bytes = next_total;
        let path = work_dir.join(format!("{idx:04}.{ext}"));
        tokio::fs::write(&path, &bytes)
            .await
            .map_err(|_| UbaaError::invalid_input("无法写入 PPT 临时图片"))?;
        ready.push(DownloadedItem {
            index: u32::try_from(idx).unwrap_or(u32::MAX),
            path,
            bytes,
        });
    }
    Ok(ready)
}

pub(crate) async fn prepare_export_with_progress(
    urls: &[String],
    work_dir: &Path,
    progress: Option<&ClassroomSlideExportControl>,
) -> Result<ClassroomSlideExportPlan> {
    let result = prepare_export_inner(urls, work_dir, progress).await;
    if result.is_err() {
        mark_export_failed(progress);
    }
    result
}

async fn prepare_export_inner(
    urls: &[String],
    work_dir: &Path,
    progress: Option<&ClassroomSlideExportControl>,
) -> Result<ClassroomSlideExportPlan> {
    check_export_cancelled(progress)?;
    if urls.is_empty() || urls.len() > MAX_SLIDES {
        return Err(UbaaError::invalid_input(
            "课堂 PPT 页数超出可导出范围（1–1000 页）",
        ));
    }
    validate_non_symlink_dir(work_dir, "PPT 导出暂存目录无效或为符号链接")?;
    let parsed_urls: Vec<Url> = urls
        .iter()
        .map(|raw| validate_slide_image_url(raw))
        .collect::<Result<Vec<_>>>()?;

    let client = build_slide_http_client()?;
    let items_input: Vec<(u32, Url)> = parsed_urls
        .into_iter()
        .enumerate()
        .map(|(i, url)| (u32::try_from(i).unwrap_or(u32::MAX), url))
        .collect();

    let ordered_results = download_slides_with_progress(client, items_input, progress).await?;
    let ready = write_downloaded_slides(ordered_results, work_dir, progress).await?;

    if ready.is_empty() {
        return Err(UbaaError::new(
            ErrorCode::NetworkError,
            ErrorKind::Network,
            true,
            "课堂 PPT 图片下载失败，请检查网络连接后重试",
        ));
    }

    let total_count = urls.len();
    let progress_owned = progress.cloned();
    tokio::task::spawn_blocking(move || {
        check_export_cancelled(progress_owned.as_ref())?;
        Ok(analyze_ready_slides_with_progress(
            total_count,
            &ready,
            progress_owned.as_ref(),
        ))
    })
    .await
    .map_err(|_| {
        UbaaError::new(
            ErrorCode::InternalError,
            ErrorKind::Internal,
            false,
            "PPT 清洗分析任务被中断",
        )
    })?
}

fn decode_image_luma(bytes: &[u8]) -> Option<GrayImage> {
    let mut reader = ImageReader::new(Cursor::new(bytes))
        .with_guessed_format()
        .ok()?;
    let format = reader.format()?;
    if !matches!(format, ImageFormat::Jpeg | ImageFormat::Png) {
        return None;
    }
    let mut limits = Limits::default();
    limits.max_image_width = Some(MAX_IMAGE_DIMENSION);
    limits.max_image_height = Some(MAX_IMAGE_DIMENSION);
    limits.max_alloc = Some(MAX_IMAGE_ALLOC);
    reader.limits(limits);
    let mut decoder = reader.into_decoder().ok()?;
    let orientation = decoder.orientation().ok()?;
    let mut dynamic = DynamicImage::from_decoder(decoder).ok()?;
    dynamic.apply_orientation(orientation);
    Some(dynamic.into_luma8())
}

fn analyze_single_image(bytes: &[u8]) -> Option<AnalyzedMetrics> {
    let gray = decode_image_luma(bytes)?;
    let (width, height) = (gray.width(), gray.height());
    if width == 0 || height == 0 {
        return None;
    }
    let (is_iclass_signin, has_other_qr) = detect_qr_classification(&gray);
    let is_dark_blank = !is_iclass_signin && !has_other_qr && is_dark_blank_luma(&gray);
    let dhash = compute_dhash(&gray);
    Some(AnalyzedMetrics {
        width,
        height,
        is_iclass_signin,
        has_other_qr,
        is_dark_blank,
        dhash,
    })
}

fn detect_qr_classification(gray: &GrayImage) -> (bool, bool) {
    let w = usize::try_from(gray.width()).unwrap_or(0);
    let h = usize::try_from(gray.height()).unwrap_or(0);
    if w == 0 || h == 0 {
        return (false, false);
    }
    let raw = gray.as_raw();
    let mut prepared = rqrr::PreparedImage::prepare_from_greyscale(w, h, |x, y| raw[y * w + x]);
    let mut is_iclass_signin = false;
    let mut has_other_qr = false;
    for grid in prepared.detect_grids() {
        let Ok((_, content)) = grid.decode() else {
            continue;
        };
        if parse_scan_qr(&content).is_ok() {
            is_iclass_signin = true;
        } else {
            has_other_qr = true;
        }
    }
    (is_iclass_signin, has_other_qr)
}

fn is_dark_blank_luma(gray: &GrayImage) -> bool {
    let raw = gray.as_raw();
    if raw.is_empty() {
        return false;
    }
    let mut dark_count = 0_u64;
    let mut sum = 0_u64;
    for &px in raw {
        if px < DARK_LUMA_THRESHOLD {
            dark_count += 1;
        }
        sum += u64::from(px);
    }
    #[expect(
        clippy::cast_precision_loss,
        reason = "像素总数与亮度累加均远小于 2^53（单图最多 64M 像素、累加 < 2^34）"
    )]
    let (total, dark, total_sum) = (raw.len() as f64, dark_count as f64, sum as f64);
    let dark_ratio = dark / total;
    let mean = total_sum / total;
    dark_ratio >= DARK_RATIO_THRESHOLD && mean < DARK_MEAN_THRESHOLD
}

fn compute_dhash(gray: &GrayImage) -> u64 {
    let small = image::imageops::resize(gray, 9, 8, FilterType::Triangle);
    let raw = small.as_raw();
    let mut hash = 0_u64;
    for y in 0..8_usize {
        for x in 0..8_usize {
            if raw[y * 9 + x] > raw[y * 9 + x + 1] {
                hash |= 1_u64 << (y * 8 + x);
            }
        }
    }
    hash
}

fn analyze_ready_slides_with_progress(
    total_count: usize,
    ready: &[DownloadedItem],
    progress: Option<&ClassroomSlideExportControl>,
) -> ClassroomSlideExportPlan {
    let analyze_total = u32::try_from(ready.len()).unwrap_or(u32::MAX);
    if let Some(ctrl) = progress {
        ctrl.set_stage(ClassroomSlideExportPhase::Analyzing, 0, analyze_total);
    }
    let worker_count = ready.len().clamp(1, ANALYZE_THREADS);
    let chunk_size = ready.len().div_ceil(worker_count);
    let metrics_by_slot: Vec<Vec<(usize, Option<AnalyzedMetrics>)>> = std::thread::scope(|scope| {
        let mut handles = Vec::with_capacity(worker_count);
        for (chunk_idx, chunk) in ready.chunks(chunk_size).enumerate() {
            handles.push(scope.spawn(move || {
                chunk
                    .iter()
                    .enumerate()
                    .map(|(offset, item)| {
                        let global_idx = chunk_idx * chunk_size + offset;
                        let metrics = analyze_single_image(&item.bytes);
                        if let Some(ctrl) = progress {
                            ctrl.increment_completed();
                        }
                        (global_idx, metrics)
                    })
                    .collect::<Vec<_>>()
            }));
        }
        handles
            .into_iter()
            .map(|handle| handle.join().unwrap_or_default())
            .collect()
    });

    let mut analyzed: Vec<Option<AnalyzedMetrics>> = vec![None; ready.len()];
    for group in metrics_by_slot {
        for (slot, result) in group {
            if let Some(target) = analyzed.get_mut(slot) {
                *target = result;
            }
        }
    }

    let mut items: Vec<ClassroomSlideExportItem> = (0..total_count)
        .map(|i| ClassroomSlideExportItem {
            index: u32::try_from(i).unwrap_or(u32::MAX),
            local_path: None,
            width: 0,
            height: 0,
            byte_len: 0,
            is_iclass_signin: false,
            has_other_qr: false,
            is_dark_blank: false,
            duplicate_of_next: false,
        })
        .collect();
    let mut dhashes: Vec<Option<u64>> = vec![None; total_count];

    for (item, maybe_metric) in ready.iter().zip(analyzed) {
        let pos = usize::try_from(item.index).unwrap_or(usize::MAX);
        let Some(metric) = maybe_metric else {
            continue;
        };
        let Some(slot) = items.get_mut(pos) else {
            continue;
        };
        slot.local_path = Some(item.path.to_string_lossy().into_owned());
        slot.width = metric.width;
        slot.height = metric.height;
        slot.byte_len = u64::try_from(item.bytes.len()).unwrap_or(u64::MAX);
        slot.is_iclass_signin = metric.is_iclass_signin;
        slot.has_other_qr = metric.has_other_qr;
        slot.is_dark_blank = metric.is_dark_blank;
        if let Some(hash_slot) = dhashes.get_mut(pos) {
            *hash_slot = Some(metric.dhash);
        }
    }

    mark_consecutive_duplicates(&mut items, &dhashes);

    let failed_count = u32::try_from(
        items
            .iter()
            .filter(|item| item.local_path.is_none())
            .count(),
    )
    .unwrap_or(u32::MAX);

    if let Some(ctrl) = progress {
        ctrl.set_stage(
            ClassroomSlideExportPhase::Completed,
            analyze_total,
            analyze_total,
        );
    }

    ClassroomSlideExportPlan {
        items,
        failed_count,
    }
}

fn mark_consecutive_duplicates(items: &mut [ClassroomSlideExportItem], dhashes: &[Option<u64>]) {
    let mut prev_active: Option<(usize, u64)> = None;
    for i in 0..items.len() {
        let active = {
            let item = &items[i];
            item.local_path.is_some() && !item.is_iclass_signin && !item.is_dark_blank
        };
        if !active {
            continue;
        }
        let Some(cur_hash) = dhashes.get(i).copied().flatten() else {
            continue;
        };
        if let Some((prev_idx, prev_hash)) = prev_active
            && (prev_hash ^ cur_hash).count_ones() <= DHASH_DUPLICATE_THRESHOLD
            && let Some(prev_item) = items.get_mut(prev_idx)
        {
            prev_item.duplicate_of_next = true;
        }
        prev_active = Some((i, cur_hash));
    }
}

pub(crate) async fn export_pdf(
    image_paths: &[PathBuf],
    dest_path: &Path,
) -> Result<ClassroomSlidePdfReceipt> {
    export_pdf_with_progress(image_paths, dest_path, None).await
}

pub(crate) async fn export_pdf_with_progress(
    image_paths: &[PathBuf],
    dest_path: &Path,
    progress: Option<&ClassroomSlideExportControl>,
) -> Result<ClassroomSlidePdfReceipt> {
    if let Err(err) = check_export_cancelled(progress) {
        mark_export_failed(progress);
        return Err(err);
    }
    if image_paths.is_empty() || image_paths.len() > MAX_SLIDES {
        mark_export_failed(progress);
        return Err(UbaaError::invalid_input(
            "请至少选择 1 页（最多 1000 页）PPT 再导出",
        ));
    }
    let paths: Vec<PathBuf> = image_paths.to_vec();
    let destination = dest_path.to_path_buf();
    let progress_owned = progress.cloned();
    tokio::task::spawn_blocking(move || {
        build_and_write_pdf_with_progress(&paths, &destination, progress_owned.as_ref())
    })
    .await
    .map_err(|_| {
        mark_export_failed(progress);
        UbaaError::new(
            ErrorCode::InternalError,
            ErrorKind::Internal,
            false,
            "PDF 打包任务被中断",
        )
    })?
}

fn build_and_write_pdf_with_progress(
    image_paths: &[PathBuf],
    dest_path: &Path,
    progress: Option<&ClassroomSlideExportControl>,
) -> Result<ClassroomSlidePdfReceipt> {
    let result = build_and_write_pdf_inner(image_paths, dest_path, progress);
    if result.is_err() {
        mark_export_failed(progress);
    }
    result
}

fn build_and_write_pdf_inner(
    image_paths: &[PathBuf],
    dest_path: &Path,
    progress: Option<&ClassroomSlideExportControl>,
) -> Result<ClassroomSlidePdfReceipt> {
    check_export_cancelled(progress)?;
    let parent = dest_path
        .parent()
        .filter(|dir| !dir.as_os_str().is_empty())
        .ok_or_else(|| UbaaError::invalid_input("PDF 保存路径缺少父目录"))?;
    let file_name = dest_path
        .file_name()
        .and_then(|n| n.to_str())
        .filter(|n| !n.is_empty())
        .ok_or_else(|| UbaaError::invalid_input("PDF 文件名无效"))?;
    validate_non_symlink_dir(parent, "PDF 保存目录无效或为符号链接")?;
    if fs::symlink_metadata(dest_path).is_ok() {
        validate_non_symlink_existing_file(dest_path, "目标 PDF 路径不能是符号链接或目录")?;
    }

    let total_pages = u32::try_from(image_paths.len()).unwrap_or(u32::MAX);
    if let Some(ctrl) = progress {
        ctrl.set_stage(ClassroomSlideExportPhase::GeneratingPdf, 0, total_pages);
    }

    let mut doc = Document::with_version("1.5");
    let root_pages_id = doc.new_object_id();
    let mut kids = Vec::with_capacity(image_paths.len());

    for path in image_paths {
        check_export_cancelled(progress)?;
        validate_non_symlink_existing_file(path, "选中的 PPT 图片不存在或为符号链接")?;
        let bytes =
            fs::read(path).map_err(|_| UbaaError::invalid_input("无法读取选中的 PPT 图片"))?;
        if bytes.len() > MAX_SINGLE_IMAGE_BYTES {
            return Err(UbaaError::invalid_input("选中的 PPT 图片大小超过限制"));
        }
        let page_id = append_image_page(&mut doc, root_pages_id, &bytes)?;
        kids.push(page_id.into());
        if let Some(ctrl) = progress {
            ctrl.increment_completed();
        }
    }

    let total_pages_i64 =
        i64::try_from(kids.len()).map_err(|_| UbaaError::invalid_input("页数无效"))?;
    let page_count = u32::try_from(kids.len()).map_err(|_| UbaaError::invalid_input("页数无效"))?;
    doc.set_object(
        root_pages_id,
        dictionary! { "Type" => "Pages", "Kids" => kids, "Count" => total_pages_i64 },
    );
    let catalog = doc.add_object(dictionary! { "Type" => "Catalog", "Pages" => root_pages_id });
    doc.trailer.set("Root", catalog);

    check_export_cancelled(progress)?;
    if let Some(ctrl) = progress {
        ctrl.set_stage(
            ClassroomSlideExportPhase::WritingPdf,
            page_count,
            page_count,
        );
    }
    let byte_len = write_pdf_atomic(parent, file_name, dest_path, doc)?;
    if let Some(ctrl) = progress {
        ctrl.set_stage(ClassroomSlideExportPhase::Completed, page_count, page_count);
    }
    Ok(ClassroomSlidePdfReceipt {
        page_count,
        byte_len,
    })
}

fn append_image_page(
    doc: &mut Document,
    pages_id: lopdf::ObjectId,
    bytes: &[u8],
) -> Result<lopdf::ObjectId> {
    let (width, height, stream) = encode_pdf_image_stream(bytes)?;

    let page_w = 720.0_f64;
    let page_h = page_w * f64::from(height) / f64::from(width);
    #[expect(
        clippy::cast_possible_truncation,
        reason = "PDF MediaBox 坐标采用 IEEE-754 单精度"
    )]
    let (w_pt, h_pt) = (page_w as f32, page_h as f32);

    let content = Content {
        operations: vec![
            Operation::new("q", vec![]),
            Operation::new(
                "cm",
                vec![
                    w_pt.into(),
                    0.into(),
                    0.into(),
                    h_pt.into(),
                    0.into(),
                    0.into(),
                ],
            ),
            Operation::new("Do", vec![Object::Name(b"Image".to_vec())]),
            Operation::new("Q", vec![]),
        ],
    };
    let encoded = content
        .encode()
        .map_err(|_| UbaaError::invalid_input("无法编码 PDF 页面内容"))?;
    let image_id = doc.add_object(stream);
    let content_id = doc.add_object(Stream::new(dictionary! {}, encoded));
    Ok(doc.add_object(dictionary! {
        "Type" => "Page", "Parent" => pages_id, "Contents" => content_id,
        "MediaBox" => vec![0.into(), 0.into(), w_pt.into(), h_pt.into()],
        "Resources" => dictionary! { "XObject" => dictionary! { "Image" => image_id } },
    }))
}

fn encode_pdf_image_stream(bytes: &[u8]) -> Result<(u32, u32, Stream)> {
    let mut reader = ImageReader::new(Cursor::new(bytes))
        .with_guessed_format()
        .map_err(|_| UbaaError::invalid_input("无法识别 PPT 图片格式"))?;
    let format = reader
        .format()
        .ok_or_else(|| UbaaError::invalid_input("无法识别 PPT 图片格式"))?;
    if !matches!(format, ImageFormat::Jpeg | ImageFormat::Png) {
        return Err(UbaaError::invalid_input("仅支持将 JPEG 或 PNG 导出为 PDF"));
    }
    let mut limits = Limits::default();
    limits.max_image_width = Some(MAX_IMAGE_DIMENSION);
    limits.max_image_height = Some(MAX_IMAGE_DIMENSION);
    limits.max_alloc = Some(MAX_IMAGE_ALLOC);
    reader.limits(limits);
    let mut decoder = reader
        .into_decoder()
        .map_err(|_| UbaaError::invalid_input("无法解析 PPT 图片"))?;
    let (raw_w, raw_h) = decoder.dimensions();
    if raw_w == 0 || raw_h == 0 || u64::from(raw_w) * u64::from(raw_h) > 64_000_000 {
        return Err(UbaaError::invalid_input("PPT 图片尺寸无效"));
    }
    let color_type = decoder.color_type();
    let orientation = decoder
        .orientation()
        .map_err(|_| UbaaError::invalid_input("无法读取图片方向"))?;

    if format == ImageFormat::Jpeg
        && orientation == Orientation::NoTransforms
        && matches!(color_type, ColorType::Rgb8 | ColorType::L8)
        && is_baseline_jpeg(bytes)
    {
        let space = if color_type == ColorType::L8 {
            "DeviceGray"
        } else {
            "DeviceRGB"
        };
        let mut attributes = dictionary! {
            "Type" => "XObject", "Subtype" => "Image", "ColorSpace" => space,
            "Width" => raw_w, "Height" => raw_h, "BitsPerComponent" => 8,
        };
        attributes.set("Filter", Object::Name(b"DCTDecode".to_vec()));
        return Ok((raw_w, raw_h, Stream::new(attributes, bytes.to_vec())));
    }

    let mut photo = DynamicImage::from_decoder(decoder)
        .map_err(|_| UbaaError::invalid_input("无法解码 PPT 图片"))?;
    photo.apply_orientation(orientation);
    let (w, h) = (photo.width(), photo.height());
    if w == 0 || h == 0 {
        return Err(UbaaError::invalid_input("PPT 图片尺寸无效"));
    }
    let mut attributes = dictionary! {
        "Type" => "XObject", "Subtype" => "Image", "ColorSpace" => "DeviceRGB",
        "Width" => w, "Height" => h, "BitsPerComponent" => 8,
    };
    let stream = if format == ImageFormat::Jpeg {
        let mut jpeg = Vec::new();
        JpegEncoder::new_with_quality(&mut jpeg, 94)
            .encode_image(&photo.into_rgb8())
            .map_err(|_| UbaaError::invalid_input("无法重编码 PPT 图片"))?;
        attributes.set("Filter", Object::Name(b"DCTDecode".to_vec()));
        Stream::new(attributes, jpeg)
    } else {
        let rgb = if photo.color().has_alpha() {
            photo
                .into_rgba8()
                .pixels()
                .flat_map(|pixel| {
                    let alpha = u16::from(pixel[3]);
                    [pixel[0], pixel[1], pixel[2]].map(|c| {
                        u8::try_from((u16::from(c) * alpha + 255 * (255 - alpha) + 127) / 255)
                            .unwrap_or(255)
                    })
                })
                .collect()
        } else {
            photo.into_rgb8().into_raw()
        };
        let mut s = Stream::new(attributes, rgb);
        s.compress()
            .map_err(|_| UbaaError::invalid_input("无法压缩 PNG 图像"))?;
        s
    };
    Ok((w, h, stream))
}

fn is_baseline_jpeg(bytes: &[u8]) -> bool {
    if bytes.len() < 4 || bytes[0] != 0xFF || bytes[1] != 0xD8 {
        return false;
    }
    let mut i = 2_usize;
    let mut saw_sof0 = false;
    while i < bytes.len() {
        while i < bytes.len() && bytes[i] != 0xFF {
            i += 1;
        }
        while i < bytes.len() && bytes[i] == 0xFF {
            i += 1;
        }
        if i >= bytes.len() {
            break;
        }
        let marker = bytes[i];
        i += 1;
        match marker {
            0x00 | 0x01 | 0xD0..=0xD8 => {}
            // SOS 或 EOI 之后为压缩扫描流/结尾，停止头部扫描。
            0xDA | 0xD9 => break,
            0xC0 => {
                saw_sof0 = true;
                if i + 1 >= bytes.len() {
                    return false;
                }
                let len = usize::from(u16::from_be_bytes([bytes[i], bytes[i + 1]]));
                if len < 2 || i + len > bytes.len() {
                    return false;
                }
                i += len;
            }
            0xC1..=0xC3 | 0xC5..=0xC7 | 0xC9..=0xCB | 0xCD..=0xCF => return false,
            _ => {
                if i + 1 >= bytes.len() {
                    return false;
                }
                let len = usize::from(u16::from_be_bytes([bytes[i], bytes[i + 1]]));
                if len < 2 || i + len > bytes.len() {
                    return false;
                }
                i += len;
            }
        }
    }
    saw_sof0
}

fn create_temp_pdf_file(parent: &Path, file_name: &str) -> Result<(PathBuf, File)> {
    for _ in 0..MAX_TEMP_ATTEMPTS {
        let seq = NEXT_TEMP_SEQ.fetch_add(1, Ordering::Relaxed);
        let temp = parent.join(format!(".{file_name}.{}.{seq}.tmp", std::process::id()));
        let mut opts = OpenOptions::new();
        opts.write(true).create_new(true);
        match opts.open(&temp) {
            Ok(file) => return Ok((temp, file)),
            Err(e) if e.kind() == std::io::ErrorKind::AlreadyExists => {}
            Err(_) => return Err(UbaaError::invalid_input("无法在目标目录创建 PDF 临时文件")),
        }
    }
    Err(UbaaError::invalid_input("无法分配 PDF 临时文件"))
}

fn write_pdf_atomic(
    parent: &Path,
    file_name: &str,
    dest_path: &Path,
    mut doc: Document,
) -> Result<u64> {
    let (temp_path, file) = create_temp_pdf_file(parent, file_name)?;
    let guard = TempFileGuard::new(temp_path.clone());
    let mut writer = std::io::BufWriter::new(file);
    doc.save_to(&mut writer).map_err(|_| {
        UbaaError::new(
            ErrorCode::InternalError,
            ErrorKind::Internal,
            false,
            "生成 PPT PDF 文档失败",
        )
    })?;
    drop(doc);
    let file = writer
        .into_inner()
        .map_err(|_| UbaaError::invalid_input("写入 PDF 文件失败"))?;
    file.sync_all()
        .map_err(|_| UbaaError::invalid_input("写入 PDF 文件失败"))?;
    let byte_len = file
        .metadata()
        .map_err(|_| UbaaError::invalid_input("写入 PDF 文件失败"))?
        .len();
    drop(file);
    if fs::symlink_metadata(dest_path).is_ok() {
        validate_non_symlink_existing_file(dest_path, "目标 PDF 路径不能是符号链接或目录")?;
    }
    fs::rename(&temp_path, dest_path).map_err(|_| UbaaError::invalid_input("保存 PDF 文件失败"))?;
    guard.persist();
    Ok(byte_len)
}

#[cfg(test)]
mod tests {
    use std::path::PathBuf;

    use image::codecs::jpeg::JpegEncoder;
    use image::{DynamicImage, GrayImage, ImageFormat, Luma, Rgb, RgbImage};
    use lopdf::Document;

    use super::*;
    use crate::test_tmp::test_temp_dir;

    const OTHER_QR_MATRIX: [u32; 25] = [
        0x01fc_347f,
        0x0104_cd41,
        0x0174_125d,
        0x0175_1b5d,
        0x0175_855d,
        0x0104_3c41,
        0x01fd_557f,
        0x6300,
        0x018e_ac18,
        0x00d2_97be,
        0x0044_432b,
        0x00f1_9569,
        0x00e4_b361,
        0x0161_8b22,
        0x017c_b67b,
        0x0178_a4ed,
        0x013e_adf4,
        0x0001_1910,
        0x01fd_2d51,
        0x0105_9712,
        0x0174_1ff7,
        0x0174_85c3,
        0x0174_360d,
        0x0105_e3b1,
        0x01fd_1d49,
    ];

    fn encode_jpeg(img: &DynamicImage) -> Vec<u8> {
        let mut out = Vec::new();
        JpegEncoder::new_with_quality(&mut out, 90)
            .encode_image(&img.to_rgb8())
            .unwrap();
        out
    }

    fn encode_png(img: &DynamicImage) -> Vec<u8> {
        let mut out = Cursor::new(Vec::new());
        img.write_to(&mut out, ImageFormat::Png).unwrap();
        out.into_inner()
    }

    fn render_qr_jpeg(matrix: &[u32; 25]) -> Vec<u8> {
        let scale = 8_u32;
        let border = 4_u32;
        let side = (25 + border * 2) * scale;
        let mut canvas = GrayImage::from_pixel(320, side.max(280), Luma([245]));
        for row in 0..25_u32 {
            let bits = matrix[usize::try_from(row).unwrap()];
            for col in 0..25_u32 {
                let dark = ((bits >> (24 - col)) & 1) == 1;
                if !dark {
                    continue;
                }
                let x0 = (col + border) * scale;
                let y0 = (row + border) * scale;
                for dy in 0..scale {
                    for dx in 0..scale {
                        canvas.put_pixel(x0 + dx, y0 + dy, Luma([0]));
                    }
                }
            }
        }
        encode_jpeg(&DynamicImage::ImageLuma8(canvas))
    }

    fn patterned_slide(variant: u8) -> Vec<u8> {
        let mut img = RgbImage::from_pixel(320, 180, Rgb([240, 244, 248]));
        for y in 20..50 {
            for x in 20..260 {
                img.put_pixel(x, y, Rgb([20, 60, 130]));
            }
        }
        let stripe_y = match variant {
            0 => (70..90, 40..200),
            1 => (70..90, 40..202),
            _ => (110..160, 60..300),
        };
        for y in stripe_y.0 {
            for x in stripe_y.1.clone() {
                let color = if variant == 2 {
                    Rgb([180, 40, 40])
                } else {
                    Rgb([30, 30, 30])
                };
                img.put_pixel(x, y, color);
            }
        }
        encode_jpeg(&DynamicImage::ImageRgb8(img))
    }

    fn dark_blank_slide() -> Vec<u8> {
        let mut img = RgbImage::from_pixel(320, 180, Rgb([4, 4, 4]));
        for y in 75..90 {
            for x in 110..170 {
                img.put_pixel(x, y, Rgb([190, 190, 190]));
            }
        }
        encode_jpeg(&DynamicImage::ImageRgb8(img))
    }

    fn dark_themed_content_slide() -> Vec<u8> {
        let mut img = RgbImage::from_pixel(320, 180, Rgb([28, 32, 38]));
        for y in 30..150 {
            for x in 30..290 {
                if (x + y) % 3 == 0 {
                    img.put_pixel(x, y, Rgb([210, 220, 235]));
                }
            }
        }
        encode_jpeg(&DynamicImage::ImageRgb8(img))
    }

    #[test]
    fn validates_slide_urls_and_rejects_untrusted_origins() {
        assert!(
            validate_slide_image_url(
                "https://resource.msa.buaa.edu.cn/play/2//ai3/ppt/20261201/abc/1234.jpg"
            )
            .is_ok()
        );
        for bad in [
            "http://resource.msa.buaa.edu.cn/a.jpg",
            "https://evil.example/a.jpg",
            "https://resource.msa.buaa.edu.cn:8443/a.jpg",
            "https://user@resource.msa.buaa.edu.cn/a.jpg",
            "https://resource.msa.buaa.edu.cn/a\\b.jpg",
            "https://resource.msa.buaa.edu.cn/a.jpg\n",
        ] {
            assert_eq!(
                validate_slide_image_url(bad).unwrap_err().code,
                ErrorCode::InvalidInput
            );
        }
    }

    #[test]
    fn analyzes_signin_qr_other_qr_dark_blank_and_consecutive_duplicates() {
        let iclass_png = include_bytes!("../../../../../fixtures/signin/scan-qr.png").to_vec();
        let other_qr_jpg = render_qr_jpeg(&OTHER_QR_MATRIX);
        let slide_a1 = patterned_slide(0);
        let slide_a2 = patterned_slide(1);
        let slide_b = patterned_slide(2);
        let dark_blank = dark_blank_slide();
        let dark_content = dark_themed_content_slide();

        let dir = test_temp_dir("slides-analyze").unwrap();
        let payloads = [
            (0_u32, iclass_png, "png"),
            (1, other_qr_jpg, "jpg"),
            (2, slide_a1, "jpg"),
            (3, slide_a2, "jpg"),
            (4, dark_content, "jpg"),
            (5, slide_b, "jpg"),
            (6, dark_blank, "jpg"),
        ];
        let mut ready = Vec::new();
        for (index, bytes, ext) in payloads {
            let path = dir.path().join(format!("{index:04}.{ext}"));
            fs::write(&path, &bytes).unwrap();
            ready.push(DownloadedItem { index, path, bytes });
        }

        let plan = analyze_ready_slides_with_progress(8, &ready, None);
        assert_eq!(plan.items.len(), 8);
        assert_eq!(plan.failed_count, 1);
        assert!(plan.items[7].local_path.is_none());

        assert!(plan.items[0].is_iclass_signin);
        assert!(!plan.items[0].has_other_qr);
        assert!(!plan.items[0].is_dark_blank);
        assert!(!plan.items[0].duplicate_of_next);

        assert!(!plan.items[1].is_iclass_signin);
        assert!(plan.items[1].has_other_qr);

        // slide_a1 与 slide_a2 连续高度相似，只折叠前一张，保留组内最后一张。
        assert!(plan.items[2].duplicate_of_next);
        assert!(!plan.items[3].duplicate_of_next);

        assert!(!plan.items[4].is_dark_blank);
        assert!(!plan.items[5].duplicate_of_next);
        assert!(plan.items[6].is_dark_blank);
    }

    #[test]
    fn exports_multi_page_pdf_with_16_9_aspect_and_rejects_symlinks() {
        let dir = test_temp_dir("slides-pdf").unwrap();
        let jpg_path = dir.path().join("0000.jpg");
        let png_path = dir.path().join("0001.png");
        fs::write(&jpg_path, patterned_slide(0)).unwrap();
        fs::write(
            &png_path,
            encode_png(&DynamicImage::ImageRgb8(RgbImage::from_pixel(
                160,
                90,
                Rgb([40, 120, 200]),
            ))),
        )
        .unwrap();

        let dest = dir.path().join("slides.pdf");
        let receipt =
            build_and_write_pdf_with_progress(&[jpg_path.clone(), png_path], &dest, None).unwrap();
        assert_eq!(receipt.page_count, 2);
        assert!(receipt.byte_len > 0);

        let pdf = Document::load(&dest).unwrap();
        let pages = pdf.get_pages();
        assert_eq!(pages.len(), 2);
        for page_id in pages.values() {
            let page = pdf.get_dictionary(*page_id).unwrap();
            let media_box = page.get(b"MediaBox").unwrap().as_array().unwrap();
            let width = media_box[2].as_float().unwrap();
            let height = media_box[3].as_float().unwrap();
            assert!((width - 720.0).abs() < 0.01);
            assert!((height - 405.0).abs() < 0.1);
            assert_eq!(pdf.get_page_images(*page_id).unwrap().len(), 1);
        }

        #[cfg(unix)]
        {
            let link = dir.path().join("link.jpg");
            std::os::unix::fs::symlink(&jpg_path, &link).unwrap();
            let err = build_and_write_pdf_with_progress(&[PathBuf::from(&link)], &dest, None)
                .unwrap_err();
            assert_eq!(err.code, ErrorCode::InvalidInput);
        }
    }

    #[test]
    fn tracks_analyze_and_pdf_progress_and_respects_cancellation() {
        let dir = test_temp_dir("slides-progress").unwrap();
        let slide0 = patterned_slide(0);
        let slide1 = patterned_slide(2);
        let p0 = dir.path().join("0000.jpg");
        let p1 = dir.path().join("0001.jpg");
        fs::write(&p0, &slide0).unwrap();
        fs::write(&p1, &slide1).unwrap();
        let ready = vec![
            DownloadedItem {
                index: 0,
                path: p0.clone(),
                bytes: slide0,
            },
            DownloadedItem {
                index: 1,
                path: p1.clone(),
                bytes: slide1,
            },
        ];

        let analyze_ctrl = ClassroomSlideExportControl::new();
        let plan = analyze_ready_slides_with_progress(2, &ready, Some(&analyze_ctrl));
        assert_eq!(plan.failed_count, 0);
        assert_eq!(
            analyze_ctrl.progress(),
            crate::domain::spoc_classroom::ClassroomSlideExportProgress {
                phase: ClassroomSlideExportPhase::Completed,
                completed: 2,
                total: 2,
            }
        );

        let pdf_ctrl = ClassroomSlideExportControl::new();
        let dest = dir.path().join("out.pdf");
        let receipt =
            build_and_write_pdf_with_progress(&[p0.clone(), p1.clone()], &dest, Some(&pdf_ctrl))
                .unwrap();
        assert_eq!(receipt.page_count, 2);
        assert_eq!(
            pdf_ctrl.progress(),
            crate::domain::spoc_classroom::ClassroomSlideExportProgress {
                phase: ClassroomSlideExportPhase::Completed,
                completed: 2,
                total: 2,
            }
        );

        pdf_ctrl.cancel();
        let cancelled_err =
            build_and_write_pdf_with_progress(&[p0, p1], &dest, Some(&pdf_ctrl)).unwrap_err();
        assert_eq!(cancelled_err.code, ErrorCode::InvalidInput);
        assert_eq!(pdf_ctrl.progress().phase, ClassroomSlideExportPhase::Failed);

        let rt = tokio::runtime::Builder::new_current_thread()
            .enable_all()
            .build()
            .unwrap();
        let prepare_ctrl = ClassroomSlideExportControl::new();
        prepare_ctrl.cancel();
        let work_dir = dir.path().join("work");
        fs::create_dir_all(&work_dir).unwrap();
        let err = rt
            .block_on(prepare_export_with_progress(
                &["https://resource.msa.buaa.edu.cn/a.jpg".to_owned()],
                &work_dir,
                Some(&prepare_ctrl),
            ))
            .unwrap_err();
        assert_eq!(err.code, ErrorCode::InvalidInput);
        assert_eq!(
            prepare_ctrl.progress().phase,
            ClassroomSlideExportPhase::Failed
        );
    }
}
