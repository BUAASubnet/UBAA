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
        parts.push(UserContent::Image(Image {
            data: DocumentSourceKind::base64(STANDARD.encode(bytes)),
            media_type: Some(media_type),
            ..Image::default()
        }));
    }
    Ok(parts.into())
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
