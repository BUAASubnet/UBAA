use super::*;

#[test]
fn 帧与字段可往返() {
    let mut body = uint(1, 300);
    body.extend(blob(2, b"test"));
    for marker in [PLAIN, ENCRYPTED] {
        let packed = Frame {
            marker,
            header: b"head",
            body: &body,
        }
        .encode();
        let frame = Frame::decode(&packed).unwrap();
        assert_eq!(frame.marker, marker);
        assert_eq!(frame.header, b"head");
        let fields = message(frame.body).unwrap();
        assert_eq!(fields.required_uint(1).unwrap(), 300);
        assert_eq!(fields.required_blob(2).unwrap(), b"test");
    }
}

#[test]
fn 拒绝超长截断与非法字段() {
    for bytes in [
        &[0][..],
        &[0x0b],
        &[0x12, 3, 7],
        &[0x08, 0x80],
        &[
            0x08, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 2,
        ],
    ] {
        assert!(message(bytes).is_err());
    }
    assert!(message(&[8, 1].repeat(MAX_FIELDS + 1)).is_err());
    assert!(message(&vec![0; MAX_BYTES + 1]).is_err());
    for bytes in [
        &[PLAIN, 0, 0, 0, 1, PLAIN][..],
        &[PLAIN, 0, 0, 0, 0, ENCRYPTED],
        &[0, 0, 0, 0, 0, 0],
    ] {
        assert!(Frame::decode(bytes).is_err());
    }
}
