use std::io::{self, Read, Write};
use std::path::PathBuf;
use std::time::{Duration, Instant};

use serde::{Deserialize, Serialize};

use crate::error::{HookError, ObservationErrorCode};
use crate::model::ObservationEvent;
use crate::paths::{ControlledRoot, RelativePath};
use crate::spool::{append_spool_event, encode_spool_record};

pub const DEFAULT_TIMEOUT_MS: u64 = 50;
pub const MAX_TIMEOUT_MS: u64 = 250;
pub const DEFAULT_MAX_PAYLOAD_BYTES: usize = 16 * 1024;
const HARD_MAX_PAYLOAD_BYTES: usize = 64 * 1024;
const MAX_SOCKET_RECEIPT_BYTES: usize = 1024;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Default, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum DeliveryMode {
    #[default]
    Disabled,
    Spool,
    LocalSocket,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct HookRuntimeConfig {
    pub root: PathBuf,
    pub mode: DeliveryMode,
    pub socket_path: Option<RelativePath>,
    pub spool_path: Option<RelativePath>,
    pub timeout_ms: u64,
    pub max_payload_bytes: usize,
}

impl Default for HookRuntimeConfig {
    fn default() -> Self {
        Self {
            root: PathBuf::new(),
            mode: DeliveryMode::Disabled,
            socket_path: None,
            spool_path: None,
            timeout_ms: DEFAULT_TIMEOUT_MS,
            max_payload_bytes: DEFAULT_MAX_PAYLOAD_BYTES,
        }
    }
}

impl HookRuntimeConfig {
    pub fn disabled(root: impl Into<PathBuf>) -> Self {
        Self {
            root: root.into(),
            ..Self::default()
        }
    }

    pub fn spool(root: impl Into<PathBuf>, spool_path: RelativePath) -> Self {
        Self {
            root: root.into(),
            mode: DeliveryMode::Spool,
            spool_path: Some(spool_path),
            ..Self::default()
        }
    }

    pub fn local_socket(
        root: impl Into<PathBuf>,
        socket_path: RelativePath,
        spool_path: RelativePath,
    ) -> Self {
        Self {
            root: root.into(),
            mode: DeliveryMode::LocalSocket,
            socket_path: Some(socket_path),
            spool_path: Some(spool_path),
            ..Self::default()
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum FallbackReason {
    Offline,
    Timeout,
    Protocol,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum DeliveryDiagnostic {
    PayloadTooLarge,
    InvalidJson,
    ForbiddenField,
    UnknownField,
    InvalidSchema,
    InvalidOpaqueRef,
    InvalidTimestamp,
    InvalidFieldValue,
    InvalidRoot,
    InvalidConfig,
    HostInputReadFailed,
    SpoolWriteFailed,
    SocketOffline,
    SocketTimeout,
    SocketProtocol,
}

impl From<ObservationErrorCode> for DeliveryDiagnostic {
    fn from(code: ObservationErrorCode) -> Self {
        match code {
            ObservationErrorCode::PayloadTooLarge => Self::PayloadTooLarge,
            ObservationErrorCode::InvalidJson => Self::InvalidJson,
            ObservationErrorCode::ForbiddenField => Self::ForbiddenField,
            ObservationErrorCode::UnknownField => Self::UnknownField,
            ObservationErrorCode::InvalidSchema => Self::InvalidSchema,
            ObservationErrorCode::InvalidOpaqueRef => Self::InvalidOpaqueRef,
            ObservationErrorCode::InvalidTimestamp => Self::InvalidTimestamp,
            ObservationErrorCode::InvalidFieldValue => Self::InvalidFieldValue,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "status", rename_all = "snake_case")]
pub enum DeliveryStatus {
    Disabled,
    Delivered {
        dedup_key: String,
    },
    Spooled {
        dedup_key: String,
        duplicate: bool,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        fallback: Option<FallbackReason>,
    },
    Rejected {
        code: ObservationErrorCode,
    },
    Dropped {
        code: DeliveryDiagnostic,
    },
}

/// Accounting for one outgoing observation attempt only. No host approval
/// response or decision bytes are included.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub struct DeliveryBudget {
    pub max_elapsed_ms: u64,
    pub elapsed_ms: u64,
    pub payload_bytes: usize,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct HookRunReport {
    pub exit_code: u8,
    pub status: DeliveryStatus,
    pub budget: DeliveryBudget,
    pub diagnostics: Vec<DeliveryDiagnostic>,
}

/// Local observer storage receipt. This acknowledges durable receipt only and
/// is never a host approval decision or answer.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct SocketReceipt {
    pub stored: bool,
    pub dedup_key: String,
}

impl SocketReceipt {
    pub fn encode_line(&self) -> Result<String, HookError> {
        if !valid_event_dedup_key(&self.dedup_key) {
            return Err(HookError::Socket("invalid receipt dedup key"));
        }
        let mut line = serde_json::to_string(self)
            .map_err(|_| HookError::Socket("serialize local receipt"))?;
        line.push('\n');
        Ok(line)
    }

    pub fn decode_line(raw: &str) -> Result<Self, HookError> {
        let line = raw.trim_end_matches(['\r', '\n']);
        let receipt: Self =
            serde_json::from_str(line).map_err(|_| HookError::Socket("invalid local receipt"))?;
        if !valid_event_dedup_key(&receipt.dedup_key) {
            return Err(HookError::Socket("invalid receipt dedup key"));
        }
        Ok(receipt)
    }
}

fn valid_event_dedup_key(raw: &str) -> bool {
    raw.starts_with("event:")
        && raw.len() == 38
        && raw
            .bytes()
            .skip(6)
            .all(|byte| byte.is_ascii_digit() || (b'a'..=b'f').contains(&byte))
}

pub fn invoke_host_event(raw: &str, config: &HookRuntimeConfig) -> HookRunReport {
    invoke_host_bytes(raw.as_bytes(), config)
}

pub fn invoke_host_bytes(raw: &[u8], config: &HookRuntimeConfig) -> HookRunReport {
    invoke_host_bytes_with_connector(raw, config, None)
}

fn invoke_host_bytes_with_connector(
    raw: &[u8],
    config: &HookRuntimeConfig,
    mut socket_connector: Option<SocketConnector>,
) -> HookRunReport {
    let started = Instant::now();
    if config.mode == DeliveryMode::Disabled {
        return report(
            started,
            config,
            raw.len(),
            DeliveryStatus::Disabled,
            Vec::new(),
        );
    }

    if config.timeout_ms == 0
        || config.timeout_ms > MAX_TIMEOUT_MS
        || config.max_payload_bytes == 0
        || config.max_payload_bytes > HARD_MAX_PAYLOAD_BYTES
    {
        return report(
            started,
            config,
            raw.len(),
            DeliveryStatus::Dropped {
                code: DeliveryDiagnostic::InvalidConfig,
            },
            vec![DeliveryDiagnostic::InvalidConfig],
        );
    }
    if raw.len() > config.max_payload_bytes {
        return report(
            started,
            config,
            raw.len(),
            DeliveryStatus::Rejected {
                code: ObservationErrorCode::PayloadTooLarge,
            },
            vec![DeliveryDiagnostic::PayloadTooLarge],
        );
    }

    let root = match ControlledRoot::new(&config.root) {
        Ok(root) => root,
        Err(_) => {
            return report(
                started,
                config,
                raw.len(),
                DeliveryStatus::Dropped {
                    code: DeliveryDiagnostic::InvalidRoot,
                },
                vec![DeliveryDiagnostic::InvalidRoot],
            );
        }
    };

    let event = match ObservationEvent::from_json_bytes(raw, config.max_payload_bytes) {
        Ok(event) => event,
        Err(HookError::InvalidObservation { code }) => {
            return report(
                started,
                config,
                raw.len(),
                DeliveryStatus::Rejected { code },
                vec![DeliveryDiagnostic::from(code)],
            );
        }
        Err(_) => {
            return report(
                started,
                config,
                raw.len(),
                DeliveryStatus::Rejected {
                    code: ObservationErrorCode::InvalidFieldValue,
                },
                vec![DeliveryDiagnostic::InvalidFieldValue],
            );
        }
    };
    let encoded = match encode_spool_record(&event) {
        Ok(encoded) => encoded,
        Err(_) => {
            return report(
                started,
                config,
                raw.len(),
                DeliveryStatus::Dropped {
                    code: DeliveryDiagnostic::InvalidConfig,
                },
                vec![DeliveryDiagnostic::InvalidConfig],
            );
        }
    };
    let payload_bytes = encoded.len() + 1;
    let dedup_key = event.dedup_key();

    match config.mode {
        DeliveryMode::Disabled => unreachable!("disabled mode returned before delivery"),
        DeliveryMode::Spool => {
            let Some(spool_path) = &config.spool_path else {
                return report(
                    started,
                    config,
                    payload_bytes,
                    DeliveryStatus::Dropped {
                        code: DeliveryDiagnostic::InvalidConfig,
                    },
                    vec![DeliveryDiagnostic::InvalidConfig],
                );
            };
            match append_spool_event(&root, spool_path, &event) {
                Ok(outcome) => report(
                    started,
                    config,
                    payload_bytes,
                    DeliveryStatus::Spooled {
                        dedup_key,
                        duplicate: outcome.duplicate,
                        fallback: None,
                    },
                    Vec::new(),
                ),
                Err(_) => report(
                    started,
                    config,
                    payload_bytes,
                    DeliveryStatus::Dropped {
                        code: DeliveryDiagnostic::SpoolWriteFailed,
                    },
                    vec![DeliveryDiagnostic::SpoolWriteFailed],
                ),
            }
        }
        DeliveryMode::LocalSocket => {
            let Some(socket_path) = &config.socket_path else {
                return report(
                    started,
                    config,
                    payload_bytes,
                    DeliveryStatus::Dropped {
                        code: DeliveryDiagnostic::InvalidConfig,
                    },
                    vec![DeliveryDiagnostic::InvalidConfig],
                );
            };
            let timeout = Duration::from_millis(config.timeout_ms);
            let attempt = match root.socket_path(socket_path) {
                Ok(path) => socket_exchange_with_connector(
                    &path,
                    &encoded,
                    &dedup_key,
                    timeout,
                    socket_connector.take(),
                ),
                Err(_) => SocketAttempt::Offline,
            };
            if matches!(attempt, SocketAttempt::Delivered) {
                return report(
                    started,
                    config,
                    payload_bytes,
                    DeliveryStatus::Delivered {
                        dedup_key: dedup_key.clone(),
                    },
                    Vec::new(),
                );
            }
            let fallback = match attempt {
                SocketAttempt::Offline => FallbackReason::Offline,
                SocketAttempt::Timeout => FallbackReason::Timeout,
                SocketAttempt::Protocol => FallbackReason::Protocol,
                SocketAttempt::Delivered => unreachable!("handled above"),
            };
            let diagnostic = match fallback {
                FallbackReason::Offline => DeliveryDiagnostic::SocketOffline,
                FallbackReason::Timeout => DeliveryDiagnostic::SocketTimeout,
                FallbackReason::Protocol => DeliveryDiagnostic::SocketProtocol,
            };
            let Some(spool_path) = &config.spool_path else {
                return report(
                    started,
                    config,
                    payload_bytes,
                    DeliveryStatus::Dropped {
                        code: DeliveryDiagnostic::InvalidConfig,
                    },
                    vec![diagnostic, DeliveryDiagnostic::InvalidConfig],
                );
            };
            match append_spool_event(&root, spool_path, &event) {
                Ok(outcome) => report(
                    started,
                    config,
                    payload_bytes,
                    DeliveryStatus::Spooled {
                        dedup_key,
                        duplicate: outcome.duplicate,
                        fallback: Some(fallback),
                    },
                    vec![diagnostic],
                ),
                Err(_) => report(
                    started,
                    config,
                    payload_bytes,
                    DeliveryStatus::Dropped {
                        code: DeliveryDiagnostic::SpoolWriteFailed,
                    },
                    vec![diagnostic, DeliveryDiagnostic::SpoolWriteFailed],
                ),
            }
        }
    }
}

/// Host-hook entrypoint adapter. It never writes to the supplied output and
/// always reports exit code zero so observation failures cannot block a host.
pub fn run_hook_io<R: Read, W: Write>(
    input: &mut R,
    output: &mut W,
    config: &HookRuntimeConfig,
) -> HookRunReport {
    let started = Instant::now();
    let _ = output;
    if config.mode == DeliveryMode::Disabled {
        return report(started, config, 0, DeliveryStatus::Disabled, Vec::new());
    }
    let limit = HARD_MAX_PAYLOAD_BYTES.saturating_add(1);
    let mut raw = Vec::new();
    let read_result = input.take(limit as u64).read_to_end(&mut raw);
    match read_result {
        Ok(_) => invoke_host_bytes(&raw, config),
        Err(_) => report(
            started,
            config,
            raw.len(),
            DeliveryStatus::Dropped {
                code: DeliveryDiagnostic::HostInputReadFailed,
            },
            vec![DeliveryDiagnostic::HostInputReadFailed],
        ),
    }
}

fn report(
    started: Instant,
    config: &HookRuntimeConfig,
    payload_bytes: usize,
    status: DeliveryStatus,
    diagnostics: Vec<DeliveryDiagnostic>,
) -> HookRunReport {
    HookRunReport {
        exit_code: 0,
        status,
        budget: DeliveryBudget {
            max_elapsed_ms: config.timeout_ms,
            elapsed_ms: started.elapsed().as_millis().min(u64::MAX as u128) as u64,
            payload_bytes,
        },
        diagnostics,
    }
}

enum SocketAttempt {
    Delivered,
    Offline,
    Timeout,
    Protocol,
}

#[cfg(unix)]
type SocketStream = std::os::unix::net::UnixStream;
#[cfg(not(unix))]
type SocketStream = io::Empty;

type SocketConnector = Box<dyn FnOnce(&std::path::Path) -> io::Result<SocketStream> + Send>;

#[cfg(unix)]
fn socket_exchange_with_connector(
    path: &std::path::Path,
    record: &str,
    dedup_key: &str,
    timeout: Duration,
    connector: Option<SocketConnector>,
) -> SocketAttempt {
    use std::os::unix::net::UnixStream;
    use std::sync::mpsc;

    let path = path.to_path_buf();
    let mut payload = Vec::with_capacity(record.len() + 1);
    payload.extend_from_slice(record.as_bytes());
    payload.push(b'\n');
    let dedup_key = dedup_key.to_string();
    let (sender, receiver) = mpsc::sync_channel(1);
    let worker = std::thread::Builder::new()
        .name("openuu-hook-socket".to_string())
        .spawn(move || {
            let result = (|| -> SocketAttempt {
                let stream = match connector {
                    Some(connect) => connect(&path),
                    None => UnixStream::connect(&path),
                };
                let stream = match stream {
                    Ok(stream) => stream,
                    Err(_) => return SocketAttempt::Offline,
                };
                exchange_on_stream(stream, &payload, &dedup_key, timeout)
            })();
            let _ = sender.send(result);
        });
    if worker.is_err() {
        return SocketAttempt::Offline;
    }
    match receiver.recv_timeout(timeout) {
        Ok(attempt) => attempt,
        Err(mpsc::RecvTimeoutError::Timeout) => SocketAttempt::Timeout,
        Err(mpsc::RecvTimeoutError::Disconnected) => SocketAttempt::Offline,
    }
}

#[cfg(not(unix))]
fn socket_exchange_with_connector(
    _path: &std::path::Path,
    _record: &str,
    _dedup_key: &str,
    _timeout: Duration,
    _connector: Option<SocketConnector>,
) -> SocketAttempt {
    SocketAttempt::Offline
}

#[cfg(unix)]
fn exchange_on_stream(
    mut stream: std::os::unix::net::UnixStream,
    payload: &[u8],
    dedup_key: &str,
    timeout: Duration,
) -> SocketAttempt {
    use std::io::{BufRead, BufReader};

    if stream.set_write_timeout(Some(timeout)).is_err()
        || stream.set_read_timeout(Some(timeout)).is_err()
    {
        return SocketAttempt::Protocol;
    }
    if let Err(error) = stream.write_all(payload) {
        return if is_timeout(&error) {
            SocketAttempt::Timeout
        } else {
            SocketAttempt::Offline
        };
    }
    if let Err(error) = stream.flush() {
        return if is_timeout(&error) {
            SocketAttempt::Timeout
        } else {
            SocketAttempt::Offline
        };
    }
    let mut reader = BufReader::new(stream);
    let mut response = Vec::new();
    match reader
        .by_ref()
        .take((MAX_SOCKET_RECEIPT_BYTES + 1) as u64)
        .read_until(b'\n', &mut response)
    {
        Ok(0) => SocketAttempt::Offline,
        Ok(_) => {
            if response.len() > MAX_SOCKET_RECEIPT_BYTES || !response.ends_with(b"\n") {
                return SocketAttempt::Protocol;
            }
            let Ok(text) = std::str::from_utf8(&response) else {
                return SocketAttempt::Protocol;
            };
            match SocketReceipt::decode_line(text) {
                Ok(receipt) if receipt.stored && receipt.dedup_key == dedup_key => {
                    SocketAttempt::Delivered
                }
                _ => SocketAttempt::Protocol,
            }
        }
        Err(error) if is_timeout(&error) => SocketAttempt::Timeout,
        Err(_) => SocketAttempt::Offline,
    }
}

#[cfg(unix)]
fn is_timeout(error: &io::Error) -> bool {
    matches!(
        error.kind(),
        io::ErrorKind::TimedOut | io::ErrorKind::WouldBlock
    )
}

#[cfg(all(test, unix))]
mod tests {
    use std::io::{BufRead, BufReader, Write};
    use std::os::unix::net::UnixStream;
    use std::thread;
    use std::time::{Duration, Instant};

    use tempfile::tempdir;

    use super::*;
    use crate::model::{
        derive_opaque_ref, HookEventName, HookSource, ObservationEvent, ObservedPhase,
        OpaqueRefKind, WaitKind, OBSERVATION_SCHEMA_VERSION,
    };
    use crate::spool::{decode_spool_record, recover_spool};

    fn event() -> ObservationEvent {
        ObservationEvent {
            schema_version: OBSERVATION_SCHEMA_VERSION,
            source: HookSource::Codex,
            event: HookEventName::PermissionRequest,
            session_ref: derive_opaque_ref(OpaqueRefKind::Session, "unit", "session"),
            turn_ref: derive_opaque_ref(OpaqueRefKind::Turn, "unit", "turn"),
            request_ref: Some(derive_opaque_ref(OpaqueRefKind::Request, "unit", "request")),
            phase: ObservedPhase::WaitingApproval,
            wait_kind: Some(WaitKind::Approval),
            observed_at_ms: 1_700_000_000_100,
        }
    }

    fn config(root: &ControlledRoot, timeout_ms: u64) -> HookRuntimeConfig {
        let mut config = HookRuntimeConfig::local_socket(
            root.canonical_path(),
            RelativePath::new("run/observer.sock").expect("socket path"),
            RelativePath::new("state/outbox.jsonl").expect("spool path"),
        );
        config.timeout_ms = timeout_ms;
        config
    }

    #[test]
    fn hung_socket_times_out_fast_spools_and_keeps_exit_zero() {
        let directory = tempdir().expect("temp root");
        let root = ControlledRoot::new(directory.path()).expect("root");
        let event = event();
        let raw = serde_json::to_vec(&event).expect("event json");
        let (client, server) = UnixStream::pair().expect("stream pair");
        let server_thread = thread::spawn(move || {
            let mut reader = BufReader::new(server);
            let mut line = String::new();
            reader.read_line(&mut line).expect("read observation");
            thread::sleep(Duration::from_millis(160));
            line
        });
        let config = config(&root, 35);
        let started = Instant::now();
        let report =
            invoke_host_bytes_with_connector(&raw, &config, Some(Box::new(move |_| Ok(client))));
        let elapsed = started.elapsed();

        assert_eq!(report.exit_code, 0);
        assert!(elapsed < Duration::from_millis(300));
        assert!(report.budget.elapsed_ms < 300);
        assert!(matches!(
            report.status,
            DeliveryStatus::Spooled {
                ref fallback,
                duplicate: false,
                ..
            } if *fallback == Some(FallbackReason::Timeout)
        ));
        assert!(report
            .diagnostics
            .contains(&DeliveryDiagnostic::SocketTimeout));
        let received = server_thread.join().expect("server join");
        assert_eq!(decode_spool_record(received.trim()).expect("decode"), event);
        let recovered = recover_spool(
            &root,
            &RelativePath::new("state/outbox.jsonl").expect("spool path"),
        )
        .expect("recover");
        assert_eq!(recovered.events.len(), 1);
        assert_eq!(recovered.events[0].event, event);
    }

    #[test]
    fn exact_storage_receipt_delivers_without_spooling() {
        let directory = tempdir().expect("temp root");
        let root = ControlledRoot::new(directory.path()).expect("root");
        let event = event();
        let raw = serde_json::to_vec(&event).expect("event json");
        let (client, server) = UnixStream::pair().expect("stream pair");
        let expected = event.clone();
        let server_thread = thread::spawn(move || {
            let mut stream = server;
            let mut line = String::new();
            BufReader::new(stream.try_clone().expect("clone"))
                .read_line(&mut line)
                .expect("read observation");
            assert_eq!(decode_spool_record(line.trim()).expect("decode"), expected);
            let receipt = SocketReceipt {
                stored: true,
                dedup_key: expected.dedup_key(),
            };
            stream
                .write_all(receipt.encode_line().expect("receipt").as_bytes())
                .expect("write receipt");
            line
        });
        let config = config(&root, 100);
        let report =
            invoke_host_bytes_with_connector(&raw, &config, Some(Box::new(move |_| Ok(client))));
        server_thread.join().expect("server join");

        assert_eq!(report.exit_code, 0);
        assert!(matches!(report.status, DeliveryStatus::Delivered { .. }));
        assert!(report.diagnostics.is_empty());
        assert!(!root.canonical_path().join("state/outbox.jsonl").exists());
        let serialized = serde_json::to_string(&report).expect("report json");
        assert!(!serialized.contains("decision"));
        assert!(!serialized.contains("approved"));
    }

    #[test]
    fn receipt_with_approval_field_is_rejected_as_protocol_and_spooled() {
        let directory = tempdir().expect("temp root");
        let root = ControlledRoot::new(directory.path()).expect("root");
        let event = event();
        let raw = serde_json::to_vec(&event).expect("event json");
        let (client, server) = UnixStream::pair().expect("stream pair");
        let expected = event.clone();
        let server_thread = thread::spawn(move || {
            let mut stream = server;
            let mut line = String::new();
            BufReader::new(stream.try_clone().expect("clone"))
                .read_line(&mut line)
                .expect("read observation");
            let receipt = serde_json::json!({
                "stored": true,
                "dedup_key": expected.dedup_key(),
                "decision": "allow"
            });
            writeln!(stream, "{receipt}").expect("write invalid receipt");
        });
        let config = config(&root, 100);
        let report =
            invoke_host_bytes_with_connector(&raw, &config, Some(Box::new(move |_| Ok(client))));
        server_thread.join().expect("server join");

        assert_eq!(report.exit_code, 0);
        assert!(matches!(
            report.status,
            DeliveryStatus::Spooled {
                ref fallback,
                duplicate: false,
                ..
            } if *fallback == Some(FallbackReason::Protocol)
        ));
        assert!(report
            .diagnostics
            .contains(&DeliveryDiagnostic::SocketProtocol));
        let serialized = serde_json::to_string(&report).expect("report json");
        assert!(!serialized.contains("\"decision\""));
        assert!(!serialized.contains("\"approved\""));
        assert_eq!(
            recover_spool(
                &root,
                &RelativePath::new("state/outbox.jsonl").expect("spool path")
            )
            .expect("recover")
            .events
            .len(),
            1
        );
    }
}
