use std::io::Cursor;

use image::{ImageFormat, ImageReader, Limits};
use url::Url;

use crate::{
    domain::ScannedSigninQr,
    error::{Result, UbaaError},
};

const SCAN_PATH: &str = "/app/course/stu_scan_sign.action";
const ICLASS_BASE: &str = "https://iclass.buaa.edu.cn:8346/";
const MAX_IMAGE_BYTES: usize = 16 * 1024 * 1024;
const MAX_IMAGE_DIMENSION: u32 = 4096;
const MAX_IMAGE_ALLOC: u64 = 128 * 1024 * 1024;

pub(crate) fn parse_scan_qr(raw: &str) -> Result<ScannedSigninQr> {
    let raw = raw.trim();
    let (target, _) = raw.split_once('?').ok_or_else(invalid_qr)?;
    if raw.bytes().any(|byte| byte.is_ascii_control()) || target.contains('\\') {
        return Err(invalid_qr());
    }
    let url = if let Some((scheme, rest)) = target.split_once("://") {
        let (authority, _) = rest.split_once('/').ok_or_else(invalid_qr)?;
        let (host, port) = authority
            .split_once(':')
            .map_or((authority, None), |(host, port)| (host, Some(port)));
        if !(scheme.eq_ignore_ascii_case("https") || scheme.eq_ignore_ascii_case("http"))
            || !host.eq_ignore_ascii_case("iclass.buaa.edu.cn")
            || !matches!(port, None | Some("8081" | "8346" | "8347"))
        {
            return Err(invalid_qr());
        }
        Url::parse(raw)
    } else if target == SCAN_PATH || target == &SCAN_PATH[1..] {
        Url::parse(ICLASS_BASE).and_then(|base| base.join(raw))
    } else {
        return Err(invalid_qr());
    }
    .map_err(|_| invalid_qr())?;
    if !url.path().ends_with(SCAN_PATH) {
        return Err(invalid_qr());
    }

    let (mut course_id, mut timestamp) = (None, None);
    for (key, value) in url.query_pairs() {
        match key.as_ref() {
            "courseSchedId" if course_id.is_none() => course_id = Some(value.into_owned()),
            "timestamp" if timestamp.is_none() => timestamp = Some(value.into_owned()),
            "courseSchedId" | "timestamp" => return Err(invalid_qr()),
            _ => {}
        }
    }
    let course_id = course_id
        .filter(|id| {
            !id.is_empty()
                && id
                    .bytes()
                    .all(|byte| byte.is_ascii_alphanumeric() || matches!(byte, b'-' | b'_' | b'.'))
        })
        .ok_or_else(invalid_qr)?;
    let timestamp = timestamp
        .filter(|value| {
            value.bytes().all(|byte| byte.is_ascii_digit()) && value.parse::<u64>().is_ok()
        })
        .ok_or_else(invalid_qr)?;
    Ok(ScannedSigninQr {
        course_id,
        timestamp,
    })
}

pub(crate) fn decode_qr_image(bytes: &[u8]) -> Result<String> {
    if bytes.len() > MAX_IMAGE_BYTES {
        return Err(invalid_image());
    }
    let format = image::guess_format(bytes).map_err(|_| invalid_image())?;
    if !matches!(format, ImageFormat::Jpeg | ImageFormat::Png) {
        return Err(invalid_image());
    }
    let mut limits = Limits::default();
    limits.max_image_width = Some(MAX_IMAGE_DIMENSION);
    limits.max_image_height = Some(MAX_IMAGE_DIMENSION);
    limits.max_alloc = Some(MAX_IMAGE_ALLOC);
    let mut reader = ImageReader::with_format(Cursor::new(bytes), format);
    reader.limits(limits);
    let image = reader.decode().map_err(|_| invalid_image())?.into_luma8();
    let mut prepared = rqrr::PreparedImage::prepare_from_greyscale(
        image.width() as usize,
        image.height() as usize,
        |x, y| image.as_raw()[y * image.width() as usize + x],
    );
    prepared
        .detect_grids()
        .into_iter()
        .find_map(|grid| grid.decode().ok().map(|(_, content)| content))
        .ok_or_else(invalid_image)
}

fn invalid_qr() -> UbaaError {
    UbaaError::invalid_input("该二维码不含有效的 iClass 签到信息")
}

fn invalid_image() -> UbaaError {
    UbaaError::invalid_input(
        "无法读取二维码，请使用不超过 16 MiB、边长不超过 4096 像素的 PNG 或 JPEG 图片",
    )
}
