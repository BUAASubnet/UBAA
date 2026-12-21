use crate::vault::{Error, Result, coordination::regular_file, json_store::Document};
use std::{
    fs::{self, File},
    io::Write,
    path::{Path, PathBuf},
};
use windows_dpapi::{Scope, decrypt_data, encrypt_data};
use winsafe::{MoveFileEx, ReplaceFile, co};
use zeroize::Zeroizing;

pub(super) struct Dpapi(pub(super) PathBuf);

impl Document for Dpapi {
    fn load(&self) -> Result<Option<Zeroizing<Vec<u8>>>> {
        if !regular_file(&self.0).map_err(|_| Error::Unavailable)? {
            return Ok(None);
        }
        let data = fs::read(&self.0).map_err(|_| Error::Unavailable)?;
        let plain = decrypt_data(&data, Scope::User, None).map_err(|_| Error::Unavailable)?;
        Ok(Some(Zeroizing::new(plain)))
    }

    fn save(&self, value: &str, existed: bool) -> Result<()> {
        let data =
            encrypt_data(value.as_bytes(), Scope::User, None).map_err(|_| Error::Unavailable)?;
        let directory = self.0.parent().ok_or(Error::Unavailable)?;
        fs::create_dir_all(directory).map_err(|_| Error::Unavailable)?;
        let pending = self
            .0
            .with_added_extension(format!("{}.pending", uuid::Uuid::new_v4().simple()));
        let mut file = File::create_new(&pending).map_err(|_| Error::Unavailable)?;
        let written = file.write_all(&data).and_then(|()| file.sync_all());
        drop(file);
        let result = written
            .map_err(|_| Error::Unavailable)
            .and_then(|()| replace(&pending, &self.0, existed));
        if result.is_err() {
            let _ = fs::remove_file(pending);
        }
        result
    }
}

fn path_text(path: &Path) -> Result<&str> {
    path.to_str().ok_or(Error::Unavailable)
}

pub(super) fn replace(pending: &Path, target: &Path, existed: bool) -> Result<()> {
    if regular_file(target).map_err(|_| Error::Unavailable)? != existed {
        return Err(Error::Unavailable);
    }
    if !existed {
        return MoveFileEx(
            path_text(pending)?,
            Some(path_text(target)?),
            co::MOVEFILE::WRITE_THROUGH,
        )
        .map_err(|_| Error::Unavailable);
    }
    // 由 ReplaceFileW 合并原安全描述符。失败时保留备份，不自动恢复或重试。
    let backup = pending.with_added_extension("previous");
    ReplaceFile(
        path_text(target)?,
        path_text(pending)?,
        Some(path_text(&backup)?),
        co::REPLACEFILE::default(),
    )
    .map_err(|_| Error::Unavailable)?;
    fs::remove_file(backup).map_err(|_| Error::Unavailable)
}
