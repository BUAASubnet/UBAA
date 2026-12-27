//! 合成原生服务使用的最小帧与字段读写。

use std::collections::BTreeMap;

pub(super) fn frame(data: &[u8]) -> (u8, &[u8], &[u8]) {
    let marker = data[0];
    assert_eq!(data[data.len() - 1], marker);
    let end = u32::from_be_bytes(data[1..5].try_into().unwrap()) as usize + 5;
    (marker, &data[5..end], &data[end..data.len() - 1])
}

pub(super) fn encode_frame(marker: u8, head: &[u8], body: &[u8]) -> Vec<u8> {
    [
        &[marker],
        &u32::try_from(head.len()).unwrap().to_be_bytes()[..],
        head,
        body,
        &[marker],
    ]
    .concat()
}

pub(super) enum Field<'a> {
    Number(u64),
    Bytes(&'a [u8]),
}

impl<'a> Field<'a> {
    pub(super) fn number(&self) -> u64 {
        if let Self::Number(n) = self {
            *n
        } else {
            panic!("字段应为整数")
        }
    }
    pub(super) fn bytes(&self) -> &'a [u8] {
        if let Self::Bytes(b) = self {
            b
        } else {
            panic!("字段应为字节")
        }
    }
}

fn read_varint(data: &mut &[u8]) -> u64 {
    let mut number = 0;
    for shift in (0..64).step_by(7) {
        let (byte, tail) = data.split_first().unwrap();
        *data = tail;
        number |= u64::from(byte & 127) << shift;
        if *byte < 128 {
            return number;
        }
    }
    panic!("varint 未结束")
}

pub(super) fn fields(mut data: &[u8]) -> BTreeMap<u64, Field<'_>> {
    let mut fields = BTreeMap::new();
    while !data.is_empty() {
        let tag = read_varint(&mut data);
        let field = match tag & 7 {
            0 => Field::Number(read_varint(&mut data)),
            2 => {
                let size = usize::try_from(read_varint(&mut data)).unwrap();
                let (value, tail) = data.split_at(size);
                data = tail;
                Field::Bytes(value)
            }
            _ => panic!("未定义 wire 类型"),
        };
        assert!(fields.insert(tag >> 3, field).is_none());
    }
    fields
}

fn varint(mut value: u64) -> Vec<u8> {
    let mut output = Vec::new();
    while value > 127 {
        output.push(value.to_le_bytes()[0] | 128);
        value >>= 7;
    }
    output.push(value.to_le_bytes()[0]);
    output
}

pub(super) fn number(field: u64, value: u64) -> Vec<u8> {
    [varint(field << 3), varint(value)].concat()
}

pub(super) fn bytes(field: u64, value: &[u8]) -> Vec<u8> {
    [
        &varint(field << 3 | 2)[..],
        &varint(value.len() as u64),
        value,
    ]
    .concat()
}

pub(super) fn message(fields: &[Vec<u8>]) -> Vec<u8> {
    fields.concat()
}
