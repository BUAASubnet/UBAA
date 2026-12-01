//! 企业微信桌面客户端标识与通用请求头。

use super::{Device, VERSION, Zeroizing, blob, uint};

impl Device {
    pub(super) fn cli_info(&self) -> Vec<u8> {
        [
            blob(1, "6"),
            uint(2, self.user_id),
            blob(3, ""),
            blob(4, self.id.to_string()),
            uint(5, 65537),
            blob(6, VERSION),
            blob(7, "UBAA"),
            blob(1008, "Windows-10-10.0.19045-SP0"),
            blob(1011, "8388608"),
            blob(1012, "0"),
        ]
        .concat()
    }

    pub(super) fn header(
        &self,
        command: u64,
        sequence: u64,
        length: usize,
        session_ticket: &[u8],
    ) -> Zeroizing<Vec<u8>> {
        Zeroizing::new(
            [
                uint(1, 1),
                uint(2, 6),
                uint(3, self.user_id),
                uint(4, 65537),
                uint(5, command),
                uint(6, sequence),
                uint(7, length as u64),
                blob(8, self.id.to_string()),
                blob(9, VERSION),
                uint(10, self.corp_id),
                blob(11, session_ticket),
                uint(15, 0),
                blob(1001, "WXWorkLocal"),
                blob(1002, "x64"),
                blob(1004, b""),
            ]
            .concat(),
        )
    }
}
