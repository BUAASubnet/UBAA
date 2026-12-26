//! 随手拍照片上传规范化与安全下载判定。

use std::io::Cursor;

use base64::Engine as _;
use image::{
    DynamicImage, ImageDecoder as _, ImageFormat, ImageReader, Limits, codecs::jpeg::JpegEncoder,
    imageops::FilterType,
};

use crate::domain::{RepairImage, RepairPhotoUpload};
use crate::error::Result;

use super::http::invalid_response;

const MAX_DOWNLOAD_BYTES: usize = 32 * 1024 * 1024;
const MAX_SOURCE_DIMENSION: u32 = 16_384;
const MAX_SOURCE_PIXELS: u64 = 64_000_000;
const MAX_SOURCE_ALLOCATION: u64 = 256 * 1024 * 1024;
const MAX_SIDE: u32 = 1_500;
const JPEG_QUALITY: u8 = 60;
const PHOTO_SEPARATOR: &str = "|||";

pub(crate) fn normalize_upload_photos(photos: &[RepairPhotoUpload]) -> Result<String> {
    RepairPhotoUpload::validate_all(photos)?;
    let mut encoded = Vec::with_capacity(photos.len());
    for photo in photos {
        encoded.push(encode_upload_photo(photo)?);
    }
    Ok(encoded.join(PHOTO_SEPARATOR))
}

fn encode_upload_photo(photo: &RepairPhotoUpload) -> Result<String> {
    let mut reader = ImageReader::new(Cursor::new(&photo.bytes))
        .with_guessed_format()
        .map_err(|_| super::http::invalid_input("无法识别照片格式"))?;
    let format = reader
        .format()
        .ok_or_else(|| super::http::invalid_input("无法识别照片格式"))?;
    let declared = photo.normalized_mime_type();
    if !matches!(
        (format, declared),
        (ImageFormat::Jpeg, Some("image/jpeg")) | (ImageFormat::Png, Some("image/png"))
    ) {
        return Err(super::http::invalid_input("照片格式与声明类型不匹配"));
    }
    let mut limits = Limits::default();
    limits.max_image_width = Some(MAX_SOURCE_DIMENSION);
    limits.max_image_height = Some(MAX_SOURCE_DIMENSION);
    limits.max_alloc = Some(MAX_SOURCE_ALLOCATION);
    reader.limits(limits);
    let mut decoder = reader
        .into_decoder()
        .map_err(|_| super::http::invalid_input("无法解析照片"))?;
    let (width, height) = decoder.dimensions();
    if width == 0 || height == 0 || u64::from(width) * u64::from(height) > MAX_SOURCE_PIXELS {
        return Err(super::http::invalid_input("照片尺寸无效"));
    }
    let orientation = decoder
        .orientation()
        .map_err(|_| super::http::invalid_input("无法读取照片方向"))?;
    let mut image = DynamicImage::from_decoder(decoder)
        .map_err(|_| super::http::invalid_input("无法解码照片"))?;
    image.apply_orientation(orientation);
    let rgb = flatten_alpha(image)?;
    let rgb = downscale_if_needed(rgb);
    let mut output = Vec::new();
    JpegEncoder::new_with_quality(&mut output, JPEG_QUALITY)
        .encode_image(&rgb)
        .map_err(|_| super::http::invalid_input("无法重编码照片"))?;
    Ok(format!(
        "data:image/jpeg;base64,{}",
        base64::engine::general_purpose::STANDARD.encode(output)
    ))
}

fn flatten_alpha(image: DynamicImage) -> Result<image::RgbImage> {
    if !image.color().has_alpha() {
        return Ok(image.into_rgb8());
    }
    let rgba = image.into_rgba8();
    let (width, height) = rgba.dimensions();
    let mut raw = Vec::with_capacity((width as usize) * (height as usize) * 3);
    for pixel in rgba.pixels() {
        let alpha = u16::from(pixel[3]);
        for channel in 0..3 {
            let value = (u16::from(pixel[channel]) * alpha + 255 * (255 - alpha) + 127) / 255;
            raw.push(u8::try_from(value).unwrap_or(255));
        }
    }
    image::RgbImage::from_raw(width, height, raw)
        .ok_or_else(|| super::http::invalid_input("无法处理照片透明通道"))
}

fn downscale_if_needed(image: image::RgbImage) -> image::RgbImage {
    let (width, height) = image.dimensions();
    let longest = width.max(height);
    if longest <= MAX_SIDE {
        return image;
    }
    let target_width = scaled_dimension(width, longest);
    let target_height = scaled_dimension(height, longest);
    image::imageops::resize(&image, target_width, target_height, FilterType::Lanczos3)
}

fn scaled_dimension(value: u32, longest: u32) -> u32 {
    let numerator = u64::from(value) * u64::from(MAX_SIDE);
    let rounded = (numerator + u64::from(longest) / 2) / u64::from(longest);
    u32::try_from(rounded.clamp(1, u64::from(MAX_SIDE))).unwrap_or(MAX_SIDE)
}

pub(crate) fn decode_download_image(bytes: &[u8]) -> Result<RepairImage> {
    if bytes.is_empty() || bytes.len() > MAX_DOWNLOAD_BYTES {
        return Err(invalid_response());
    }
    let content_type = if bytes.starts_with(&[0xff, 0xd8, 0xff]) {
        "image/jpeg"
    } else if bytes.starts_with(&[0x89, b'P', b'N', b'G', 0x0d, 0x0a, 0x1a, 0x0a]) {
        "image/png"
    } else if bytes.starts_with(b"GIF87a") || bytes.starts_with(b"GIF89a") {
        "image/gif"
    } else if bytes.len() >= 12 && &bytes[0..4] == b"RIFF" && &bytes[8..12] == b"WEBP" {
        "image/webp"
    } else {
        return Err(invalid_response());
    };
    Ok(RepairImage {
        bytes: bytes.to_vec(),
        content_type: Some(content_type.into()),
    })
}
