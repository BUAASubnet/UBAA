//! 已初始化的原生业务通道与 OAuth 授权。

use std::sync::atomic::Ordering;
use url::Url;
use zeroize::Zeroizing;

use crate::runtime::ClientRuntime;

use super::{
    Frame, IbuaaNativeClient, IbuaaSession, Invalid, NativeResult, Uuid, aes_decrypt, aes_encrypt,
    blob, check_result, message, request, uint,
};
use crate::auth::ibuaa::{
    crypto::{zlib_compress, zlib_decompress_bounded},
    wire::ENCRYPTED,
};

impl IbuaaNativeClient {
    pub(super) async fn initialize_session(
        &self,
        runtime: &ClientRuntime,
        session: &IbuaaSession,
    ) -> NativeResult<()> {
        let body = [
            blob(1, session.ticket.device.cli_info(self.device_name())),
            uint(2, 0),
            uint(3, 1),
        ]
        .concat();
        let reply = self
            .business(
                runtime,
                session,
                2251,
                "/cgi-bin/key",
                "check_login_status",
                &body,
            )
            .await?;
        check_result(&message(message(&reply)?.required_blob(1)?)?, 1)
    }

    pub(in crate::auth::ibuaa) async fn authorize(
        &self,
        runtime: &ClientRuntime,
        session: &IbuaaSession,
        authorization: &Url,
    ) -> NativeResult<Url> {
        let body = Zeroizing::new(
            [
                blob(1, authorization.as_str()),
                blob(2, Uuid::new_v4().to_string()),
                uint(3, session.ticket.device.user_id),
                uint(6, 0),
                uint(7, 0),
                uint(8, 0),
            ]
            .concat(),
        );
        let reply = self
            .business(runtime, session, 131, "/cgi-bin/", "check_oauth2", &body)
            .await?;
        let reply = message(&reply)?;
        check_result(&message(reply.required_blob(1)?)?, 1)?;
        let authorization = message(reply.required_blob(2)?)?;
        let callback = std::str::from_utf8(authorization.required_blob(1)?).map_err(|_| Invalid)?;
        let callback = Url::parse(callback).map_err(|_| Invalid)?;
        if authorization.required_uint(2)? != 1
            || !callback
                .query_pairs()
                .any(|(name, value)| name == "code" && !value.is_empty())
        {
            return Err(Invalid);
        }
        Ok(callback)
    }

    async fn business(
        &self,
        runtime: &ClientRuntime,
        session: &IbuaaSession,
        command: u64,
        path: &str,
        name: &str,
        body: &[u8],
    ) -> NativeResult<Zeroizing<Vec<u8>>> {
        let compressed = body.len() > 100;
        let compressed_body;
        let body = if compressed {
            compressed_body = zlib_compress(body)?;
            &compressed_body[..]
        } else {
            body
        };
        let encrypted_body = aes_encrypt(session.session_key.as_bytes(), body)?;
        let device = &session.ticket.device;
        let sequence = session.sequence.fetch_add(1, Ordering::Relaxed) + 1;
        let mut header = device.header(
            command,
            sequence,
            encrypted_body.len(),
            &session.session_ticket,
        );
        header.extend(uint(12, 1));
        header.extend(uint(13, u64::from(compressed)));
        header.extend(blob(1003, rand::random::<[u8; 16]>()));
        let encrypted_header = aes_encrypt(session.hkey.as_bytes(), &header)?;
        let frame = Frame {
            marker: ENCRYPTED,
            header: &encrypted_header,
            body: &encrypted_body,
        };
        let head_hex = aes_encrypt(session.hkey.as_bytes(), &header)?;
        let response = self
            .send(
                runtime,
                request(path, name, device.user_id, &head_hex, &frame),
            )
            .await?;
        let response_body = Zeroizing::new(response.body);
        let frame = Frame::decode(&response_body)?;
        let header = if frame.marker == ENCRYPTED {
            aes_decrypt(session.hkey.as_bytes(), frame.header)?
        } else {
            Zeroizing::new(frame.header.to_vec())
        };
        let header = message(&header)?;
        if header.required_uint(5)? != command {
            return Err(Invalid);
        }
        check_result(&header, 7)?;
        let body = if frame.marker == ENCRYPTED {
            aes_decrypt(session.session_key.as_bytes(), frame.body)?
        } else {
            Zeroizing::new(frame.body.to_vec())
        };
        if header.uint(10)?.unwrap_or_default() != 0 {
            return zlib_decompress_bounded(&body);
        }
        Ok(body)
    }
}
