//! 会话文件锁与临时文件生命周期。

use std::fs::{self, File};
use std::path::{Path, PathBuf};
use std::sync::{RwLockReadGuard, RwLockWriteGuard};

pub(super) enum SessionProcessLock<'a> {
    Read(#[allow(dead_code)] RwLockReadGuard<'a, ()>),
    Write(#[allow(dead_code)] RwLockWriteGuard<'a, ()>),
}

pub(super) struct SessionFileLock<'a> {
    pub(super) _process_guard: SessionProcessLock<'a>,
    pub(super) file: File,
}

impl Drop for SessionFileLock<'_> {
    fn drop(&mut self) {
        #[cfg(target_os = "android")]
        let _ = fs2::FileExt::unlock(&self.file);
        #[cfg(not(target_os = "android"))]
        let _ = self.file.unlock();
    }
}

pub(super) struct TemporaryFile {
    path: PathBuf,
    remove_on_drop: bool,
}

impl TemporaryFile {
    pub(super) fn new(path: PathBuf) -> Self {
        Self {
            path,
            remove_on_drop: true,
        }
    }

    pub(super) fn path(&self) -> &Path {
        &self.path
    }

    pub(super) fn persisted(&mut self) {
        self.remove_on_drop = false;
    }
}

impl Drop for TemporaryFile {
    fn drop(&mut self) {
        if self.remove_on_drop {
            let _ = fs::remove_file(&self.path);
        }
    }
}
