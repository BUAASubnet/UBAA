#[cfg(unix)]
use std::path::PathBuf;

use image::codecs::jpeg::JpegEncoder;
use image::{DynamicImage, GrayImage, ImageFormat, Luma, Rgb, RgbImage};
use lopdf::Document;

use super::*;
use ubaa_test_support::test_temp_dir;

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

struct SlideWarnings(std::sync::mpsc::Sender<std::collections::BTreeMap<String, String>>);

impl tracing::Subscriber for SlideWarnings {
    fn enabled(&self, metadata: &tracing::Metadata<'_>) -> bool {
        metadata.level() == &tracing::Level::WARN && metadata.target().ends_with("::slides_export")
    }

    fn event(&self, event: &tracing::Event<'_>) {
        let mut fields = std::collections::BTreeMap::new();
        event.record(
            &mut |field: &tracing::field::Field, value: &dyn std::fmt::Debug| {
                fields.insert(field.name().to_owned(), format!("{value:?}"));
            },
        );
        self.0.send(fields).unwrap();
    }

    fn new_span(&self, _: &tracing::span::Attributes<'_>) -> tracing::span::Id {
        tracing::span::Id::from_u64(1)
    }
    fn record(&self, _: &tracing::span::Id, _: &tracing::span::Record<'_>) {}
    fn record_follows_from(&self, _: &tracing::span::Id, _: &tracing::span::Id) {}
    fn enter(&self, _: &tracing::span::Id) {}
    fn exit(&self, _: &tracing::span::Id) {}
}

#[tokio::test]
async fn disk_pipeline_keeps_page_order_and_isolates_corrupt_images() {
    let dir = test_temp_dir("slides-disk").unwrap();
    let total = AtomicU64::new(0);
    let mut files = Vec::new();
    for index in [2, 0, 1] {
        let bytes = patterned_slide(index);
        let file = save_slide(index.into(), dir.path(), &total, bytes.clone())
            .await
            .unwrap();
        assert_eq!(fs::read(&file.path).unwrap(), bytes);
        files.push(file);
    }
    fs::write(dir.path().join("0001.jpg"), b"broken").unwrap();
    let (sender, warnings) = std::sync::mpsc::channel();
    let _guard = tracing::subscriber::set_default(SlideWarnings(sender));
    let plan = analyze_ready_slides_with_progress(3, files, None)
        .await
        .unwrap();
    let warning = warnings.try_recv().unwrap();
    assert_eq!(warning.len(), 4);
    assert_eq!(warning["index"], "1");
    assert_eq!(warning["attempt"], "1");
    assert_eq!(warning["reason"], "Decode");
    assert_eq!(warning["message"], "课堂 PPT 分析失败");
    assert!(warnings.try_recv().is_err());
    assert_eq!(plan.failed_count, 1);
    assert!(plan.items[1].local_path.is_none());
    assert_eq!(
        plan.items[0].byte_len,
        i64::try_from(patterned_slide(0).len()).unwrap()
    );
    assert!(
        plan.items[2]
            .local_path
            .as_ref()
            .unwrap()
            .ends_with("0002.jpg")
    );
    total.store(MAX_TOTAL_IMAGE_BYTES as u64, Ordering::Relaxed);
    assert!(matches!(
        save_slide(3, dir.path(), &total, patterned_slide(0)).await,
        Err(SlideFailure::TotalLimit)
    ));
    assert!(!dir.path().join("0003.jpg").exists());
}

#[tokio::test]
async fn analyzes_signin_qr_other_qr_dark_blank_and_consecutive_duplicates() {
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
        ready.push(SlideFile {
            index,
            path,
            byte_len: bytes.len() as u64,
        });
    }

    let plan = analyze_ready_slides_with_progress(8, ready, None)
        .await
        .unwrap();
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
        let err =
            build_and_write_pdf_with_progress(&[PathBuf::from(&link)], &dest, None).unwrap_err();
        assert_eq!(err.code, ErrorCode::InvalidInput);
    }
}

#[tokio::test]
async fn tracks_analyze_and_pdf_progress_and_respects_cancellation() {
    let dir = test_temp_dir("slides-progress").unwrap();
    let slide0 = patterned_slide(0);
    let slide1 = patterned_slide(2);
    let p0 = dir.path().join("0000.jpg");
    let p1 = dir.path().join("0001.jpg");
    fs::write(&p0, &slide0).unwrap();
    fs::write(&p1, &slide1).unwrap();
    let ready = vec![
        SlideFile {
            index: 0,
            path: p0.clone(),
            byte_len: slide0.len() as u64,
        },
        SlideFile {
            index: 1,
            path: p1.clone(),
            byte_len: slide1.len() as u64,
        },
    ];

    let analyze_ctrl = ClassroomSlideExportControl::new();
    let plan = analyze_ready_slides_with_progress(2, ready, Some(&analyze_ctrl))
        .await
        .unwrap();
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
    assert_eq!(
        cancelled_err.diagnostic().reason.as_deref(),
        Some("cancelled")
    );
    assert_eq!(pdf_ctrl.progress().phase, ClassroomSlideExportPhase::Failed);

    let prepare_ctrl = ClassroomSlideExportControl::new();
    prepare_ctrl.cancel();
    let work_dir = dir.path().join("work");
    fs::create_dir_all(&work_dir).unwrap();
    let err = prepare_export_with_progress(
        &["https://resource.msa.buaa.edu.cn/a.jpg".to_owned()],
        &work_dir,
        Some(&prepare_ctrl),
    )
    .await
    .unwrap_err();
    assert_eq!(err.code, ErrorCode::InvalidInput);
    assert_eq!(
        prepare_ctrl.progress().phase,
        ClassroomSlideExportPhase::Failed
    );
}

fn fill_rect(img: &mut RgbImage, x0: u32, y0: u32, x1: u32, y1: u32, color: Rgb<u8>) {
    for y in y0..y1 {
        for x in x0..x1 {
            img.put_pixel(x, y, color);
        }
    }
}

fn pillarboxed_template() -> RgbImage {
    let mut img = RgbImage::from_pixel(320, 180, Rgb([216, 212, 214]));
    // 4:3 内容居中嵌入 16:9 画布，左右保留黑边，模拟真实录播画面。
    fill_rect(&mut img, 0, 0, 40, 180, Rgb([4, 4, 4]));
    fill_rect(&mut img, 280, 0, 320, 180, Rgb([4, 4, 4]));
    // 固定页眉 Logo 与页脚细线
    fill_rect(&mut img, 48, 6, 86, 16, Rgb([140, 45, 75]));
    fill_rect(&mut img, 40, 20, 280, 21, Rgb([130, 130, 150]));
    fill_rect(&mut img, 40, 166, 280, 167, Rgb([120, 135, 130]));
    fill_rect(&mut img, 210, 170, 250, 175, Rgb([50, 50, 50]));
    img
}

fn encode_jpeg_quality(img: &DynamicImage, quality: u8) -> Vec<u8> {
    let mut out = Vec::new();
    JpegEncoder::new_with_quality(&mut out, quality)
        .encode_image(&img.to_rgb8())
        .unwrap();
    out
}

#[tokio::test]
async fn consecutive_duplicates_preserve_distinct_pillarboxed_slides_and_covered_content() {
    // Case A: 同 4:3 黑边模板下两张居中排版但内容完全不同的页面，不能因 9x8 糊平而误判重复。
    let mut a1 = pillarboxed_template();
    fill_rect(&mut a1, 128, 52, 192, 66, Rgb([20, 30, 180]));
    let mut a2 = pillarboxed_template();
    fill_rect(&mut a2, 108, 42, 212, 58, Rgb([40, 130, 90]));
    fill_rect(&mut a2, 118, 78, 202, 92, Rgb([25, 25, 25]));
    fill_rect(&mut a2, 100, 112, 220, 124, Rgb([30, 40, 140]));

    // Case B: 满页内容切换到只有页眉页脚的空白页，原有内容大量消失，不能折叠。
    let mut full_text = pillarboxed_template();
    for row in [38_u32, 58, 78, 98, 118, 138] {
        fill_rect(&mut full_text, 64, row, 256, row + 8, Rgb([28, 32, 42]));
    }
    let blank_template = pillarboxed_template();

    // Case C: 实心弹窗/卡片遮盖原有正文第 2-3 行，属于信息丢失，不能折叠。
    let mut before_overlay = pillarboxed_template();
    for row in [42_u32, 64, 86, 108] {
        fill_rect(
            &mut before_overlay,
            68,
            row,
            252,
            row + 8,
            Rgb([25, 28, 35]),
        );
    }
    let mut after_overlay = before_overlay.clone();
    fill_rect(&mut after_overlay, 60, 60, 260, 100, Rgb([235, 238, 240]));

    // Case D1: 浅底真渐进追加（保留前两行，追加后两行）-> 前一页应折叠。
    let mut light_step1 = pillarboxed_template();
    fill_rect(&mut light_step1, 64, 42, 240, 50, Rgb([25, 28, 35]));
    fill_rect(&mut light_step1, 64, 64, 220, 72, Rgb([25, 28, 35]));
    let mut light_step2 = light_step1.clone();
    fill_rect(&mut light_step2, 64, 90, 248, 98, Rgb([180, 30, 30]));
    fill_rect(&mut light_step2, 64, 112, 210, 120, Rgb([25, 28, 35]));

    // Case D2: 深底真渐进追加（保留标题与第 1 行亮字，追加第 2 行亮字）-> 前一页应折叠。
    let mut dark_step1 = RgbImage::from_pixel(320, 180, Rgb([24, 28, 34]));
    fill_rect(&mut dark_step1, 48, 28, 220, 40, Rgb([220, 228, 240]));
    fill_rect(&mut dark_step1, 56, 62, 260, 72, Rgb([205, 215, 230]));
    let mut dark_step2 = dark_step1.clone();
    fill_rect(&mut dark_step2, 56, 94, 250, 104, Rgb([205, 215, 230]));

    // Case E: 同画面以不同 JPEG 质量重压缩（存在轻微压缩噪点）-> 应折叠。
    let dup_hi = encode_jpeg_quality(&DynamicImage::ImageRgb8(full_text.clone()), 90);
    let dup_lo = encode_jpeg_quality(&DynamicImage::ImageRgb8(full_text.clone()), 75);

    let dir = test_temp_dir("slides-dup-regression").unwrap();
    let payloads = [
        (0_u32, encode_jpeg(&DynamicImage::ImageRgb8(a1))),
        (1, encode_jpeg(&DynamicImage::ImageRgb8(a2))),
        (2, encode_jpeg(&DynamicImage::ImageRgb8(full_text))),
        (3, encode_jpeg(&DynamicImage::ImageRgb8(blank_template))),
        (4, encode_jpeg(&DynamicImage::ImageRgb8(before_overlay))),
        (5, encode_jpeg(&DynamicImage::ImageRgb8(after_overlay))),
        (6, encode_jpeg(&DynamicImage::ImageRgb8(light_step1))),
        (7, encode_jpeg(&DynamicImage::ImageRgb8(light_step2))),
        (8, encode_jpeg(&DynamicImage::ImageRgb8(dark_step1))),
        (9, encode_jpeg(&DynamicImage::ImageRgb8(dark_step2))),
        (10, dup_hi),
        (11, dup_lo),
    ];

    let mut ready = Vec::new();
    for (index, bytes) in payloads {
        let path = dir.path().join(format!("{index:04}.jpg"));
        fs::write(&path, &bytes).unwrap();
        ready.push(SlideFile {
            index,
            path,
            byte_len: bytes.len() as u64,
        });
    }

    let plan = analyze_ready_slides_with_progress(12, ready, None)
        .await
        .unwrap();
    assert!(
        !plan.items[0].duplicate_of_next,
        "Case A: 不同 4:3 黑边页不应误折叠"
    );
    assert!(
        !plan.items[2].duplicate_of_next,
        "Case B: 满页切空白模板页不应误折叠"
    );
    assert!(
        !plan.items[4].duplicate_of_next,
        "Case C: 弹窗遮盖旧内容不应误折叠"
    );
    assert!(
        plan.items[6].duplicate_of_next,
        "Case D1: 浅底真渐进追加应折叠前一页"
    );
    assert!(!plan.items[7].duplicate_of_next);
    assert!(
        plan.items[8].duplicate_of_next,
        "Case D2: 深底真渐进追加应折叠前一页"
    );
    assert!(!plan.items[9].duplicate_of_next);
    assert!(
        plan.items[10].duplicate_of_next,
        "Case E: 同页重压缩重复帧应折叠前一页"
    );
    assert!(!plan.items[11].duplicate_of_next);
}

#[test]
fn 图片下载区分网络故障服务不可用和格式异常() {
    assert_eq!(
        SlideFailure::Request.into_error().code,
        ErrorCode::NetworkError
    );
    let error = SlideFailure::Http(503).into_error();
    assert_eq!(error.code, ErrorCode::UpstreamUnavailable);
    assert!(error.retryable);
    assert_eq!(error.diagnostic().status, Some(503));
    let error = SlideFailure::UnsupportedFormat.into_error();
    assert_eq!(error.code, ErrorCode::UpstreamChanged);
    assert!(!error.retryable);
    assert_eq!(
        error.diagnostic().reason.as_deref(),
        Some("image_format_invalid")
    );
}
