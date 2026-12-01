use super::*;

#[test]
fn 企业公钥保留字面量加号() {
    let certificate = r#"{"content":"a=b&corprsa=+w==&x=y"}"#;
    assert_eq!(certificate_der(certificate).unwrap(), [251]);
}

#[test]
fn 原生错误码按有符号整型读取() {
    for encoded in [0xffff_f82a, 0xffff_ffff_ffff_f82a] {
        let bytes = uint(1, encoded);
        assert!(matches!(
            check_result(&message(&bytes).unwrap(), 1),
            Err(NativeError::Rejected(-2006))
        ));
    }
}

#[test]
fn 未知完整性密钥和错误随机数被拒绝() {
    let mut data = blob(1003, b"synthetic");
    data.extend(blob(1, [42; 16]));
    assert!(matches!(
        check_st(&message(&data).unwrap()),
        Err(NativeError::UnsupportedIntegrity)
    ));
    let data = uint(1, 18);
    assert!(check_challenge(&message(&data).unwrap(), 18).is_err());
    assert!(check_challenge(&message(&data).unwrap(), 17).is_ok());
}
