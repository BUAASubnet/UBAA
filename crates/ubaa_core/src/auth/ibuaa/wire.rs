//! 原生帧和受限的 Protobuf wire 类型。

use super::{NativeError::Invalid, NativeResult};
use prost::encoding::{
    DecodeContext, WireType, decode_key, decode_varint, encode_key, encode_varint, skip_field,
};
use std::collections::BTreeMap;

pub(super) const MAX_BYTES: usize = 1024 * 1024;
const MAX_FIELDS: usize = 256;
pub(super) const PLAIN: u8 = 0x1f;
pub(super) const ENCRYPTED: u8 = 0x2f;

pub(super) fn uint(field: u32, value: u64) -> Vec<u8> {
    let mut bytes = Vec::new();
    encode_key(field, WireType::Varint, &mut bytes);
    encode_varint(value, &mut bytes);
    bytes
}

pub(super) fn blob(field: u32, value: impl AsRef<[u8]>) -> Vec<u8> {
    let mut bytes = Vec::new();
    append_blob(&mut bytes, field, value.as_ref());
    bytes
}

pub(super) fn append_blob(bytes: &mut Vec<u8>, field: u32, value: &[u8]) {
    encode_key(field, WireType::LengthDelimited, bytes);
    encode_varint(value.len() as u64, bytes);
    bytes.extend_from_slice(value);
}

enum Field<'a> {
    Uint(u64),
    Blob(&'a [u8]),
    Fixed,
}

pub(super) struct Message<'a>(BTreeMap<u32, Field<'a>>);

pub(super) fn message(mut data: &[u8]) -> NativeResult<Message<'_>> {
    if data.len() > MAX_BYTES {
        return Err(Invalid);
    }
    let mut fields = BTreeMap::new();
    for _ in 0..MAX_FIELDS {
        if data.is_empty() {
            break;
        }
        let (number, wire_type) = decode_key(&mut data).map_err(|_| Invalid)?;
        let field = match wire_type {
            WireType::Varint => Field::Uint(decode_varint(&mut data).map_err(|_| Invalid)?),
            WireType::LengthDelimited => {
                let len = decode_varint(&mut data).map_err(|_| Invalid)?;
                let len = usize::try_from(len).map_err(|_| Invalid)?;
                Field::Blob(data.split_off(..len).ok_or(Invalid)?)
            }
            WireType::ThirtyTwoBit | WireType::SixtyFourBit => {
                skip_field(wire_type, number, &mut data, DecodeContext::default())
                    .map_err(|_| Invalid)?;
                Field::Fixed
            }
            WireType::StartGroup | WireType::EndGroup => return Err(Invalid),
        };
        fields.insert(number, field);
    }
    if !data.is_empty() {
        return Err(Invalid);
    }
    Ok(Message(fields))
}

impl<'a> Message<'a> {
    pub(super) fn uint(&self, field: u32) -> NativeResult<Option<u64>> {
        match self.0.get(&field) {
            Some(Field::Uint(value)) => Ok(Some(*value)),
            None => Ok(None),
            _ => Err(Invalid),
        }
    }

    pub(super) fn blob(&self, field: u32) -> NativeResult<Option<&'a [u8]>> {
        match self.0.get(&field) {
            Some(Field::Blob(value)) => Ok(Some(value)),
            None => Ok(None),
            _ => Err(Invalid),
        }
    }

    pub(super) fn required_uint(&self, field: u32) -> NativeResult<u64> {
        self.uint(field)?.ok_or(Invalid)
    }

    pub(super) fn required_blob(&self, field: u32) -> NativeResult<&'a [u8]> {
        self.blob(field)?.ok_or(Invalid)
    }
}

pub(super) struct Frame<'a> {
    pub(super) marker: u8,
    pub(super) header: &'a [u8],
    pub(super) body: &'a [u8],
}

impl<'a> Frame<'a> {
    pub(super) fn decode(data: &'a [u8]) -> NativeResult<Self> {
        if !(6..=MAX_BYTES).contains(&data.len())
            || !matches!(data[0], PLAIN | ENCRYPTED)
            || data.last() != data.first()
        {
            return Err(Invalid);
        }
        let size = u32::from_be_bytes(data[1..5].try_into().map_err(|_| Invalid)?) as usize;
        let (header, body) = data[5..data.len() - 1]
            .split_at_checked(size)
            .ok_or(Invalid)?;
        Ok(Self {
            marker: data[0],
            header,
            body,
        })
    }

    pub(super) fn encode(&self) -> Vec<u8> {
        let size = u32::try_from(self.header.len()).expect("原生请求头长度固定且有界");
        let mut data = Vec::with_capacity(6 + self.header.len() + self.body.len());
        data.push(self.marker);
        data.extend(size.to_be_bytes());
        data.extend_from_slice(self.header);
        data.extend_from_slice(self.body);
        data.push(self.marker);
        data
    }
}

#[cfg(test)]
#[path = "wire_tests.rs"]
mod tests;
