use crate::AiError;
use base64::{Engine as _, engine::general_purpose::STANDARD};
use rig_core::message::{DocumentSourceKind, Image, ImageMediaType, Message, UserContent};

const MIB: usize = 1024 * 1024;

pub(super) fn message(text: String, images: &[Vec<u8>]) -> Result<Message, AiError> {
    if images.is_empty() {
        return Ok(Message::user(text));
    }
    if images.len() > 4
        || images.iter().any(|bytes| bytes.len() > 4 * MIB)
        || images.iter().map(Vec::len).sum::<usize>() > 10 * MIB
    {
        return Err(AiError::Configuration);
    }
    let mut parts = Vec::new();
    if !text.is_empty() {
        parts.push(UserContent::text(text));
    }
    for bytes in images {
        let media_type = if bytes.starts_with(b"\x89PNG\r\n\x1a\n") {
            ImageMediaType::PNG
        } else if bytes.starts_with(&[0xff, 0xd8, 0xff]) {
            ImageMediaType::JPEG
        } else {
            return Err(AiError::Configuration);
        };
        parts.push(UserContent::Image(encoded_image(bytes, media_type)));
    }
    Ok(parts.into())
}

fn encoded_image(bytes: &[u8], media_type: ImageMediaType) -> Image {
    Image {
        data: DocumentSourceKind::base64(STANDARD.encode(bytes)),
        media_type: Some(media_type),
        ..Image::default()
    }
}

pub(crate) fn slide_image(bytes: &[u8], mime: &str) -> Result<Image, ()> {
    let format = match mime {
        "image/png" => image::ImageFormat::Png,
        "image/jpeg" => image::ImageFormat::Jpeg,
        _ => return Err(()),
    };
    if bytes.len() > 12 * MIB {
        return Err(());
    }
    let mut reader = image::ImageReader::with_format(std::io::Cursor::new(bytes), format);
    let mut limits = image::Limits::default();
    limits.max_image_width = Some(8192);
    limits.max_image_height = Some(8192);
    limits.max_alloc = Some(64 * 1024 * 1024);
    reader.limits(limits);
    let mut img = reader.decode().map_err(|_| ())?;
    if img.width() > 1280 || img.height() > 1280 {
        img = img.resize(1280, 1280, image::imageops::FilterType::Triangle);
    } else if format == image::ImageFormat::Jpeg && bytes.len() <= 200 * 1024 {
        return Ok(encoded_image(bytes, ImageMediaType::JPEG));
    }
    let mut jpeg = Vec::new();
    image::codecs::jpeg::JpegEncoder::new_with_quality(&mut jpeg, 80)
        .encode_image(&img.to_rgb8())
        .map_err(|_| ())?;
    if jpeg.len() > 4 * MIB {
        return Err(());
    }
    Ok(encoded_image(&jpeg, ImageMediaType::JPEG))
}

#[test]
fn 幻灯片按比例缩放并转为jpeg() {
    for (width, height, expected) in [
        (64, 32, (64, 32)),
        (1600, 80, (1280, 64)),
        (80, 1600, (64, 1280)),
    ] {
        let mut png = std::io::Cursor::new(Vec::new());
        image::RgbaImage::new(width, height)
            .write_to(&mut png, image::ImageFormat::Png)
            .unwrap();
        let slide = slide_image(png.get_ref(), "image/png").unwrap();
        assert_eq!(slide.media_type, Some(ImageMediaType::JPEG));
        let DocumentSourceKind::Base64(data) = slide.data else {
            panic!()
        };
        let bytes = STANDARD.decode(data).unwrap();
        let img = image::load_from_memory_with_format(&bytes, image::ImageFormat::Jpeg).unwrap();
        assert_eq!((img.width(), img.height()), expected);
        assert!(slide_image(png.get_ref(), "image/jpeg").is_err());
    }
}

#[test]
fn limits_apply_before_encoding() {
    let jpeg = vec![0xff, 0xd8, 0xff];
    assert!(message(String::new(), &vec![jpeg.clone(); 4]).is_ok());
    assert!(message(String::new(), &vec![jpeg; 5]).is_err());
    assert!(message(String::new(), &[vec![0; 12]]).is_err());
    let mut large = vec![0xff; 4 * MIB + 1];
    large[1] = 0xd8;
    assert!(message(String::new(), std::slice::from_ref(&large)).is_err());
    large.pop();
    assert!(message(String::new(), &vec![large; 3]).is_err());
}
