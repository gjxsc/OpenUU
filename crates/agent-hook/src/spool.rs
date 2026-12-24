use std::collections::HashSet;
use std::ffi::OsString;
use std::fs::{self, File, OpenOptions, TryLockError};
use std::io::{self, BufRead, BufReader, Read, Seek, SeekFrom, Write};
use std::path::Path;
use std::thread;
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

use serde::{Deserialize, Serialize};
use serde_json::Value;

use crate::error::{HookError, ObservationErrorCode};
use crate::model::{reject_forbidden_fields, ObservationEvent};
use crate::paths::{ControlledRoot, RelativePath};

pub const SPOOL_RECORD_KIND: &str = "openuu.agent_hook.observation";
pub const SPOOL_SCHEMA_VERSION: u32 = 1;
const MAX_SPOOL_LINE_BYTES: usize = 64 * 1024;
const MAX_INDEX_STATE_BYTES: usize = 512;
const INDEX_SCHEMA_VERSION: u32 = 1;
const LOCK_WAIT_BUDGET: Duration = Duration::from_secs(2);

#[derive(Debug, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
struct SpoolRecord {
    kind: String,
    schema_version: u32,
    dedup_key: String,
    event: ObservationEvent,
}

#[derive(Debug, Clone, Copy, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
struct SpoolIndexState {
    schema_version: u32,
    spool_len: u64,
    newline_count: u64,
    generation: u64,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct RecoveredEvent {
    pub dedup_key: String,
    pub line: u64,
    pub event: ObservationEvent,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum RecoveryIssue {
    TruncatedLine,
    OversizedLine,
    InvalidUtf8,
    MalformedJson,
    ForbiddenField,
    InvalidRecord,
    InvalidEvent,
    DedupMismatch,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct RecoveryDiagnostic {
    pub line: u64,
    pub issue: RecoveryIssue,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct RecoveryReport {
    pub events: Vec<RecoveredEvent>,
    pub diagnostics: Vec<RecoveryDiagnostic>,
    pub lines_scanned: u64,
    pub valid_lines: u64,
    pub skipped_lines: u64,
    pub duplicate_lines: u64,
    pub truncated_tail: bool,
    pub file_missing: bool,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct SpoolAppendOutcome {
    pub appended: bool,
    pub duplicate: bool,
    pub line: u64,
    pub dedup_key: String,
}

enum LineFailure {
    Oversized,
    InvalidUtf8,
    MalformedJson,
    Forbidden,
    InvalidRecord,
    InvalidEvent,
    DedupMismatch,
}

impl LineFailure {
    fn recovery_issue(&self) -> RecoveryIssue {
        match self {
            Self::Oversized => RecoveryIssue::OversizedLine,
            Self::InvalidUtf8 => RecoveryIssue::InvalidUtf8,
            Self::MalformedJson => RecoveryIssue::MalformedJson,
            Self::Forbidden => RecoveryIssue::ForbiddenField,
            Self::InvalidRecord => RecoveryIssue::InvalidRecord,
            Self::InvalidEvent => RecoveryIssue::InvalidEvent,
            Self::DedupMismatch => RecoveryIssue::DedupMismatch,
        }
    }
}

struct LimitedLine {
    bytes: Vec<u8>,
    terminated: bool,
    oversized: bool,
}

pub fn encode_spool_record(event: &ObservationEvent) -> Result<String, HookError> {
    event.validate()?;
    let record = SpoolRecord {
        kind: SPOOL_RECORD_KIND.to_string(),
        schema_version: SPOOL_SCHEMA_VERSION,
        dedup_key: event.dedup_key(),
        event: event.clone(),
    };
    let encoded = serde_json::to_string(&record).map_err(|_| HookError::InvalidObservation {
        code: ObservationErrorCode::InvalidFieldValue,
    })?;
    if encoded.len() >= MAX_SPOOL_LINE_BYTES {
        return Err(HookError::ObservationTooLarge);
    }
    Ok(encoded)
}

pub fn decode_spool_record(raw: &str) -> Result<ObservationEvent, HookError> {
    let line = raw.trim_end_matches(['\r', '\n']).as_bytes();
    parse_spool_line(line)
        .map(|record| record.event)
        .map_err(|failure| match failure {
            LineFailure::Forbidden => HookError::InvalidObservation {
                code: ObservationErrorCode::ForbiddenField,
            },
            LineFailure::MalformedJson | LineFailure::InvalidUtf8 | LineFailure::Oversized => {
                HookError::InvalidObservation {
                    code: ObservationErrorCode::InvalidJson,
                }
            }
            LineFailure::InvalidRecord | LineFailure::DedupMismatch => {
                HookError::InvalidObservation {
                    code: ObservationErrorCode::InvalidSchema,
                }
            }
            LineFailure::InvalidEvent => HookError::InvalidObservation {
                code: ObservationErrorCode::InvalidFieldValue,
            },
        })
}

pub fn append_spool_event(
    root: &ControlledRoot,
    spool_path: &RelativePath,
    event: &ObservationEvent,
) -> Result<SpoolAppendOutcome, HookError> {
    let encoded = encode_spool_record(event)?;
    let dedup_key = event.dedup_key();
    let target = root.ensure_parent_directories(spool_path)?;
    reject_symlink_leaf(&target)?;

    let mut options = OpenOptions::new();
    options.create(true).read(true).append(true);
    #[cfg(unix)]
    {
        use std::os::unix::fs::OpenOptionsExt;
        options.mode(0o600);
    }
    let mut file = options
        .open(&target)
        .map_err(|error| HookError::io("open spool file", error))?;
    reject_symlink_leaf(&target)?;
    acquire_lock(&file)?;

    let operation = (|| -> Result<SpoolAppendOutcome, HookError> {
        let state_path = sibling_path(spool_path, ".index.json")?;
        let marker_dir = sibling_path(spool_path, ".dedup")?;
        let current_len = file
            .metadata()
            .map_err(|error| HookError::io("inspect spool file", error))?
            .len();
        let existing_state = load_index_state(root, &state_path)?;
        let index_ready = existing_state.is_some_and(|state| {
            state.schema_version == INDEX_SCHEMA_VERSION
                && state.spool_len == current_len
                && state.generation != 0
                && (current_len == 0 || marker_directory_is_valid(root, &marker_dir))
        });
        let state = if index_ready {
            existing_state.expect("checked above")
        } else {
            rebuild_index(
                root,
                &mut file,
                spool_path,
                current_len,
                &state_path,
                &marker_dir,
                existing_state.map(|state| state.generation),
            )?
        };

        let marker_path = marker_path(&marker_dir, state.generation, &dedup_key)?;
        if let Some(line) = read_marker_line(root, &marker_path)? {
            return Ok(SpoolAppendOutcome {
                appended: false,
                duplicate: true,
                line,
                dedup_key,
            });
        }

        let needs_separator = !file_ends_with_newline(&mut file, current_len)?;
        let line = state.newline_count + if needs_separator { 2 } else { 1 };
        if needs_separator {
            file.write_all(b"\n")
                .map_err(|error| HookError::io("repair spool boundary", error))?;
        }
        file.write_all(encoded.as_bytes())
            .map_err(|error| HookError::io("append spool file", error))?;
        file.write_all(b"\n")
            .map_err(|error| HookError::io("append spool newline", error))?;
        file.flush()
            .map_err(|error| HookError::io("flush spool file", error))?;
        file.sync_data()
            .map_err(|error| HookError::io("sync spool file", error))?;
        let new_len = file
            .metadata()
            .map_err(|error| HookError::io("inspect appended spool file", error))?
            .len();

        if write_marker_line(root, &marker_path, line).is_ok() {
            let next_state = SpoolIndexState {
                schema_version: INDEX_SCHEMA_VERSION,
                spool_len: new_len,
                newline_count: line,
                generation: state.generation,
            };
            let _ = write_index_state(root, &state_path, next_state);
        }

        Ok(SpoolAppendOutcome {
            appended: true,
            duplicate: false,
            line,
            dedup_key,
        })
    })();

    let _ = file.unlock();
    operation
}

pub fn recover_spool(
    root: &ControlledRoot,
    spool_path: &RelativePath,
) -> Result<RecoveryReport, HookError> {
    let Some(file) = root.open_optional_regular_file(spool_path)? else {
        return Ok(RecoveryReport {
            events: Vec::new(),
            diagnostics: Vec::new(),
            lines_scanned: 0,
            valid_lines: 0,
            skipped_lines: 0,
            duplicate_lines: 0,
            truncated_tail: false,
            file_missing: true,
        });
    };

    let mut reader = BufReader::new(file);
    let mut events = Vec::new();
    let mut diagnostics = Vec::new();
    let mut seen = HashSet::new();
    let mut lines_scanned = 0u64;
    let mut valid_lines = 0u64;
    let mut skipped_lines = 0u64;
    let mut duplicate_lines = 0u64;
    let mut truncated_tail = false;

    loop {
        let line = read_limited_line(&mut reader, MAX_SPOOL_LINE_BYTES)
            .map_err(|error| HookError::io("read spool line", error))?;
        let Some(line) = line else {
            break;
        };
        lines_scanned += 1;
        let line_number = lines_scanned;
        if !line.terminated {
            truncated_tail = true;
            skipped_lines += 1;
            diagnostics.push(RecoveryDiagnostic {
                line: line_number,
                issue: RecoveryIssue::TruncatedLine,
            });
            break;
        }
        if line.oversized {
            skipped_lines += 1;
            diagnostics.push(RecoveryDiagnostic {
                line: line_number,
                issue: RecoveryIssue::OversizedLine,
            });
            continue;
        }
        let body = &line.bytes[..line.bytes.len() - 1];
        let body = body.strip_suffix(b"\r").unwrap_or(body);
        match parse_spool_line(body) {
            Ok(record) => {
                valid_lines += 1;
                if seen.insert(record.dedup_key.clone()) {
                    events.push(RecoveredEvent {
                        dedup_key: record.dedup_key,
                        line: line_number,
                        event: record.event,
                    });
                } else {
                    duplicate_lines += 1;
                }
            }
            Err(failure) => {
                skipped_lines += 1;
                diagnostics.push(RecoveryDiagnostic {
                    line: line_number,
                    issue: failure.recovery_issue(),
                });
            }
        }
    }

    Ok(RecoveryReport {
        events,
        diagnostics,
        lines_scanned,
        valid_lines,
        skipped_lines,
        duplicate_lines,
        truncated_tail,
        file_missing: false,
    })
}

fn sibling_path(spool_path: &RelativePath, suffix: &str) -> Result<RelativePath, HookError> {
    let parent = spool_path
        .as_path()
        .parent()
        .unwrap_or_else(|| Path::new(""));
    let name = spool_path
        .as_path()
        .file_name()
        .ok_or(HookError::InvalidRelativePath)?;
    let mut hidden = OsString::from(".");
    hidden.push(name);
    hidden.push(suffix);
    RelativePath::new(parent.join(hidden))
}

fn marker_path(
    marker_dir: &RelativePath,
    generation: u64,
    dedup_key: &str,
) -> Result<RelativePath, HookError> {
    let digest = dedup_key
        .strip_prefix("event:")
        .filter(|value| value.len() == 32)
        .ok_or(HookError::VerificationFailed)?;
    marker_dir.join_relative(format!("g{generation}-{digest}"))
}

fn next_generation(previous: Option<u64>, spool_len: u64, spool_path: &RelativePath) -> u64 {
    if let Some(generation) = previous {
        return generation.wrapping_add(1).max(1);
    }
    let nanos = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or_default()
        .as_nanos() as u64;
    let path_mix = spool_path.to_string().bytes().fold(spool_len, |acc, byte| {
        acc.wrapping_mul(33).wrapping_add(byte as u64)
    });
    nanos ^ path_mix.rotate_left(17) ^ (u64::from(std::process::id()) << 32) | 1
}

fn rebuild_index(
    root: &ControlledRoot,
    file: &mut File,
    spool_path: &RelativePath,
    spool_len: u64,
    state_path: &RelativePath,
    marker_dir: &RelativePath,
    previous_generation: Option<u64>,
) -> Result<SpoolIndexState, HookError> {
    let generation = next_generation(previous_generation, spool_len, spool_path);
    let probe = marker_dir.join_relative("probe")?;
    root.ensure_parent_directories(&probe)?;
    file.seek(SeekFrom::Start(0))
        .map_err(|error| HookError::io("seek spool for index", error))?;
    let mut reader = BufReader::new(&mut *file);
    let mut newline_count = 0u64;
    let mut line_number = 0u64;
    loop {
        let line = read_limited_line(&mut reader, MAX_SPOOL_LINE_BYTES)
            .map_err(|error| HookError::io("read spool for index", error))?;
        let Some(line) = line else {
            break;
        };
        line_number += 1;
        if !line.terminated {
            break;
        }
        newline_count += 1;
        if line.oversized {
            continue;
        }
        let body = &line.bytes[..line.bytes.len() - 1];
        let body = body.strip_suffix(b"\r").unwrap_or(body);
        if let Ok(record) = parse_spool_line(body) {
            let marker = marker_path(marker_dir, generation, &record.dedup_key)?;
            write_marker_line(root, &marker, line_number)?;
        }
    }
    let state = SpoolIndexState {
        schema_version: INDEX_SCHEMA_VERSION,
        spool_len,
        newline_count,
        generation,
    };
    let _ = write_index_state(root, state_path, state);
    Ok(state)
}

fn read_limited_line<R: BufRead>(reader: &mut R, limit: usize) -> io::Result<Option<LimitedLine>> {
    let mut bytes = Vec::new();
    let mut saw_any = false;
    let mut oversized = false;
    loop {
        let available = match reader.fill_buf() {
            Ok(buffer) => buffer,
            Err(error) if error.kind() == io::ErrorKind::Interrupted => continue,
            Err(error) => return Err(error),
        };
        if available.is_empty() {
            if !saw_any {
                return Ok(None);
            }
            return Ok(Some(LimitedLine {
                bytes,
                terminated: false,
                oversized,
            }));
        }
        saw_any = true;
        let newline = available.iter().position(|byte| *byte == b'\n');
        let chunk_len = newline.map_or(available.len(), |index| index + 1);
        if !oversized {
            if bytes.len().saturating_add(chunk_len) > limit {
                bytes.clear();
                oversized = true;
            } else {
                bytes.extend_from_slice(&available[..chunk_len]);
            }
        }
        reader.consume(chunk_len);
        if newline.is_some() {
            return Ok(Some(LimitedLine {
                bytes,
                terminated: true,
                oversized,
            }));
        }
    }
}

fn parse_spool_line(line: &[u8]) -> Result<SpoolRecord, LineFailure> {
    if line.len() > MAX_SPOOL_LINE_BYTES {
        return Err(LineFailure::Oversized);
    }
    let text = std::str::from_utf8(line).map_err(|_| LineFailure::InvalidUtf8)?;
    let value: Value = serde_json::from_str(text).map_err(|_| LineFailure::MalformedJson)?;
    reject_forbidden_fields(&value).map_err(|_| LineFailure::Forbidden)?;
    let record: SpoolRecord =
        serde_json::from_value(value).map_err(|_| LineFailure::InvalidRecord)?;
    if record.kind != SPOOL_RECORD_KIND || record.schema_version != SPOOL_SCHEMA_VERSION {
        return Err(LineFailure::InvalidRecord);
    }
    record
        .event
        .validate()
        .map_err(|_| LineFailure::InvalidEvent)?;
    if record.dedup_key != record.event.dedup_key() {
        return Err(LineFailure::DedupMismatch);
    }
    Ok(record)
}

fn file_ends_with_newline(file: &mut File, length: u64) -> Result<bool, HookError> {
    if length == 0 {
        return Ok(true);
    }
    file.seek(SeekFrom::End(-1))
        .map_err(|error| HookError::io("seek spool tail", error))?;
    let mut byte = [0u8; 1];
    file.read_exact(&mut byte)
        .map_err(|error| HookError::io("read spool tail", error))?;
    Ok(byte[0] == b'\n')
}

fn reject_symlink_leaf(path: &Path) -> Result<(), HookError> {
    match fs::symlink_metadata(path) {
        Ok(metadata) if metadata.file_type().is_symlink() => Err(HookError::SymlinkNotAllowed),
        Ok(metadata) if !metadata.is_file() => Err(HookError::UnsupportedFileType),
        Ok(_) => Ok(()),
        Err(error) if error.kind() == io::ErrorKind::NotFound => Ok(()),
        Err(error) => Err(HookError::io("inspect spool file", error)),
    }
}

fn load_index_state(
    root: &ControlledRoot,
    state_path: &RelativePath,
) -> Result<Option<SpoolIndexState>, HookError> {
    let Some(bytes) = root.read_optional_regular_file(state_path, MAX_INDEX_STATE_BYTES)? else {
        return Ok(None);
    };
    Ok(serde_json::from_slice::<SpoolIndexState>(&bytes).ok())
}

fn marker_directory_is_valid(root: &ControlledRoot, marker_dir: &RelativePath) -> bool {
    fs::symlink_metadata(root.target_path(marker_dir))
        .is_ok_and(|metadata| metadata.is_dir() && !metadata.file_type().is_symlink())
}

fn write_index_state(
    root: &ControlledRoot,
    state_path: &RelativePath,
    state: SpoolIndexState,
) -> Result<(), HookError> {
    let bytes = serde_json::to_vec(&state).map_err(|_| HookError::VerificationFailed)?;
    root.atomic_write(state_path, &bytes)
}

fn read_marker_line(
    root: &ControlledRoot,
    marker_path: &RelativePath,
) -> Result<Option<u64>, HookError> {
    let Some(bytes) = root.read_optional_regular_file(marker_path, 32)? else {
        return Ok(None);
    };
    let raw = std::str::from_utf8(&bytes).map_err(|_| HookError::VerificationFailed)?;
    let line = raw
        .trim()
        .parse::<u64>()
        .map_err(|_| HookError::VerificationFailed)?;
    Ok(Some(line))
}

fn write_marker_line(
    root: &ControlledRoot,
    marker_path: &RelativePath,
    line: u64,
) -> Result<(), HookError> {
    let target = root.ensure_parent_directories(marker_path)?;
    if fs::symlink_metadata(&target)
        .is_ok_and(|metadata| metadata.file_type().is_symlink() || !metadata.is_file())
    {
        return Err(HookError::UnsupportedFileType);
    }
    let mut options = OpenOptions::new();
    options.write(true).create_new(true);
    #[cfg(unix)]
    {
        use std::os::unix::fs::OpenOptionsExt;
        options.mode(0o600);
    }
    match options.open(&target) {
        Ok(mut file) => {
            writeln!(file, "{line}").map_err(|error| HookError::io("write dedup marker", error))?;
            file.flush()
                .map_err(|error| HookError::io("flush dedup marker", error))?;
            Ok(())
        }
        Err(error) if error.kind() == io::ErrorKind::AlreadyExists => Ok(()),
        Err(error) => Err(HookError::io("create dedup marker", error)),
    }
}

fn acquire_lock(file: &File) -> Result<(), HookError> {
    let deadline = Instant::now() + LOCK_WAIT_BUDGET;
    loop {
        match file.try_lock() {
            Ok(()) => return Ok(()),
            Err(TryLockError::WouldBlock) => {
                if Instant::now() >= deadline {
                    return Err(HookError::SpoolBusy);
                }
                thread::sleep(Duration::from_millis(1));
            }
            Err(TryLockError::Error(error)) => {
                return Err(HookError::io("lock spool file", error));
            }
        }
    }
}
