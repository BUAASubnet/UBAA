use crate::error::{Result, UbaaError};
use image::{
    ColorType, DynamicImage, ImageDecoder as _, ImageFormat, ImageReader, Limits,
    codecs::jpeg::JpegEncoder, metadata::Orientation,
};
use lopdf::content::{Content, Operation};
use lopdf::{Document, Object, ObjectId, Stream, dictionary};
use std::io::{Cursor, Write as _};

#[derive(Clone, Copy)]
pub(crate) struct PdfImageLimits {
    pub dimension: u32,
    pub pixels: u64,
    pub allocation_bytes: u64,
}

pub(crate) fn encode_pdf_image_xobject(
    bytes: &[u8],
    bounds: PdfImageLimits,
) -> Result<(u32, u32, Stream)> {
    let mut reader = ImageReader::new(Cursor::new(bytes))
        .with_guessed_format()
        .map_err(|_| UbaaError::invalid_input("无法识别图片格式"))?;
    let format = reader
        .format()
        .ok_or_else(|| UbaaError::invalid_input("无法识别图片格式"))?;
    if !matches!(format, ImageFormat::Jpeg | ImageFormat::Png) {
        return Err(UbaaError::invalid_input("仅支持将 JPEG 或 PNG 导出为 PDF"));
    }
    let mut limits = Limits::default();
    limits.max_image_width = Some(bounds.dimension);
    limits.max_image_height = Some(bounds.dimension);
    limits.max_alloc = Some(bounds.allocation_bytes);
    reader.limits(limits);
    let mut decoder = reader
        .into_decoder()
        .map_err(|_| UbaaError::invalid_input("无法解析图片"))?;
    let (raw_w, raw_h) = decoder.dimensions();
    if raw_w == 0 || raw_h == 0 || u64::from(raw_w) * u64::from(raw_h) > bounds.pixels {
        return Err(UbaaError::invalid_input("图片尺寸无效"));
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
        .map_err(|_| UbaaError::invalid_input("无法解码图片"))?;
    photo.apply_orientation(orientation);
    let (width, height) = (photo.width(), photo.height());
    if width == 0 || height == 0 {
        return Err(UbaaError::invalid_input("图片尺寸无效"));
    }
    let mut attributes = dictionary! {
        "Type" => "XObject", "Subtype" => "Image", "ColorSpace" => "DeviceRGB",
        "Width" => width, "Height" => height, "BitsPerComponent" => 8,
    };
    let stream = if format == ImageFormat::Jpeg {
        let mut jpeg = Vec::new();
        JpegEncoder::new_with_quality(&mut jpeg, 94)
            .encode_image(&photo.into_rgb8())
            .map_err(|_| UbaaError::invalid_input("无法重编码图片"))?;
        attributes.set("Filter", Object::Name(b"DCTDecode".to_vec()));
        Stream::new(attributes, jpeg)
    } else {
        let rgb = if photo.color().has_alpha() {
            photo
                .into_rgba8()
                .pixels()
                .flat_map(|pixel| {
                    let alpha = u16::from(pixel[3]);
                    [pixel[0], pixel[1], pixel[2]].map(|channel| {
                        u8::try_from((u16::from(channel) * alpha + 255 * (255 - alpha) + 127) / 255)
                            .unwrap_or(255)
                    })
                })
                .collect()
        } else {
            photo.into_rgb8().into_raw()
        };
        let mut encoder =
            flate2::write::ZlibEncoder::new(Vec::new(), flate2::Compression::default());
        let compressed = encoder
            .write_all(&rgb)
            .and_then(|()| encoder.finish())
            .map_err(|_| UbaaError::invalid_input("无法压缩 PNG 图像"))?;
        attributes.set("Filter", "FlateDecode");
        Stream::new(attributes, compressed)
    };
    Ok((width, height, stream))
}

fn is_baseline_jpeg(bytes: &[u8]) -> bool {
    let Some(mut header) = bytes.strip_prefix(&[0xff, 0xd8]) else {
        return false;
    };
    while let Some(segment) = header.strip_prefix(&[0xff]) {
        header = segment;
        while let Some(rest) = header.strip_prefix(&[0xff]) {
            header = rest;
        }
        let [marker, high, low, ..] = header else {
            return false;
        };
        let length = usize::from(u16::from_be_bytes([*high, *low]));
        if length < 2 || length >= header.len() {
            return false;
        }
        match marker {
            0xc0 => return length >= 8 && matches!(header[8], 1 | 3),
            0xc1..=0xc3 | 0xc5..=0xc7 | 0xc9..=0xcb | 0xcd..=0xcf | 0xda | 0xd9 => return false,
            _ => header = &header[1 + length..],
        }
    }
    false
}

pub(crate) fn add_placed_image_page(
    doc: &mut Document,
    pages_id: ObjectId,
    stream: Stream,
    [page_width, page_height]: [f32; 2],
    [left, bottom, width, height]: [f32; 4],
) -> Result<ObjectId> {
    let content = Content {
        operations: vec![
            Operation::new("q", vec![]),
            Operation::new(
                "cm",
                vec![
                    width.into(),
                    0.into(),
                    0.into(),
                    height.into(),
                    left.into(),
                    bottom.into(),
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
        "MediaBox" => vec![0.into(), 0.into(), page_width.into(), page_height.into()],
        "Resources" => dictionary! { "XObject" => dictionary! { "Image" => image_id } },
    }))
}

pub(crate) fn set_pdf_pages_root(
    doc: &mut Document,
    pages: lopdf::ObjectId,
    kids: Vec<Object>,
    count: i64,
) {
    doc.set_object(
        pages,
        dictionary! { "Type" => "Pages", "Kids" => kids, "Count" => count },
    );
    let catalog = doc.add_object(dictionary! { "Type" => "Catalog", "Pages" => pages });
    doc.trailer.set("Root", catalog);
}
