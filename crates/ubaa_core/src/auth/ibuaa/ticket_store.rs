//! 将账号绑定的 TGT 单独认证加密，不修改主会话文件。

use std::{
    fs,
    io::Read as _,
    path::{Path, PathBuf},
};
use uuid::Uuid;
use zeroize::Zeroizing;

use crate::{
    cache::{CacheKey, crypto::Crypto},
    error::{Result, UbaaError},
    session::file_safety::{
        open_existing_session_file, replace_private_file, restrict_open_file, session_error,
        sync_directory, validate_directory, validate_regular_file,
    },
};

use super::{
    client::{Device, Ticket},
    wire::{MAX_BYTES, append_blob, message, uint},
};

const FILE: &str = "ibuaa_ticket.enc";
const DEVICE_ID_FILE: &str = "ibuaa_device_id";
const MAX_DEVICE_ID_BYTES: usize = 64;
const DOMAIN: &[u8] = b"ubaa.ibuaa.ticket.v1\0";

pub(super) struct Binding {
    pub(super) account: String,
    crypto: Crypto,
}

impl Binding {
    pub(super) fn new(account: impl Into<String>, key: CacheKey) -> Self {
        let account = account.into().trim().to_ascii_uppercase();
        Self {
            account,
            crypto: Crypto::from(key),
        }
    }

    fn aad(&self) -> Vec<u8> {
        [DOMAIN, self.account.as_bytes()].concat()
    }
}

pub(super) struct TicketStore {
    directory: PathBuf,
}

impl TicketStore {
    pub(super) fn new(directory: &Path) -> Self {
        Self {
            directory: directory.to_path_buf(),
        }
    }

    pub(super) fn load(&self, binding: &Binding) -> Result<Option<Ticket>> {
        validate_directory(&self.directory)?;
        let Some(file) = open_existing_session_file(&self.directory.join(FILE))? else {
            return Ok(None);
        };
        restrict_open_file(&file, "无法限制 i 北航票据文件权限")?;
        let mut sealed = Vec::new();
        file.take(MAX_BYTES as u64 + 29)
            .read_to_end(&mut sealed)
            .map_err(|_| invalid())?;
        if sealed.len() > MAX_BYTES + 28 {
            return Err(invalid());
        }
        let bytes = binding
            .crypto
            .open_bytes(&sealed, &binding.aad())
            .map_err(|_| invalid())?;
        decode(&bytes).map(Some).map_err(|_| invalid())
    }

    pub(super) fn save(&self, binding: &Binding, ticket: &Ticket) -> Result<()> {
        validate_directory(&self.directory)?;
        let mut bytes = Zeroizing::new(uint(1, ticket.device.user_id));
        bytes.extend(uint(2, ticket.device.corp_id));
        append_blob(&mut bytes, 3, ticket.device.id.as_bytes());
        append_blob(&mut bytes, 4, &ticket.tgt);
        append_blob(&mut bytes, 5, ticket.key.as_bytes());
        if bytes.len() > MAX_BYTES {
            return Err(invalid());
        }
        let sealed = binding
            .crypto
            .seal_bytes(&bytes, &binding.aad())
            .map_err(|_| invalid())?;
        replace_private_file(&self.directory, FILE, &sealed)
    }

    pub(super) fn load_device_id(&self) -> Result<Option<Uuid>> {
        validate_directory(&self.directory)?;
        let Some(file) = open_existing_session_file(&self.directory.join(DEVICE_ID_FILE))? else {
            return Ok(None);
        };
        restrict_open_file(&file, "无法限制 i 北航设备标识文件权限")?;
        let mut raw = Vec::new();
        file.take(MAX_DEVICE_ID_BYTES as u64 + 1)
            .read_to_end(&mut raw)
            .map_err(|_| invalid_device_id())?;
        if raw.len() > MAX_DEVICE_ID_BYTES {
            return Err(invalid_device_id());
        }
        let text = std::str::from_utf8(&raw).map_err(|_| invalid_device_id())?;
        let id = Uuid::parse_str(text.trim()).map_err(|_| invalid_device_id())?;
        if id.is_nil() {
            return Err(invalid_device_id());
        }
        Ok(Some(id))
    }

    pub(super) fn save_device_id(&self, id: Uuid) -> Result<()> {
        if id.is_nil() {
            return Err(invalid_device_id());
        }
        validate_directory(&self.directory)?;
        replace_private_file(&self.directory, DEVICE_ID_FILE, id.to_string().as_bytes())
    }

    pub(super) fn delete(&self) -> Result<()> {
        validate_directory(&self.directory)?;
        let path = self.directory.join(FILE);
        if validate_regular_file(&path, "i 北航票据路径不是普通文件")? {
            match fs::remove_file(path) {
                Ok(()) => sync_directory(&self.directory)?,
                Err(error) if error.kind() == std::io::ErrorKind::NotFound => {}
                Err(_) => return Err(session_error("无法删除 i 北航票据文件")),
            }
        }
        Ok(())
    }
}

fn decode(bytes: &[u8]) -> super::NativeResult<Ticket> {
    let fields = message(bytes)?;
    let device = Device {
        user_id: fields.required_uint(1)?,
        corp_id: fields.required_uint(2)?,
        id: Uuid::from_slice(fields.required_blob(3)?).map_err(|_| super::NativeError::Invalid)?,
    };
    Ticket::new(device, fields.required_blob(4)?, fields.required_blob(5)?)
}

fn invalid() -> UbaaError {
    session_error("无法读取或加密 i 北航票据")
}

fn invalid_device_id() -> UbaaError {
    session_error("无法读取或保存 i 北航设备标识")
}

#[cfg(test)]
#[path = "ticket_store_tests.rs"]
mod tests;
