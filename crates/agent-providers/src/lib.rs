//! Read-only source adapters and replay fixtures for Agent Monitor.
//!
//! This crate deliberately has no UI, network, process-spawning, or write-action
//! dependency. Hosts collect approved read-only responses and pass them to the
//! parsers. All identifiers and aliases emitted here are opaque or explicitly
//! safe; task text, prompts, commands, paths, and raw output are never retained.

pub mod antigravity;
pub mod claude;
pub mod codex;
pub mod model;
pub mod orca;
pub mod redact;
pub mod registry;
pub mod replay;
mod util;

pub use model::*;
pub use registry::{ProviderRegistry, SourceReport};
pub use replay::ScriptedAdapter;
