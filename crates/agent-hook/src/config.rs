use std::collections::HashSet;
use std::fmt;
use std::path::PathBuf;

use serde::de::{self, Deserializer, MapAccess, SeqAccess, Visitor};
use serde::{Deserialize, Serialize};
use serde_json::{json, Map, Value};
use sha2::{Digest, Sha256};

use crate::delivery::MAX_TIMEOUT_MS;
use crate::diff::unified_diff;
use crate::error::HookError;
use crate::model::{HookEventName, HookSource};
use crate::paths::{ControlledRoot, RelativePath};

pub const PRODUCT_MARKER_KEY: &str = "__openuu_agent_monitor";
const PRODUCT_NAME: &str = "openuu-agent-monitor";
const MARKER_SCHEMA_VERSION: u32 = 1;
const MAX_CONFIG_BYTES: usize = 1024 * 1024;
const BACKUP_ROOT: &str = ".openuu-agent-hook/backups";

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct HookInstallSpec {
    pub hook_id: String,
    pub events: Vec<HookEventName>,
    pub command: String,
    #[serde(default = "default_matcher")]
    pub matcher: String,
    #[serde(default = "default_timeout_ms")]
    pub timeout_ms: u64,
}

fn default_matcher() -> String {
    "*".to_string()
}

fn default_timeout_ms() -> u64 {
    crate::delivery::DEFAULT_TIMEOUT_MS
}

impl HookInstallSpec {
    pub fn new(
        hook_id: impl Into<String>,
        events: Vec<HookEventName>,
        command: impl Into<String>,
    ) -> Self {
        Self {
            hook_id: hook_id.into(),
            events,
            command: command.into(),
            matcher: default_matcher(),
            timeout_ms: default_timeout_ms(),
        }
    }

    pub fn validate(&self) -> Result<(), HookError> {
        if !valid_hook_id(&self.hook_id) {
            return Err(HookError::InvalidRequest { field: "hook_id" });
        }
        if self.events.is_empty() || self.events.len() > 16 {
            return Err(HookError::InvalidRequest { field: "events" });
        }
        let unique: HashSet<_> = self.events.iter().copied().collect();
        if unique.len() != self.events.len() {
            return Err(HookError::InvalidRequest { field: "events" });
        }
        if self.command.trim().is_empty()
            || self.command.len() > 512
            || self.command.chars().any(char::is_control)
        {
            return Err(HookError::InvalidRequest { field: "command" });
        }
        if self.matcher.trim().is_empty()
            || self.matcher.len() > 128
            || self.matcher.chars().any(char::is_control)
        {
            return Err(HookError::InvalidRequest { field: "matcher" });
        }
        if self.timeout_ms == 0 || self.timeout_ms > MAX_TIMEOUT_MS {
            return Err(HookError::InvalidRequest {
                field: "timeout_ms",
            });
        }
        Ok(())
    }
}

#[derive(Debug, Clone)]
pub struct InstallPreview {
    pub source: HookSource,
    pub config_path: RelativePath,
    pub target_path: PathBuf,
    pub before_sha256: Option<String>,
    pub after_sha256: String,
    pub backup_path_plan: Option<PathBuf>,
    pub diff: String,
    pub changed: bool,
    pub plan_id: String,
    plan: MutationPlan,
}

#[derive(Debug, Clone)]
pub struct UninstallPreview {
    pub config_path: RelativePath,
    pub target_path: PathBuf,
    pub before_sha256: Option<String>,
    pub after_sha256: String,
    pub backup_path_plan: Option<PathBuf>,
    pub diff: String,
    pub changed: bool,
    pub plan_id: String,
    pub removed_entries: usize,
    plan: MutationPlan,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ApplyResult {
    pub target_path: PathBuf,
    pub sha256: String,
    pub backup_path: Option<PathBuf>,
    pub wrote_file: bool,
    pub already_current: bool,
}

#[derive(Debug, Clone)]
struct MutationPlan {
    root_canonical: PathBuf,
    config_path: RelativePath,
    target_path: PathBuf,
    before_bytes: Option<Vec<u8>>,
    after_bytes: Vec<u8>,
    backup_relative: Option<RelativePath>,
    backup_path: Option<PathBuf>,
    changed: bool,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum ConfigLayout {
    Array,
    EventMap,
}

impl ConfigLayout {
    fn as_str(self) -> &'static str {
        match self {
            Self::Array => "array",
            Self::EventMap => "event_map",
        }
    }

    fn parse(raw: &str) -> Option<Self> {
        match raw {
            "array" => Some(Self::Array),
            "event_map" => Some(Self::EventMap),
            _ => None,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
struct ManagedMarker {
    owner_id: String,
    source: HookSource,
    layout: ConfigLayout,
}

struct HookScan {
    markers: Vec<ManagedMarker>,
    managed_entries: Vec<String>,
}

pub fn preview_install(
    root: &ControlledRoot,
    source: HookSource,
    config_path: &RelativePath,
    spec: &HookInstallSpec,
) -> Result<InstallPreview, HookError> {
    spec.validate()?;
    let before_bytes = root.read_optional_regular_file(config_path, MAX_CONFIG_BYTES)?;
    let before_text = before_bytes
        .as_deref()
        .map(|bytes| {
            std::str::from_utf8(bytes)
                .map(str::to_string)
                .map_err(|_| HookError::MalformedConfig)
        })
        .transpose()?;

    let (layout, mut document) = if let Some(text) = &before_text {
        let value = parse_unique_config(text)?;
        let layout = detect_layout(&value, source)?;
        let mut document = value;
        if !document
            .as_object()
            .is_some_and(|object| object.contains_key("hooks"))
        {
            let empty_hooks = match layout {
                ConfigLayout::Array => Value::Array(Vec::new()),
                ConfigLayout::EventMap => Value::Object(Map::new()),
            };
            document
                .as_object_mut()
                .ok_or(HookError::MalformedConfig)?
                .insert("hooks".to_string(), empty_hooks);
        }
        (layout, document)
    } else {
        let layout = default_layout(source);
        let mut document = Map::new();
        document.insert(
            "hooks".to_string(),
            match layout {
                ConfigLayout::Array => Value::Array(Vec::new()),
                ConfigLayout::EventMap => Value::Object(Map::new()),
            },
        );
        (layout, Value::Object(document))
    };

    let hooks = document.get("hooks").ok_or(HookError::ConfigConflict)?;
    validate_hooks_shape(hooks, layout)?;
    let scan = scan_hooks(hooks, Some(spec))?;
    for marker in &scan.markers {
        if marker.owner_id != spec.hook_id {
            return Err(HookError::ManagedOwnerConflict);
        }
        if marker.source != source || marker.layout != layout {
            return Err(HookError::ConfigConflict);
        }
    }
    let desired = desired_entries(source, layout, spec)?;
    let desired_keys: Vec<String> = desired
        .iter()
        .map(canonical_json)
        .collect::<Result<_, _>>()?;
    if same_string_set(&scan.managed_entries, &desired_keys) {
        let after_bytes = before_bytes.clone().ok_or(HookError::ConfigConflict)?;
        return build_install_preview(
            root,
            source,
            config_path,
            before_bytes,
            before_text,
            after_bytes,
            false,
        );
    }

    remove_marked_objects(document.get_mut("hooks").ok_or(HookError::ConfigConflict)?);
    insert_desired(
        document.get_mut("hooks").ok_or(HookError::ConfigConflict)?,
        layout,
        source,
        spec,
    )?;
    let after_bytes = serialize_config(&document)?;
    build_install_preview(
        root,
        source,
        config_path,
        before_bytes,
        before_text,
        after_bytes,
        true,
    )
}

pub fn apply_install(
    root: &ControlledRoot,
    preview: &InstallPreview,
) -> Result<ApplyResult, HookError> {
    apply_plan(root, &preview.plan)
}

pub fn preview_uninstall(
    root: &ControlledRoot,
    config_path: &RelativePath,
) -> Result<UninstallPreview, HookError> {
    let before_bytes = root.read_optional_regular_file(config_path, MAX_CONFIG_BYTES)?;
    let Some(before_bytes_value) = before_bytes.clone() else {
        return Ok(unchanged_uninstall_preview(root, config_path, None, 0));
    };
    let before_text = std::str::from_utf8(&before_bytes_value)
        .map(str::to_string)
        .map_err(|_| HookError::MalformedConfig)?;
    let mut document = parse_unique_config(&before_text)?;
    let before_sha256 = sha256_hex(&before_bytes_value);
    let Some(hooks) = document.get_mut("hooks") else {
        return Ok(unchanged_uninstall_preview(
            root,
            config_path,
            Some(before_bytes_value),
            0,
        ));
    };
    let layout = match hooks {
        Value::Array(_) => ConfigLayout::Array,
        Value::Object(_) => ConfigLayout::EventMap,
        _ => return Err(HookError::ConfigConflict),
    };
    validate_hooks_shape(hooks, layout)?;
    let scan = scan_hooks(hooks, None)?;
    let removed_entries = scan.markers.len();

    if removed_entries == 0 {
        return Ok(unchanged_uninstall_preview(
            root,
            config_path,
            Some(before_bytes_value),
            0,
        ));
    }

    remove_marked_objects(hooks);
    let after_bytes = serialize_config(&document)?;
    let after_sha256 = sha256_hex(&after_bytes);
    let backup_relative = backup_path_for(config_path, &before_sha256)?;
    let backup_path = root.target_path(&backup_relative);
    let plan = MutationPlan {
        root_canonical: root.canonical_path().to_path_buf(),
        config_path: config_path.clone(),
        target_path: root.target_path(config_path),
        before_bytes: Some(before_bytes_value),
        after_bytes: after_bytes.clone(),
        backup_relative: Some(backup_relative),
        backup_path: Some(backup_path.clone()),
        changed: true,
    };
    let plan_id = plan_id(
        "uninstall",
        config_path,
        Some(&before_sha256),
        &after_sha256,
    );
    let after_text = String::from_utf8(after_bytes).map_err(|_| HookError::MalformedConfig)?;
    Ok(UninstallPreview {
        config_path: config_path.clone(),
        target_path: root.target_path(config_path),
        before_sha256: Some(before_sha256),
        after_sha256,
        backup_path_plan: Some(backup_path),
        diff: unified_diff(&config_path.to_string(), &before_text, &after_text),
        changed: true,
        plan_id,
        removed_entries,
        plan,
    })
}

fn unchanged_uninstall_preview(
    root: &ControlledRoot,
    config_path: &RelativePath,
    before_bytes: Option<Vec<u8>>,
    removed_entries: usize,
) -> UninstallPreview {
    let before_sha256 = before_bytes.as_deref().map(sha256_hex);
    let after_bytes = before_bytes.clone().unwrap_or_default();
    let after_sha256 = sha256_hex(&after_bytes);
    let plan = MutationPlan {
        root_canonical: root.canonical_path().to_path_buf(),
        config_path: config_path.clone(),
        target_path: root.target_path(config_path),
        before_bytes,
        after_bytes,
        backup_relative: None,
        backup_path: None,
        changed: false,
    };
    let plan_id = plan_id(
        "uninstall",
        config_path,
        before_sha256.as_deref(),
        &after_sha256,
    );
    UninstallPreview {
        config_path: config_path.clone(),
        target_path: root.target_path(config_path),
        before_sha256,
        after_sha256,
        backup_path_plan: None,
        diff: String::new(),
        changed: false,
        plan_id,
        removed_entries,
        plan,
    }
}

pub fn apply_uninstall(
    root: &ControlledRoot,
    preview: &UninstallPreview,
) -> Result<ApplyResult, HookError> {
    apply_plan(root, &preview.plan)
}

fn build_install_preview(
    root: &ControlledRoot,
    source: HookSource,
    config_path: &RelativePath,
    before_bytes: Option<Vec<u8>>,
    before_text: Option<String>,
    after_bytes: Vec<u8>,
    mutate: bool,
) -> Result<InstallPreview, HookError> {
    let before_sha256 = before_bytes.as_deref().map(sha256_hex);
    let after_sha256 = sha256_hex(&after_bytes);
    let changed = mutate && before_bytes.as_deref() != Some(after_bytes.as_slice());
    let after_text =
        String::from_utf8(after_bytes.clone()).map_err(|_| HookError::MalformedConfig)?;
    let backup_relative = if changed {
        before_sha256
            .as_deref()
            .map(|hash| backup_path_for(config_path, hash))
            .transpose()?
    } else {
        None
    };
    let backup_path = backup_relative
        .as_ref()
        .map(|relative| root.target_path(relative));
    let plan_id = plan_id(
        "install",
        config_path,
        before_sha256.as_deref(),
        &after_sha256,
    );
    let diff = if changed {
        unified_diff(
            &config_path.to_string(),
            before_text.as_deref().unwrap_or(""),
            &after_text,
        )
    } else {
        String::new()
    };
    let plan = MutationPlan {
        root_canonical: root.canonical_path().to_path_buf(),
        config_path: config_path.clone(),
        target_path: root.target_path(config_path),
        before_bytes,
        after_bytes,
        backup_relative,
        backup_path: backup_path.clone(),
        changed,
    };
    Ok(InstallPreview {
        source,
        config_path: config_path.clone(),
        target_path: root.target_path(config_path),
        before_sha256,
        after_sha256,
        backup_path_plan: backup_path,
        diff,
        changed,
        plan_id,
        plan,
    })
}

fn apply_plan(root: &ControlledRoot, plan: &MutationPlan) -> Result<ApplyResult, HookError> {
    if root.canonical_path() != plan.root_canonical {
        return Err(HookError::StalePreview);
    }
    let current = root.read_optional_regular_file(&plan.config_path, MAX_CONFIG_BYTES)?;
    if current.as_deref() == Some(plan.after_bytes.as_slice()) {
        return Ok(ApplyResult {
            target_path: plan.target_path.clone(),
            sha256: sha256_hex(&plan.after_bytes),
            backup_path: None,
            wrote_file: false,
            already_current: true,
        });
    }
    if current != plan.before_bytes {
        return Err(HookError::StalePreview);
    }
    if !plan.changed {
        return Ok(ApplyResult {
            target_path: plan.target_path.clone(),
            sha256: sha256_hex(&plan.after_bytes),
            backup_path: None,
            wrote_file: false,
            already_current: true,
        });
    }

    let mut written_backup_path = None;
    if let (Some(before), Some(backup_relative), Some(backup_path)) = (
        plan.before_bytes.as_deref(),
        plan.backup_relative.as_ref(),
        plan.backup_path.as_ref(),
    ) {
        match root.read_optional_regular_file(backup_relative, MAX_CONFIG_BYTES)? {
            Some(existing) if existing != before => return Err(HookError::BackupMismatch),
            Some(existing) if sha256_hex(&existing) != sha256_hex(before) => {
                return Err(HookError::BackupMismatch);
            }
            Some(_) => {}
            None => {
                root.atomic_write(backup_relative, before)?;
                let verified = root
                    .read_optional_regular_file(backup_relative, MAX_CONFIG_BYTES)?
                    .ok_or(HookError::BackupMismatch)?;
                if verified != before {
                    return Err(HookError::BackupMismatch);
                }
            }
        }
        written_backup_path = Some(backup_path.clone());
    }

    root.atomic_write(&plan.config_path, &plan.after_bytes)?;
    let verified = root
        .read_optional_regular_file(&plan.config_path, MAX_CONFIG_BYTES)?
        .ok_or(HookError::VerificationFailed)?;
    if verified != plan.after_bytes {
        return Err(HookError::VerificationFailed);
    }
    Ok(ApplyResult {
        target_path: plan.target_path.clone(),
        sha256: sha256_hex(&verified),
        backup_path: written_backup_path,
        wrote_file: true,
        already_current: false,
    })
}

fn detect_layout(document: &Value, source: HookSource) -> Result<ConfigLayout, HookError> {
    let object = document.as_object().ok_or(HookError::MalformedConfig)?;
    match object.get("hooks") {
        Some(Value::Array(_)) => Ok(ConfigLayout::Array),
        Some(Value::Object(_)) => Ok(ConfigLayout::EventMap),
        Some(_) => Err(HookError::ConfigConflict),
        None => Ok(default_layout(source)),
    }
}

fn default_layout(source: HookSource) -> ConfigLayout {
    match source {
        HookSource::Claude => ConfigLayout::EventMap,
        HookSource::Codex | HookSource::Orca | HookSource::Antigravity => ConfigLayout::Array,
    }
}

fn validate_hooks_shape(hooks: &Value, layout: ConfigLayout) -> Result<(), HookError> {
    match layout {
        ConfigLayout::Array => {
            let items = hooks.as_array().ok_or(HookError::ConfigConflict)?;
            if items.iter().any(|item| !item.is_object()) {
                return Err(HookError::ConfigConflict);
            }
        }
        ConfigLayout::EventMap => {
            let events = hooks.as_object().ok_or(HookError::ConfigConflict)?;
            for event_entries in events.values() {
                let entries = event_entries.as_array().ok_or(HookError::ConfigConflict)?;
                for entry in entries {
                    let object = entry.as_object().ok_or(HookError::ConfigConflict)?;
                    if let Some(inner) = object.get("hooks") {
                        let inner = inner.as_array().ok_or(HookError::ConfigConflict)?;
                        if inner.iter().any(|hook| !hook.is_object()) {
                            return Err(HookError::ConfigConflict);
                        }
                    }
                }
            }
        }
    }
    Ok(())
}

fn scan_hooks(
    hooks: &Value,
    conflict_spec: Option<&HookInstallSpec>,
) -> Result<HookScan, HookError> {
    let mut scan = HookScan {
        markers: Vec::new(),
        managed_entries: Vec::new(),
    };
    scan_value(hooks, conflict_spec, &mut scan)?;
    Ok(scan)
}

fn scan_value(
    value: &Value,
    conflict_spec: Option<&HookInstallSpec>,
    scan: &mut HookScan,
) -> Result<(), HookError> {
    match value {
        Value::Array(items) => {
            for item in items {
                scan_value(item, conflict_spec, scan)?;
            }
        }
        Value::Object(object) => {
            if let Some(raw_marker) = object.get(PRODUCT_MARKER_KEY) {
                let marker = parse_marker(raw_marker).ok_or(HookError::ConfigConflict)?;
                scan.managed_entries.push(canonical_json(value)?);
                scan.markers.push(marker);
                return Ok(());
            }
            if let Some(spec) = conflict_spec {
                check_third_party_conflict(object, spec)?;
            }
            for child in object.values() {
                scan_value(child, conflict_spec, scan)?;
            }
        }
        Value::Null | Value::Bool(_) | Value::Number(_) | Value::String(_) => {}
    }
    Ok(())
}

fn check_third_party_conflict(
    object: &Map<String, Value>,
    spec: &HookInstallSpec,
) -> Result<(), HookError> {
    for key in ["id", "hook_id", "observer_id"] {
        if object.get(key).and_then(Value::as_str) == Some(spec.hook_id.as_str()) {
            return Err(HookError::ConfigConflict);
        }
    }
    if object.get("command").and_then(Value::as_str) == Some(spec.command.as_str()) {
        return Err(HookError::ConfigConflict);
    }
    Ok(())
}

fn parse_marker(value: &Value) -> Option<ManagedMarker> {
    let object = value.as_object()?;
    if object.len() != 7
        || object.get("product").and_then(Value::as_str) != Some(PRODUCT_NAME)
        || object.get("schema_version").and_then(Value::as_u64)
            != Some(MARKER_SCHEMA_VERSION as u64)
        || object.get("read_only").and_then(Value::as_bool) != Some(true)
        || object.get("observe_only").and_then(Value::as_bool) != Some(true)
    {
        return None;
    }
    let owner_id = object.get("owner_id").and_then(Value::as_str)?;
    if !valid_hook_id(owner_id) {
        return None;
    }
    let source = object
        .get("source")
        .and_then(Value::as_str)?
        .parse::<HookSource>()
        .ok()?;
    let layout = ConfigLayout::parse(object.get("layout").and_then(Value::as_str)?)?;
    Some(ManagedMarker {
        owner_id: owner_id.to_string(),
        source,
        layout,
    })
}

fn desired_entries(
    source: HookSource,
    layout: ConfigLayout,
    spec: &HookInstallSpec,
) -> Result<Vec<Value>, HookError> {
    let marker = marker_value(source, layout, spec);
    let mut entries = Vec::with_capacity(spec.events.len());
    match layout {
        ConfigLayout::Array => {
            for event in &spec.events {
                let mut entry = json!({
                    "id": spec.hook_id,
                    "source": source.as_str(),
                    "event": event.host_name(),
                    "matcher": spec.matcher,
                    "async": true,
                    "fail_open": true,
                    "handler": {
                        "type": "command",
                        "command": spec.command,
                        "timeout_ms": spec.timeout_ms,
                        "mode": "observe_only"
                    }
                });
                entry
                    .as_object_mut()
                    .ok_or(HookError::ConfigConflict)?
                    .insert(PRODUCT_MARKER_KEY.to_string(), marker.clone());
                entries.push(entry);
            }
        }
        ConfigLayout::EventMap => {
            for _event in &spec.events {
                let mut entry = json!({
                    "type": "command",
                    "command": spec.command,
                    "timeout_ms": spec.timeout_ms,
                    "async": true,
                    "fail_open": true,
                    "mode": "observe_only"
                });
                entry
                    .as_object_mut()
                    .ok_or(HookError::ConfigConflict)?
                    .insert(PRODUCT_MARKER_KEY.to_string(), marker.clone());
                entries.push(entry);
            }
        }
    }
    Ok(entries)
}

fn marker_value(source: HookSource, layout: ConfigLayout, spec: &HookInstallSpec) -> Value {
    json!({
        "product": PRODUCT_NAME,
        "schema_version": MARKER_SCHEMA_VERSION,
        "owner_id": spec.hook_id,
        "source": source.as_str(),
        "layout": layout.as_str(),
        "read_only": true,
        "observe_only": true
    })
}

fn insert_desired(
    hooks: &mut Value,
    layout: ConfigLayout,
    source: HookSource,
    spec: &HookInstallSpec,
) -> Result<(), HookError> {
    let entries = desired_entries(source, layout, spec)?;
    match layout {
        ConfigLayout::Array => {
            hooks
                .as_array_mut()
                .ok_or(HookError::ConfigConflict)?
                .extend(entries);
        }
        ConfigLayout::EventMap => {
            let events = hooks.as_object_mut().ok_or(HookError::ConfigConflict)?;
            for (event, hook) in spec.events.iter().zip(entries) {
                let event_entries = events
                    .entry(event.host_name().to_string())
                    .or_insert_with(|| Value::Array(Vec::new()))
                    .as_array_mut()
                    .ok_or(HookError::ConfigConflict)?;
                event_entries.push(json!({
                    "matcher": spec.matcher,
                    "hooks": [hook]
                }));
            }
        }
    }
    Ok(())
}

fn remove_marked_objects(value: &mut Value) {
    let _ = strip_marked_objects(value);
}

fn strip_marked_objects(value: &mut Value) -> bool {
    match value {
        Value::Array(items) => {
            let mut removed = false;
            let mut kept = Vec::with_capacity(items.len());
            for mut item in std::mem::take(items) {
                if is_managed_marked_object(&item) {
                    removed = true;
                    continue;
                }
                if strip_marked_objects(&mut item) {
                    removed = true;
                    if is_empty_managed_group_shell(&item) {
                        continue;
                    }
                }
                kept.push(item);
            }
            *items = kept;
            removed
        }
        Value::Object(object) => {
            let keys: Vec<String> = object.keys().cloned().collect();
            let mut removed = false;
            for key in keys {
                let mut remove = false;
                if let Some(child) = object.get_mut(&key) {
                    if is_managed_marked_object(child) {
                        remove = true;
                    } else if strip_marked_objects(child) {
                        removed = true;
                        if is_empty_managed_group_shell(child) {
                            remove = true;
                        }
                    }
                }
                if remove {
                    object.remove(&key);
                    removed = true;
                }
            }
            removed
        }
        Value::Null | Value::Bool(_) | Value::Number(_) | Value::String(_) => false,
    }
}

fn is_managed_marked_object(value: &Value) -> bool {
    value
        .as_object()
        .and_then(|object| object.get(PRODUCT_MARKER_KEY))
        .is_some_and(|marker| parse_marker(marker).is_some())
}

fn is_empty_managed_group_shell(value: &Value) -> bool {
    let Some(object) = value.as_object() else {
        return false;
    };
    let Some(hooks) = object.get("hooks").and_then(Value::as_array) else {
        return false;
    };
    hooks.is_empty()
        && object
            .keys()
            .all(|key| matches!(key.as_str(), "matcher" | "hooks"))
}

fn parse_unique_config(raw: &str) -> Result<Value, HookError> {
    let mut deserializer = serde_json::Deserializer::from_str(raw);
    let UniqueValue(value) =
        UniqueValue::deserialize(&mut deserializer).map_err(|_| HookError::MalformedConfig)?;
    deserializer.end().map_err(|_| HookError::MalformedConfig)?;
    if !value.is_object() {
        return Err(HookError::MalformedConfig);
    }
    Ok(value)
}

fn serialize_config(document: &Value) -> Result<Vec<u8>, HookError> {
    let mut text =
        serde_json::to_string_pretty(document).map_err(|_| HookError::MalformedConfig)?;
    text.push('\n');
    Ok(text.into_bytes())
}

fn canonical_json(value: &Value) -> Result<String, HookError> {
    serde_json::to_string(value).map_err(|_| HookError::MalformedConfig)
}

fn same_string_set(left: &[String], right: &[String]) -> bool {
    let mut left = left.to_vec();
    let mut right = right.to_vec();
    left.sort();
    right.sort();
    left == right
}

fn valid_hook_id(raw: &str) -> bool {
    let mut bytes = raw.bytes();
    let Some(first) = bytes.next() else {
        return false;
    };
    if raw.len() > 64 || !first.is_ascii_alphanumeric() {
        return false;
    }
    bytes.all(|byte| byte.is_ascii_alphanumeric() || matches!(byte, b'.' | b'_' | b'-'))
}

fn backup_path_for(
    config_path: &RelativePath,
    before_sha256: &str,
) -> Result<RelativePath, HookError> {
    let raw_name = config_path
        .as_path()
        .file_name()
        .and_then(|name| name.to_str())
        .unwrap_or("config.json");
    let safe_name: String = raw_name
        .chars()
        .filter(|character| {
            character.is_ascii_alphanumeric() || matches!(character, '.' | '_' | '-')
        })
        .take(32)
        .collect();
    let safe_name = if safe_name.is_empty() {
        "config.json".to_string()
    } else {
        safe_name
    };
    let path_hash = sha256_hex(config_path.to_string().as_bytes());
    RelativePath::new(format!(
        "{BACKUP_ROOT}/{safe_name}-{}-{}.bak",
        &path_hash[..12],
        &before_sha256[..16]
    ))
}

fn plan_id(
    operation: &str,
    config_path: &RelativePath,
    before_sha256: Option<&str>,
    after_sha256: &str,
) -> String {
    let mut hasher = Sha256::new();
    hasher.update(b"openuu-agent-hook:plan:v1\0");
    hasher.update(operation.as_bytes());
    hasher.update([0]);
    hasher.update(config_path.to_string().as_bytes());
    hasher.update([0]);
    hasher.update(before_sha256.unwrap_or("missing").as_bytes());
    hasher.update([0]);
    hasher.update(after_sha256.as_bytes());
    format!("plan:{}", &hex::encode(hasher.finalize())[..32])
}

fn sha256_hex(bytes: &[u8]) -> String {
    hex::encode(Sha256::digest(bytes))
}

struct UniqueValue(Value);

impl<'de> Deserialize<'de> for UniqueValue {
    fn deserialize<D>(deserializer: D) -> Result<Self, D::Error>
    where
        D: Deserializer<'de>,
    {
        struct UniqueVisitor;

        impl<'de> Visitor<'de> for UniqueVisitor {
            type Value = UniqueValue;

            fn expecting(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
                formatter.write_str("a JSON value without duplicate object keys")
            }

            fn visit_bool<E>(self, value: bool) -> Result<Self::Value, E> {
                Ok(UniqueValue(Value::Bool(value)))
            }

            fn visit_i64<E>(self, value: i64) -> Result<Self::Value, E> {
                Ok(UniqueValue(Value::Number(value.into())))
            }

            fn visit_u64<E>(self, value: u64) -> Result<Self::Value, E> {
                Ok(UniqueValue(Value::Number(value.into())))
            }

            fn visit_f64<E>(self, value: f64) -> Result<Self::Value, E>
            where
                E: de::Error,
            {
                serde_json::Number::from_f64(value)
                    .map(Value::Number)
                    .map(UniqueValue)
                    .ok_or_else(|| E::custom("non-finite JSON number"))
            }

            fn visit_str<E>(self, value: &str) -> Result<Self::Value, E> {
                Ok(UniqueValue(Value::String(value.to_string())))
            }

            fn visit_string<E>(self, value: String) -> Result<Self::Value, E> {
                Ok(UniqueValue(Value::String(value)))
            }

            fn visit_none<E>(self) -> Result<Self::Value, E> {
                Ok(UniqueValue(Value::Null))
            }

            fn visit_unit<E>(self) -> Result<Self::Value, E> {
                Ok(UniqueValue(Value::Null))
            }

            fn visit_some<D>(self, deserializer: D) -> Result<Self::Value, D::Error>
            where
                D: Deserializer<'de>,
            {
                UniqueValue::deserialize(deserializer)
            }

            fn visit_seq<A>(self, mut sequence: A) -> Result<Self::Value, A::Error>
            where
                A: SeqAccess<'de>,
            {
                let mut values = Vec::new();
                while let Some(UniqueValue(value)) = sequence.next_element()? {
                    values.push(value);
                }
                Ok(UniqueValue(Value::Array(values)))
            }

            fn visit_map<A>(self, mut map: A) -> Result<Self::Value, A::Error>
            where
                A: MapAccess<'de>,
            {
                let mut values = Map::new();
                while let Some(key) = map.next_key::<String>()? {
                    if values.contains_key(&key) {
                        return Err(de::Error::custom("duplicate JSON object key"));
                    }
                    let UniqueValue(value) = map.next_value()?;
                    values.insert(key, value);
                }
                Ok(UniqueValue(Value::Object(values)))
            }
        }

        deserializer.deserialize_any(UniqueVisitor)
    }
}
