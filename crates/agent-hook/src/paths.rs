use std::fmt;
use std::fs::{self, File, OpenOptions};
use std::io::{self, Read, Write};
use std::path::{Component, Path, PathBuf};

use serde::{Deserialize, Deserializer, Serialize, Serializer};

use crate::error::HookError;

/// A normalized relative path which cannot climb above its controlled root.
#[derive(Debug, Clone, PartialEq, Eq, Hash, PartialOrd, Ord)]
pub struct RelativePath(PathBuf);

impl RelativePath {
    pub fn new(path: impl AsRef<Path>) -> Result<Self, HookError> {
        let path = path.as_ref();
        if path.as_os_str().is_empty() {
            return Err(HookError::InvalidRelativePath);
        }
        let mut normalized = PathBuf::new();
        for component in path.components() {
            match component {
                Component::Normal(part) => {
                    if part.is_empty() {
                        return Err(HookError::InvalidRelativePath);
                    }
                    normalized.push(part);
                }
                Component::CurDir => {}
                Component::ParentDir | Component::RootDir | Component::Prefix(_) => {
                    return Err(HookError::InvalidRelativePath);
                }
            }
        }
        if normalized.as_os_str().is_empty() {
            return Err(HookError::InvalidRelativePath);
        }
        Ok(Self(normalized))
    }

    pub fn as_path(&self) -> &Path {
        &self.0
    }

    pub fn join_relative(&self, suffix: impl AsRef<Path>) -> Result<Self, HookError> {
        Self::new(self.0.join(suffix))
    }
}

impl fmt::Display for RelativePath {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(formatter, "{}", self.0.to_string_lossy().replace('\\', "/"))
    }
}

impl Serialize for RelativePath {
    fn serialize<S>(&self, serializer: S) -> Result<S::Ok, S::Error>
    where
        S: Serializer,
    {
        serializer.serialize_str(&self.to_string())
    }
}

impl<'de> Deserialize<'de> for RelativePath {
    fn deserialize<D>(deserializer: D) -> Result<Self, D::Error>
    where
        D: Deserializer<'de>,
    {
        let raw = String::deserialize(deserializer)?;
        Self::new(raw).map_err(serde::de::Error::custom)
    }
}

/// The sole filesystem authority for hook installation, delivery, and recovery.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ControlledRoot {
    canonical: PathBuf,
}

impl ControlledRoot {
    pub fn new(root: impl AsRef<Path>) -> Result<Self, HookError> {
        let root = root.as_ref();
        if root.as_os_str().is_empty() {
            return Err(HookError::InvalidRoot("root is empty"));
        }
        let metadata =
            fs::metadata(root).map_err(|error| HookError::io("read root metadata", error))?;
        if !metadata.is_dir() {
            return Err(HookError::InvalidRoot("root is not a directory"));
        }
        let canonical =
            fs::canonicalize(root).map_err(|error| HookError::io("canonicalize root", error))?;
        Ok(Self { canonical })
    }

    pub fn canonical_path(&self) -> &Path {
        &self.canonical
    }

    pub fn target_path(&self, relative: &RelativePath) -> PathBuf {
        self.canonical.join(relative.as_path())
    }

    pub(crate) fn ensure_parent_directories(
        &self,
        relative: &RelativePath,
    ) -> Result<PathBuf, HookError> {
        let target = self.target_path(relative);
        let Some(parent_relative) = relative.as_path().parent() else {
            return Ok(target);
        };
        let mut current = self.canonical.clone();
        for component in parent_relative.components() {
            let Component::Normal(part) = component else {
                return Err(HookError::PathEscapesRoot);
            };
            current.push(part);
            match fs::symlink_metadata(&current) {
                Ok(metadata) => {
                    if metadata.file_type().is_symlink() {
                        return Err(HookError::SymlinkNotAllowed);
                    }
                    if !metadata.is_dir() {
                        return Err(HookError::ConfigConflict);
                    }
                }
                Err(error) if error.kind() == io::ErrorKind::NotFound => {
                    match fs::create_dir(&current) {
                        Ok(()) => {}
                        Err(error) if error.kind() == io::ErrorKind::AlreadyExists => {}
                        Err(error) => {
                            return Err(HookError::io("create controlled directory", error));
                        }
                    }
                    let metadata = fs::symlink_metadata(&current)
                        .map_err(|error| HookError::io("inspect created directory", error))?;
                    if metadata.file_type().is_symlink() || !metadata.is_dir() {
                        return Err(HookError::PathEscapesRoot);
                    }
                }
                Err(error) => return Err(HookError::io("inspect controlled directory", error)),
            }
        }
        let canonical_parent = fs::canonicalize(current)
            .map_err(|error| HookError::io("canonicalize parent", error))?;
        if !canonical_parent.starts_with(&self.canonical) {
            return Err(HookError::PathEscapesRoot);
        }
        Ok(target)
    }

    pub(crate) fn read_optional_regular_file(
        &self,
        relative: &RelativePath,
        max_bytes: usize,
    ) -> Result<Option<Vec<u8>>, HookError> {
        let Some(file) = self.open_optional_regular_file(relative)? else {
            return Ok(None);
        };
        let metadata = file
            .metadata()
            .map_err(|error| HookError::io("inspect controlled file", error))?;
        if metadata.len() > max_bytes as u64 {
            return Err(HookError::FileTooLarge);
        }
        let mut bytes = Vec::with_capacity(metadata.len() as usize);
        let mut limited = file.take(max_bytes as u64 + 1);
        limited
            .read_to_end(&mut bytes)
            .map_err(|error| HookError::io("read controlled file", error))?;
        if bytes.len() > max_bytes {
            return Err(HookError::FileTooLarge);
        }
        Ok(Some(bytes))
    }

    pub(crate) fn open_optional_regular_file(
        &self,
        relative: &RelativePath,
    ) -> Result<Option<File>, HookError> {
        let path = self.target_path(relative);
        self.verify_existing_components(relative, ExistingLeaf::RegularFile)?;
        let metadata = match fs::symlink_metadata(&path) {
            Ok(metadata) => metadata,
            Err(error) if error.kind() == io::ErrorKind::NotFound => return Ok(None),
            Err(error) => return Err(HookError::io("inspect controlled file", error)),
        };
        if metadata.file_type().is_symlink() {
            return Err(HookError::SymlinkNotAllowed);
        }
        if !metadata.is_file() {
            return Err(HookError::UnsupportedFileType);
        }
        let file =
            File::open(&path).map_err(|error| HookError::io("open controlled file", error))?;
        Ok(Some(file))
    }

    pub(crate) fn socket_path(&self, relative: &RelativePath) -> Result<PathBuf, HookError> {
        self.verify_existing_components(relative, ExistingLeaf::AnyNonSymlink)?;
        let path = self.target_path(relative);
        match fs::symlink_metadata(&path) {
            Ok(metadata) if metadata.file_type().is_symlink() => Err(HookError::SymlinkNotAllowed),
            Ok(metadata) if metadata.is_dir() => Err(HookError::UnsupportedFileType),
            Ok(_) => Ok(path),
            Err(error) if error.kind() == io::ErrorKind::NotFound => Ok(path),
            Err(error) => Err(HookError::io("inspect local socket path", error)),
        }
    }

    pub(crate) fn atomic_write(
        &self,
        relative: &RelativePath,
        bytes: &[u8],
    ) -> Result<(), HookError> {
        let target = self.ensure_parent_directories(relative)?;
        let parent = target.parent().ok_or(HookError::PathEscapesRoot)?;
        let canonical_parent = fs::canonicalize(parent)
            .map_err(|error| HookError::io("canonicalize write parent", error))?;
        if !canonical_parent.starts_with(&self.canonical) {
            return Err(HookError::PathEscapesRoot);
        }
        let file_name = target
            .file_name()
            .and_then(|name| name.to_str())
            .ok_or(HookError::InvalidRelativePath)?;
        let mut last_error = None;
        for attempt in 0..32u32 {
            let temp_path = parent.join(format!(
                ".{file_name}.openuu-tmp-{}-{attempt}",
                std::process::id()
            ));
            let mut options = OpenOptions::new();
            options.write(true).create_new(true);
            #[cfg(unix)]
            {
                use std::os::unix::fs::OpenOptionsExt;
                options.mode(0o600);
            }
            match options.open(&temp_path) {
                Ok(mut file) => {
                    let result = (|| -> Result<(), HookError> {
                        file.write_all(bytes)
                            .map_err(|error| HookError::io("write temporary file", error))?;
                        file.sync_all()
                            .map_err(|error| HookError::io("sync temporary file", error))?;
                        fs::rename(&temp_path, &target)
                            .map_err(|error| HookError::io("replace controlled file", error))?;
                        if let Ok(directory) = File::open(parent) {
                            let _ = directory.sync_all();
                        }
                        Ok(())
                    })();
                    if result.is_err() {
                        let _ = fs::remove_file(&temp_path);
                    }
                    return result;
                }
                Err(error) if error.kind() == io::ErrorKind::AlreadyExists => {
                    last_error = Some(error);
                }
                Err(error) => return Err(HookError::io("create temporary file", error)),
            }
        }
        Err(HookError::io(
            "create temporary file",
            last_error.unwrap_or_else(|| io::Error::other("temporary name exhausted")),
        ))
    }

    fn verify_existing_components(
        &self,
        relative: &RelativePath,
        leaf: ExistingLeaf,
    ) -> Result<(), HookError> {
        let mut current = self.canonical.clone();
        let components: Vec<_> = relative.as_path().components().collect();
        let Some((_, parent_components)) = components.split_last() else {
            return Err(HookError::InvalidRelativePath);
        };
        for component in parent_components {
            let Component::Normal(part) = component else {
                return Err(HookError::PathEscapesRoot);
            };
            current.push(part);
            match fs::symlink_metadata(&current) {
                Ok(metadata) => {
                    if metadata.file_type().is_symlink() {
                        return Err(HookError::SymlinkNotAllowed);
                    }
                    if !metadata.is_dir() {
                        return Err(HookError::UnsupportedFileType);
                    }
                }
                Err(error) if error.kind() == io::ErrorKind::NotFound => return Ok(()),
                Err(error) => return Err(HookError::io("inspect controlled path", error)),
            }
        }
        if let Some(Component::Normal(part)) = components.last() {
            current.push(part);
        }
        match fs::symlink_metadata(&current) {
            Ok(metadata) => {
                if metadata.file_type().is_symlink() {
                    return Err(HookError::SymlinkNotAllowed);
                }
                match leaf {
                    ExistingLeaf::RegularFile if !metadata.is_file() => {
                        return Err(HookError::UnsupportedFileType);
                    }
                    ExistingLeaf::AnyNonSymlink if metadata.is_dir() => {
                        return Err(HookError::UnsupportedFileType);
                    }
                    _ => {}
                }
            }
            Err(error) if error.kind() == io::ErrorKind::NotFound => {}
            Err(error) => return Err(HookError::io("inspect controlled path", error)),
        }
        Ok(())
    }
}

enum ExistingLeaf {
    RegularFile,
    AnyNonSymlink,
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn relative_paths_reject_absolute_parent_and_empty_forms() {
        assert!(RelativePath::new("../hooks.json").is_err());
        assert!(RelativePath::new("/tmp/hooks.json").is_err());
        assert!(RelativePath::new("").is_err());
        assert!(RelativePath::new("./").is_err());
        assert_eq!(
            RelativePath::new("./nested//hooks.json")
                .expect("normal relative path")
                .to_string(),
            "nested/hooks.json"
        );
    }
}
