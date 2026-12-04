#[cfg(unix)]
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
        let err =
            build_and_write_pdf_with_progress(&[PathBuf::from(&link)], &dest, None).unwrap_err();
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
