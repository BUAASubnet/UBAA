//! 与 Dart 测试的 `SyntheticFileMaterials` 共享文件。首字节是格式标记，不是加密。
use crate::vault::{Error, Result, Vault, coordination::regular_file, json_store::Document};
use std::{
    fs::{self, OpenOptions},
    io::Write,
    path::{Path, PathBuf},
};
use zeroize::Zeroizing;

struct SyntheticFile(PathBuf);

impl Vault {
    /// 仅供合成测试。材料文件放在 `root` 下，事务标记和进程间锁使用 `coordination`。
    /// 两个目录由测试创建，可以是同一个目录。只允许写入合成数据。
    ///
    /// # Errors
    /// 任一路径不是绝对路径时返回 [`Error::InvalidInput`]。
    pub fn synthetic(root: impl AsRef<Path>, coordination: impl Into<PathBuf>) -> Result<Self> {
        let root = root.as_ref();
        let directory = coordination.into();
        if !root.is_absolute() || !directory.is_absolute() {
            return Err(Error::InvalidInput);
        }
        Ok(Self {
            directory,
            profile: None,
            backend: Box::new(SyntheticFile(root.join("synthetic_materials.dat"))),
        })
    }
}

impl Document for SyntheticFile {
    fn load(&self) -> Result<Option<Zeroizing<Vec<u8>>>> {
        if !regular_file(&self.0).map_err(|_| Error::Unavailable)? {
            return Ok(None);
        }
        let mut data = Zeroizing::new(fs::read(&self.0).map_err(|_| Error::Unavailable)?);
        if data.first() != Some(&1) {
            return Err(Error::Unavailable);
        }
        data.remove(0);
        Ok(Some(data))
    }

    fn save(&self, value: &str, existed: bool) -> Result<()> {
        let pending = self
            .0
            .with_added_extension(format!("{}.pending", std::process::id()));
        let mut options = OpenOptions::new();
        options.create_new(true).write(true);
        #[cfg(unix)]
        std::os::unix::fs::OpenOptionsExt::mode(&mut options, 0o600);
        let mut file = options.open(&pending).map_err(|_| Error::Unavailable)?;
        let written = file
            .write_all(&[1])
            .and_then(|()| file.write_all(value.as_bytes()))
            .and_then(|()| file.sync_all());
        drop(file);
        if written.is_err()
            || regular_file(&self.0).ok() != Some(existed)
            || fs::rename(&pending, &self.0).is_err()
        {
            let _ = fs::remove_file(pending);
            return Err(Error::Unavailable);
        }
        Ok(())
    }
}
