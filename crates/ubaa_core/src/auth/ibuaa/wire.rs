//! 原生帧和受限的 Protobuf wire 类型。

use super::{NativeError::Invalid, NativeResult};
use std::collections::BTreeMap;

pub(super) const MAX_BYTES: usize = 1024 * 1024;
const MAX_FIELDS: usize = 256;
pub(super) const PLAIN: u8 = 0x1f;
pub(super) const ENCRYPTED: u8 = 0x2f;

fn varint(mut value: u64, destination: &mut Vec<u8>) {
    while value >= 128 {
        destination.push(value.to_le_bytes()[0] | 0x80);
        value >>= 7;
    }
    destination.push(value.to_le_bytes()[0]);
}

fn read_varint(data: &mut &[u8]) -> NativeResult<u64> {
    let mut result = 0;
    for shift in (0..64).step_by(7) {
        let (&byte, rest) = data.split_first().ok_or(Invalid)?;
        *data = rest;
        if shift == 63 && byte > 1 {
            return Err(Invalid);
        }
        result |= u64::from(byte & 0x7f) << shift;
        if byte < 128 {
            return Ok(result);
        }
    }
    Err(Invalid)
}

pub(super) fn uint(field: u32, value: u64) -> Vec<u8> {
    let mut bytes = Vec::new();
    varint(u64::from(field) << 3, &mut bytes);
    varint(value, &mut bytes);
    bytes
}

pub(super) fn blob(field: u32, value: impl AsRef<[u8]>) -> Vec<u8> {
    let mut bytes = Vec::new();
    append_blob(&mut bytes, field, value.as_ref());
    bytes
}

pub(super) fn append_blob(bytes: &mut Vec<u8>, field: u32, value: &[u8]) {
    varint((u64::from(field) << 3) | 2, bytes);
    varint(value.len() as u64, bytes);
    bytes.extend_from_slice(value);
}

enum Field<'a> {
    Uint(u64),
    Blob(&'a [u8]),
    Fixed,
}

fn fields(mut data: &[u8]) -> NativeResult<impl Iterator<Item = NativeResult<(u32, Field<'_>)>>> {
    if data.len() > MAX_BYTES {
        return Err(Invalid);
    }
    let mut count = 0;
    Ok(std::iter::from_fn(move || {
        if data.is_empty() {
            return None;
        }
        count += 1;
        let field = if count <= MAX_FIELDS {
            read_field(&mut data)
        } else {
            Err(Invalid)
        };
        if field.is_err() {
            data = &[];
        }
        Some(field)
    }))
}

fn read_field<'a>(data: &mut &'a [u8]) -> NativeResult<(u32, Field<'a>)> {
    let tag = read_varint(data)?;
    let number = u32::try_from(tag >> 3).map_err(|_| Invalid)?;
    if !(1..=(1 << 29) - 1).contains(&number) {
        return Err(Invalid);
    }
    let wire_type = tag & 7;
    let size = match wire_type {
        0 => return Ok((number, Field::Uint(read_varint(data)?))),
        1 => 8,
        2 => usize::try_from(read_varint(data)?).map_err(|_| Invalid)?,
        5 => 4,
        _ => return Err(Invalid),
    };
    let (value, rest) = data.split_at_checked(size).ok_or(Invalid)?;
    *data = rest;
    Ok((
        number,
        if wire_type == 2 {
            Field::Blob(value)
        } else {
            Field::Fixed
        },
    ))
}

pub(super) struct Message<'a>(BTreeMap<u32, Field<'a>>);

pub(super) fn message(data: &[u8]) -> NativeResult<Message<'_>> {
    fields(data)?.collect::<NativeResult<_>>().map(Message)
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
