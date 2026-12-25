//! Read-only, privacy-preserving observation hook support for Agent Monitor.
//!
//! The crate never resolves a user home directory, never invokes another
//! program, and never writes a host approval response. Every filesystem
//! operation is rooted in an explicit [`ControlledRoot`].

mod config;
mod delivery;
mod diff;
mod error;
mod model;
mod paths;
mod spool;

pub use config::{
    apply_install, apply_uninstall, preview_install, preview_uninstall, ApplyResult,
    HookInstallSpec, InstallPreview, UninstallPreview, PRODUCT_MARKER_KEY,
};
pub use delivery::{
    invoke_host_bytes, invoke_host_event, run_hook_io, DeliveryBudget, DeliveryDiagnostic,
    DeliveryMode, DeliveryStatus, FallbackReason, HookRunReport, HookRuntimeConfig, SocketReceipt,
};
pub use error::{HookError, ObservationErrorCode};
pub use model::{
    derive_event_id, derive_opaque_ref, event_dedup_key, HookEventName, HookSource,
    ObservationEvent, ObservedPhase, OpaqueRefKind, WaitKind, OBSERVATION_SCHEMA_VERSION,
};
pub use paths::{ControlledRoot, RelativePath};
pub use spool::{
    append_spool_event, decode_spool_record, encode_spool_record, recover_spool, RecoveredEvent,
    RecoveryDiagnostic, RecoveryIssue, RecoveryReport, SpoolAppendOutcome, SPOOL_RECORD_KIND,
    SPOOL_SCHEMA_VERSION,
};
