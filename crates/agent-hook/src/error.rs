use std::fmt;
use std::io;

use serde::{Deserialize, Serialize};
use thiserror::Error;

/// Stable, non-sensitive categories for parsing and validation failures.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum ObservationErrorCode {
    PayloadTooLarge,
    InvalidJson,
    ForbiddenField,
    UnknownField,
    InvalidSchema,
    InvalidOpaqueRef,
    InvalidTimestamp,
    InvalidFieldValue,
}

impl ObservationErrorCode {
    pub fn as_str(self) -> &'static str {
        match self {
            Self::PayloadTooLarge => "payload_too_large",
            Self::InvalidJson => "invalid_json",
            Self::ForbiddenField => "forbidden_field",
            Self::UnknownField => "unknown_field",
            Self::InvalidSchema => "invalid_schema",
            Self::InvalidOpaqueRef => "invalid_opaque_ref",
            Self::InvalidTimestamp => "invalid_timestamp",
            Self::InvalidFieldValue => "invalid_field_value",
        }
    }
}

impl fmt::Display for ObservationErrorCode {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        formatter.write_str(self.as_str())
    }
}

/// Errors which never include observation payload contents in their display.
#[derive(Debug, Error)]
pub enum HookError {
    #[error("invalid controlled root: {0}")]
    InvalidRoot(&'static str),
    #[error("path must be a non-empty relative path without parent traversal")]
    InvalidRelativePath,
    #[error("resolved path escapes the controlled root")]
    PathEscapesRoot,
    #[error("path traverses or names a symbolic link")]
    SymlinkNotAllowed,
    #[error("path has an unsupported file type")]
    UnsupportedFileType,
    #[error("I/O failure at {operation}: {source}")]
    Io {
        operation: &'static str,
        #[source]
        source: io::Error,
    },
    #[error("controlled file exceeds the supported size limit")]
    FileTooLarge,
    #[error("configuration is malformed JSON or has duplicate keys")]
    MalformedConfig,
    #[error("configuration has an incompatible or conflicting entry")]
    ConfigConflict,
    #[error("configuration entry belongs to a different managed owner")]
    ManagedOwnerConflict,
    #[error("configuration changed after the preview was generated")]
    StalePreview,
    #[error("backup contents do not match the previewed source")]
    BackupMismatch,
    #[error("post-write verification failed")]
    VerificationFailed,
    #[error("request contains an invalid field: {field}")]
    InvalidRequest { field: &'static str },
    #[error("observation rejected: {code}")]
    InvalidObservation { code: ObservationErrorCode },
    #[error("observation payload exceeds the configured limit")]
    ObservationTooLarge,
    #[error("spool already contains this deduplication key")]
    DuplicateSpoolEvent,
    #[error("spool write lock could not be acquired within its budget")]
    SpoolBusy,
    #[error("socket delivery failed: {0}")]
    Socket(&'static str),
}

impl HookError {
    pub(crate) fn io(operation: &'static str, source: io::Error) -> Self {
        Self::Io { operation, source }
    }
}
