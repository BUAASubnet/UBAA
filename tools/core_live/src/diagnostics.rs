use std::io;
use std::path::{Path, PathBuf};

use ubaa_core::facade::{RawDiagnostics, UbaaClient};

#[derive(Clone)]
pub(crate) struct DiagnosticsPath(PathBuf);

impl AsRef<Path> for DiagnosticsPath {
    fn as_ref(&self) -> &Path {
        &self.0
    }
}

pub(crate) struct DiagnosticsExport {
    path: DiagnosticsPath,
    recorder: RawDiagnostics,
}

impl DiagnosticsExport {
    pub(crate) fn start(path: Option<DiagnosticsPath>, client: &UbaaClient) -> Option<Self> {
        path.map(|path| {
            let recorder = client.raw_diagnostics();
            recorder.enable_local_maintainer_capture();
            Self { path, recorder }
        })
    }

    pub(crate) fn finish(self) -> io::Result<()> {
        write_file(self.path.as_ref(), &self.recorder.export_json())
    }
}

#[cfg(unix)]
pub(crate) fn prepare_path(repo: &Path, requested: &Path) -> io::Result<DiagnosticsPath> {
    use std::fs::{self, DirBuilder};
    use std::os::unix::fs::{DirBuilderExt as _, PermissionsExt as _};
    use std::path::Component;

    let invalid = || io::Error::from(io::ErrorKind::InvalidInput);
    if requested
        .components()
        .any(|part| part == Component::ParentDir)
    {
        return Err(invalid());
    }
    let repo = repo.canonicalize()?;
    let path = repo.join(requested);
    let relative = path.strip_prefix(&repo).map_err(|_| invalid())?;
    let parent = relative
        .parent()
        .filter(|parent| {
            parent
                .strip_prefix(".ubaa_local")
                .is_ok_and(|task| !task.as_os_str().is_empty())
        })
        .ok_or_else(invalid)?;
    let filename = relative.file_name().ok_or_else(invalid)?;
    let mut directory = repo;
    for part in parent {
        directory.push(part);
        let metadata = match fs::symlink_metadata(&directory) {
            Ok(metadata) => metadata,
            Err(error) if error.kind() == io::ErrorKind::NotFound => {
                DirBuilder::new().mode(0o700).create(&directory)?;
                fs::symlink_metadata(&directory)?
            }
            Err(error) => return Err(error),
        };
        if !metadata.is_dir() || metadata.permissions().mode() & 0o777 != 0o700 {
            return Err(invalid());
        }
    }
    let file = directory.join(filename);
    match fs::symlink_metadata(&file) {
        Err(error) if error.kind() == io::ErrorKind::NotFound => Ok(DiagnosticsPath(file)),
        Err(error) => Err(error),
        Ok(_) => Err(io::Error::from(io::ErrorKind::AlreadyExists)),
    }
}

#[cfg(unix)]
fn write_file(path: &Path, json: &str) -> io::Result<()> {
    use std::fs::{OpenOptions, Permissions};
    use std::io::Write as _;
    use std::os::unix::fs::{OpenOptionsExt as _, PermissionsExt as _};

    let mut file = OpenOptions::new()
        .write(true)
        .create_new(true)
        .mode(0o600)
        .open(path)?;
    file.set_permissions(Permissions::from_mode(0o600))?;
    file.write_all(json.as_bytes())
}

#[cfg(not(unix))]
pub(crate) fn prepare_path(_repo: &Path, _requested: &Path) -> io::Result<DiagnosticsPath> {
    Err(io::Error::from(io::ErrorKind::Unsupported))
}

#[cfg(not(unix))]
fn write_file(_path: &Path, _json: &str) -> io::Result<()> {
    Err(io::Error::from(io::ErrorKind::Unsupported))
}

#[cfg(all(test, unix))]
#[path = "../tests/diagnostics/mod.rs"]
mod tests;
