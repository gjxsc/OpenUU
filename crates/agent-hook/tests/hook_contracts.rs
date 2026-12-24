use std::collections::BTreeMap;
use std::ffi::OsString;
use std::fs;
use std::io::{Cursor, Read};
use std::path::{Path, PathBuf};
use std::sync::{Arc, Barrier};
use std::thread;
use std::time::{Duration, Instant};

use agent_hook::{
    append_spool_event, apply_install, apply_uninstall, derive_opaque_ref, encode_spool_record,
    invoke_host_event, preview_install, preview_uninstall, recover_spool, run_hook_io,
    ControlledRoot, DeliveryDiagnostic, DeliveryMode, DeliveryStatus, FallbackReason, HookError,
    HookEventName, HookInstallSpec, HookRuntimeConfig, HookSource, ObservationEvent, ObservedPhase,
    OpaqueRefKind, RecoveryIssue, WaitKind, OBSERVATION_SCHEMA_VERSION, PRODUCT_MARKER_KEY,
    SPOOL_RECORD_KIND, SPOOL_SCHEMA_VERSION,
};
use serde_json::{json, Value};
use tempfile::{tempdir, TempDir};

const COMMAND: &str = "/opt/openuu/bin/openuu-agent-hook --observe";

fn setup_root() -> (TempDir, ControlledRoot) {
    let directory = tempdir().expect("temp root");
    let root = ControlledRoot::new(directory.path()).expect("controlled root");
    (directory, root)
}

fn sample_event(observed_at_ms: u64) -> ObservationEvent {
    ObservationEvent {
        schema_version: OBSERVATION_SCHEMA_VERSION,
        source: HookSource::Codex,
        event: HookEventName::PermissionRequest,
        session_ref: derive_opaque_ref(OpaqueRefKind::Session, "fixture-codex", "session-1"),
        turn_ref: derive_opaque_ref(OpaqueRefKind::Turn, "fixture-codex", "turn-1"),
        request_ref: Some(derive_opaque_ref(
            OpaqueRefKind::Request,
            "fixture-codex",
            "request-1",
        )),
        phase: ObservedPhase::WaitingApproval,
        wait_kind: Some(WaitKind::Approval),
        observed_at_ms,
    }
}

fn sample_spec() -> HookInstallSpec {
    HookInstallSpec::new(
        "openuu-primary",
        vec![HookEventName::PermissionRequest, HookEventName::Stop],
        COMMAND,
    )
}

fn read_json(path: &Path) -> Value {
    serde_json::from_slice(&fs::read(path).expect("read json")).expect("parse json")
}

fn contains_key_recursively(value: &Value, key: &str) -> bool {
    match value {
        Value::Object(object) => {
            object.contains_key(key)
                || object
                    .values()
                    .any(|child| contains_key_recursively(child, key))
        }
        Value::Array(items) => items
            .iter()
            .any(|child| contains_key_recursively(child, key)),
        _ => false,
    }
}

fn count_markers(value: &Value) -> usize {
    match value {
        Value::Object(object) => {
            usize::from(object.contains_key(PRODUCT_MARKER_KEY))
                + object.values().map(count_markers).sum::<usize>()
        }
        Value::Array(items) => items.iter().map(count_markers).sum(),
        _ => 0,
    }
}

#[test]
fn preview_install_is_read_only_and_reports_diff_hashes_and_backup_plan() {
    let (_directory, root) = setup_root();
    let config_relative = agent_hook::RelativePath::new("config/hooks.json").expect("relative");
    let config_path = root.target_path(&config_relative);
    fs::create_dir_all(config_path.parent().expect("parent")).expect("config dir");
    let original = b"{\n  \"version\": 1,\n  \"hooks\": [\n    {\n      \"id\": \"third-party\",\n      \"handler\": {\"command\": \"/usr/local/bin/other-observer\"}\n    }\n  ]\n}\n";
    fs::write(&config_path, original).expect("write fixture");

    let preview = preview_install(&root, HookSource::Codex, &config_relative, &sample_spec())
        .expect("preview");

    assert!(preview.changed);
    assert_eq!(fs::read(&config_path).expect("read fixture"), original);
    assert_eq!(preview.before_sha256.as_deref().map(str::len), Some(64));
    assert_eq!(preview.after_sha256.len(), 64);
    assert_ne!(
        preview.before_sha256.as_deref(),
        Some(preview.after_sha256.as_str())
    );
    let backup = preview.backup_path_plan.as_ref().expect("backup plan");
    assert!(backup.starts_with(root.canonical_path()));
    assert!(!backup.exists());
    assert!(!root.canonical_path().join(".openuu-agent-hook").exists());
    assert!(preview
        .diff
        .starts_with("--- a/config/hooks.json\n+++ b/config/hooks.json\n@@ "));
    assert!(preview.diff.contains("+    {"));
    assert!(preview.diff.contains("third-party"));
    assert!(preview.diff.contains(COMMAND));
    assert!(preview.plan_id.starts_with("plan:"));
}

#[test]
fn preview_for_missing_file_creates_nothing_until_apply() {
    let (_directory, root) = setup_root();
    let config_relative = agent_hook::RelativePath::new("nested/hooks.json").expect("relative");
    let config_path = root.target_path(&config_relative);

    let preview = preview_install(&root, HookSource::Codex, &config_relative, &sample_spec())
        .expect("preview");
    assert!(preview.changed);
    assert_eq!(preview.before_sha256, None);
    assert_eq!(preview.backup_path_plan, None);
    assert!(!root.canonical_path().join("nested").exists());
    assert!(preview.diff.contains("@@ -0,0 +1,"));

    let applied = apply_install(&root, &preview).expect("apply");
    assert!(applied.wrote_file);
    assert!(!applied.already_current);
    assert_eq!(applied.backup_path, None);
    assert!(config_path.exists());
    let config = read_json(&config_path);
    assert_eq!(count_markers(&config), 2);
}

#[test]
fn apply_install_backs_up_the_full_original_and_is_idempotent() {
    let (_directory, root) = setup_root();
    let config_relative = agent_hook::RelativePath::new("hooks.json").expect("relative");
    let config_path = root.target_path(&config_relative);
    let original = br#"{
  "theme": "dark",
  "hooks": [
    {
      "id": "third-party",
      "matcher": "Bash",
      "handler": {"type": "command", "command": "/usr/local/bin/other-observer"}
    }
  ]
}
"#;
    fs::write(&config_path, original).expect("write fixture");

    let first_preview = preview_install(&root, HookSource::Codex, &config_relative, &sample_spec())
        .expect("preview");
    let first_apply = apply_install(&root, &first_preview).expect("apply");
    let backup_path = first_apply.backup_path.as_ref().expect("backup path");
    assert_eq!(fs::read(backup_path).expect("backup bytes"), original);
    assert!(first_apply.wrote_file);
    assert!(!first_apply.already_current);

    let installed_bytes = fs::read(&config_path).expect("installed config");
    let installed = serde_json::from_slice::<Value>(&installed_bytes).expect("json");
    assert_eq!(installed["theme"], "dark");
    assert_eq!(installed["hooks"][0]["id"], "third-party");
    assert_eq!(
        installed["hooks"][0]["handler"]["command"],
        "/usr/local/bin/other-observer"
    );
    assert_eq!(count_markers(&installed), 2);
    let managed = installed["hooks"]
        .as_array()
        .expect("hooks array")
        .iter()
        .find(|entry| entry.get(PRODUCT_MARKER_KEY).is_some())
        .expect("managed entry");
    assert_eq!(managed["handler"]["mode"], "observe_only");
    assert_eq!(managed["async"], true);
    assert_eq!(managed["fail_open"], true);
    assert!(!contains_key_recursively(&installed, "decision"));
    assert!(!contains_key_recursively(&installed, "reply"));

    let second_preview =
        preview_install(&root, HookSource::Codex, &config_relative, &sample_spec())
            .expect("second preview");
    assert!(!second_preview.changed);
    assert_eq!(second_preview.diff, "");
    assert_eq!(second_preview.backup_path_plan, None);
    let second_apply = apply_install(&root, &second_preview).expect("second apply");
    assert!(!second_apply.wrote_file);
    assert!(second_apply.already_current);
    assert_eq!(
        fs::read(&config_path).expect("unchanged config"),
        installed_bytes
    );

    let repeated_apply = apply_install(&root, &first_preview).expect("repeat first apply");
    assert!(!repeated_apply.wrote_file);
    assert!(repeated_apply.already_current);
    let backups: Vec<_> = fs::read_dir(root.canonical_path().join(".openuu-agent-hook/backups"))
        .expect("backups")
        .collect();
    assert_eq!(backups.len(), 1);
}

#[test]
fn install_rejects_malformed_duplicate_and_conflicting_configurations() {
    let (_directory, root) = setup_root();
    let config_relative = agent_hook::RelativePath::new("hooks.json").expect("relative");
    let config_path = root.target_path(&config_relative);
    let cases = [
        (
            b"{\"hooks\": [".as_slice(),
            "malformed",
        ),
        (
            b"{\"hooks\": [], \"hooks\": []}\n".as_slice(),
            "duplicate",
        ),
        (
            br#"{"hooks":[{"id":"foreign","__openuu_agent_monitor":{"product":"other-product","schema_version":1}}]}"#.as_slice(),
            "foreign marker",
        ),
        (
            br#"{"hooks":[{"id":"openuu-primary","handler":{"type":"command","command":"/third-party"}}]}"#.as_slice(),
            "duplicate owner id",
        ),
        (
            br#"{"hooks":[{"id":"other","handler":{"type":"command","command":"/opt/openuu/bin/openuu-agent-hook --observe"}}]}"#.as_slice(),
            "duplicate command",
        ),
    ];

    for (contents, label) in cases {
        fs::write(&config_path, contents).expect("write conflict fixture");
        let error = preview_install(&root, HookSource::Codex, &config_relative, &sample_spec())
            .expect_err(label);
        let expected = match label {
            "malformed" | "duplicate" => matches!(error, HookError::MalformedConfig),
            _ => matches!(error, HookError::ConfigConflict),
        };
        assert!(expected, "{label}: unexpected error {error:?}");
        assert_eq!(
            fs::read(&config_path).expect("unchanged conflict"),
            contents
        );
        assert!(!root.canonical_path().join(".openuu-agent-hook").exists());
    }
}

#[test]
fn apply_install_refuses_a_stale_preview_without_writing() {
    let (_directory, root) = setup_root();
    let config_relative = agent_hook::RelativePath::new("hooks.json").expect("relative");
    let config_path = root.target_path(&config_relative);
    fs::write(&config_path, "{\n  \"hooks\": []\n}\n").expect("fixture");
    let preview = preview_install(&root, HookSource::Codex, &config_relative, &sample_spec())
        .expect("preview");
    let changed_after_preview = "{\n  \"hooks\": [],\n  \"edited\": true\n}\n";
    fs::write(&config_path, changed_after_preview).expect("modify concurrently");

    let error = apply_install(&root, &preview).expect_err("stale preview");
    assert!(matches!(error, HookError::StalePreview));
    assert_eq!(
        fs::read_to_string(&config_path).expect("current config"),
        changed_after_preview
    );
    assert!(!root.canonical_path().join(".openuu-agent-hook").exists());
}

#[test]
fn event_map_install_and_uninstall_preserve_third_party_hooks_and_are_idempotent() {
    let (_directory, root) = setup_root();
    let config_relative = agent_hook::RelativePath::new("claude-settings.json").expect("relative");
    let config_path = root.target_path(&config_relative);
    let original = br#"{
  "model": "kept",
  "hooks": {
    "PermissionRequest": [
      {
        "matcher": "Bash",
        "hooks": [
          {"type": "command", "command": "/usr/local/bin/third-party-hook"}
        ]
      }
    ]
  }
}
"#;
    fs::write(&config_path, original).expect("fixture");
    let original_value = read_json(&config_path);
    let third_party_group = original_value["hooks"]["PermissionRequest"][0].clone();

    let preview = preview_install(&root, HookSource::Claude, &config_relative, &sample_spec())
        .expect("install preview");
    assert!(preview.diff.contains("claude-settings.json"));
    apply_install(&root, &preview).expect("install apply");
    let installed = read_json(&config_path);
    assert_eq!(installed["model"], "kept");
    assert_eq!(count_markers(&installed), 2);
    assert_eq!(
        installed["hooks"]["PermissionRequest"][0],
        third_party_group
    );
    assert!(!installed["hooks"]
        .get("Stop")
        .expect("stop group")
        .as_array()
        .expect("array")
        .is_empty());
    let mut installed_with_shared_group = installed.clone();
    let managed_group = installed_with_shared_group["hooks"]["PermissionRequest"]
        .as_array_mut()
        .expect("permission groups")
        .iter_mut()
        .find(|group| count_markers(group) == 1)
        .expect("managed group");
    assert_eq!(count_markers(&managed_group["hooks"][0]), 1);
    managed_group["hooks"]
        .as_array_mut()
        .expect("managed inner hooks")
        .push(json!({
            "type": "command",
            "command": "/usr/local/bin/late-third-party-hook"
        }));
    fs::write(
        &config_path,
        format!(
            "{}\n",
            serde_json::to_string_pretty(&installed_with_shared_group).expect("json")
        ),
    )
    .expect("add third-party inner hook");

    let shared_preview =
        preview_install(&root, HookSource::Claude, &config_relative, &sample_spec())
            .expect("shared-group install preview");
    assert!(!shared_preview.changed);
    assert!(
        !apply_install(&root, &shared_preview)
            .expect("shared-group no-op")
            .wrote_file
    );

    let uninstall_preview = preview_uninstall(&root, &config_relative).expect("uninstall preview");
    assert!(uninstall_preview.changed);
    assert_eq!(uninstall_preview.removed_entries, 2);
    assert!(uninstall_preview.backup_path_plan.is_some());
    let before_uninstall = fs::read(&config_path).expect("before uninstall");
    let uninstall_apply = apply_uninstall(&root, &uninstall_preview).expect("uninstall apply");
    let backup_path = uninstall_apply.backup_path.expect("uninstall backup");
    assert_eq!(
        fs::read(&backup_path).expect("uninstall backup bytes"),
        before_uninstall
    );

    let uninstalled = read_json(&config_path);
    assert_eq!(uninstalled["model"], "kept");
    assert_eq!(count_markers(&uninstalled), 0);
    assert_eq!(
        uninstalled["hooks"]["PermissionRequest"][0],
        third_party_group
    );
    let permission_hooks = uninstalled["hooks"]["PermissionRequest"]
        .as_array()
        .expect("permission groups")
        .iter()
        .flat_map(|group| {
            group["hooks"]
                .as_array()
                .into_iter()
                .flatten()
                .filter_map(|hook| hook["command"].as_str())
        })
        .collect::<Vec<_>>();
    assert!(permission_hooks.contains(&"/usr/local/bin/third-party-hook"));
    assert!(permission_hooks.contains(&"/usr/local/bin/late-third-party-hook"));
    assert!(!contains_key_recursively(&uninstalled, PRODUCT_MARKER_KEY));

    let second_preview =
        preview_uninstall(&root, &config_relative).expect("second uninstall preview");
    assert!(!second_preview.changed);
    assert_eq!(second_preview.removed_entries, 0);
    assert_eq!(second_preview.diff, "");
    let second_apply = apply_uninstall(&root, &second_preview).expect("second uninstall apply");
    assert!(!second_apply.wrote_file);
    assert!(second_apply.already_current);
}

#[test]
fn uninstall_is_safe_for_missing_unmanaged_or_damaged_configurations() {
    let (_directory, root) = setup_root();
    let config_relative = agent_hook::RelativePath::new("hooks.json").expect("relative");
    let config_path = root.target_path(&config_relative);

    let missing = preview_uninstall(&root, &config_relative).expect("missing is unchanged");
    assert!(!missing.changed);
    assert_eq!(missing.before_sha256, None);
    assert!(!config_path.exists());

    fs::write(&config_path, "{\n  \"other\": true\n}\n").expect("no hooks fixture");
    let no_hooks = preview_uninstall(&root, &config_relative).expect("no hooks unchanged");
    assert!(!no_hooks.changed);
    assert!(
        !apply_uninstall(&root, &no_hooks)
            .expect("no-op apply")
            .wrote_file
    );

    let damaged = b"{\"hooks\":[{\"id\":\"third\",\"__openuu_agent_monitor\":{\"product\":\"other\",\"schema_version\":1}}]}";
    fs::write(&config_path, damaged).expect("foreign marker fixture");
    let error = preview_uninstall(&root, &config_relative).expect_err("foreign marker");
    assert!(matches!(error, HookError::ConfigConflict));
    assert_eq!(fs::read(&config_path).expect("unchanged damaged"), damaged);

    let malformed = b"{\"hooks\": [";
    fs::write(&config_path, malformed).expect("malformed fixture");
    let error = preview_uninstall(&root, &config_relative).expect_err("malformed");
    assert!(matches!(error, HookError::MalformedConfig));
    assert_eq!(
        fs::read(&config_path).expect("unchanged malformed"),
        malformed
    );
}

#[test]
fn offline_socket_delivery_spools_without_blocking_or_writing_host_output() {
    let (_directory, root) = setup_root();
    let mut config = HookRuntimeConfig::local_socket(
        root.canonical_path(),
        agent_hook::RelativePath::new("run/missing.sock").expect("socket path"),
        agent_hook::RelativePath::new("state/outbox.jsonl").expect("spool path"),
    );
    config.timeout_ms = 35;
    let event = sample_event(1_700_000_000_001);
    let mut output = Vec::new();
    let mut input = Cursor::new(serde_json::to_vec(&event).expect("event json"));
    let started = Instant::now();
    let report = run_hook_io(&mut input, &mut output, &config);
    let wall_time = started.elapsed();

    assert_eq!(report.exit_code, 0);
    assert!(output.is_empty());
    assert!(wall_time < Duration::from_millis(500));
    assert!(matches!(
        report.status,
        DeliveryStatus::Spooled {
            ref fallback,
            duplicate: false,
            ..
        } if *fallback == Some(FallbackReason::Offline)
    ));
    assert!(report
        .diagnostics
        .contains(&DeliveryDiagnostic::SocketOffline));
    let recovered = recover_spool(
        &root,
        &agent_hook::RelativePath::new("state/outbox.jsonl").expect("spool path"),
    )
    .expect("recover");
    assert_eq!(recovered.events.len(), 1);
    assert_eq!(recovered.events[0].event, event);
}

#[test]
fn spool_append_is_idempotent_and_recovery_skips_damaged_lines_without_echoing_body() {
    let (_directory, root) = setup_root();
    let spool_relative = agent_hook::RelativePath::new("state/outbox.jsonl").expect("spool");
    let spool_path = root.target_path(&spool_relative);
    fs::create_dir_all(spool_path.parent().expect("parent")).expect("spool dir");
    let first = sample_event(1_700_000_000_010);
    let first_line = encode_spool_record(&first).expect("encode first");
    let forbidden = json!({
        "kind": SPOOL_RECORD_KIND,
        "schema_version": SPOOL_SCHEMA_VERSION,
        "dedup_key": first.dedup_key(),
        "event": serde_json::to_value(&first).expect("event value"),
        "prompt": "SECRET_SPOOL_PROMPT"
    })
    .to_string();
    let partial = "{\"kind\":\"openuu.agent_hook.observation\",\"event\":{\"session_ref\":";
    let damaged = format!(
        "{first_line}\n{{not-json SECRET_SPOOL_FRAGMENT\n{forbidden}\n{first_line}\n{partial}"
    );
    fs::write(&spool_path, damaged.as_bytes()).expect("write damaged spool");

    let recovered = recover_spool(&root, &spool_relative).expect("recover damaged spool");
    assert_eq!(recovered.events.len(), 1);
    assert_eq!(recovered.events[0].event, first);
    assert_eq!(recovered.lines_scanned, 5);
    assert_eq!(recovered.valid_lines, 2);
    assert_eq!(recovered.skipped_lines, 3);
    assert_eq!(recovered.duplicate_lines, 1);
    assert!(recovered.truncated_tail);
    assert_eq!(
        recovered
            .diagnostics
            .iter()
            .map(|diagnostic| diagnostic.issue)
            .collect::<Vec<_>>(),
        vec![
            RecoveryIssue::MalformedJson,
            RecoveryIssue::ForbiddenField,
            RecoveryIssue::TruncatedLine
        ]
    );
    let recovery_json = serde_json::to_string(&recovered).expect("recovery json");
    assert!(!recovery_json.contains("SECRET_SPOOL"));

    let duplicate = append_spool_event(&root, &spool_relative, &first).expect("duplicate append");
    assert!(!duplicate.appended);
    assert!(duplicate.duplicate);

    let second = sample_event(1_700_000_000_011);
    let appended = append_spool_event(&root, &spool_relative, &second).expect("append second");
    assert!(appended.appended);
    assert!(!appended.duplicate);
    assert_eq!(appended.line, 6);
    let recovered_after = recover_spool(&root, &spool_relative).expect("recover after append");
    assert_eq!(
        recovered_after
            .events
            .iter()
            .map(|entry| entry.event.clone())
            .collect::<Vec<_>>(),
        vec![first.clone(), second]
    );
    assert!(!recovered_after.truncated_tail);
    assert_eq!(recovered_after.duplicate_lines, 1);
    assert_eq!(recovered_after.skipped_lines, 3);
    let poisoned = fs::read_to_string(&spool_path).expect("spool text");
    assert!(poisoned.contains("SECRET_SPOOL_PROMPT"));
    let clean_report = serde_json::to_string(&recovered_after).expect("clean report");
    assert!(!clean_report.contains("SECRET_SPOOL"));
}

#[test]
fn spool_index_restart_preserves_dedup_and_line_accounting() {
    let (_directory, root) = setup_root();
    let spool_relative = agent_hook::RelativePath::new("state/outbox.jsonl").expect("spool");
    let spool_path = root.target_path(&spool_relative);
    let state_path = root.canonical_path().join("state/.outbox.jsonl.index.json");
    let marker_dir = root.canonical_path().join("state/.outbox.jsonl.dedup");
    let first = sample_event(1_700_000_000_030);
    let third = sample_event(1_700_000_000_031);

    let first_outcome = append_spool_event(&root, &spool_relative, &first).expect("append first");
    assert!(first_outcome.appended);
    assert_eq!(first_outcome.line, 1);
    assert!(state_path.is_file());
    let marker_names = fs::read_dir(&marker_dir)
        .expect("marker dir")
        .map(|entry| entry.expect("marker entry").file_name())
        .collect::<Vec<_>>();
    assert_eq!(marker_names.len(), 1);
    assert!(marker_names[0]
        .to_string_lossy()
        .ends_with(&first.dedup_key()["event:".len()..]));
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        let marker = marker_dir.join(&marker_names[0]);
        assert_eq!(
            fs::metadata(marker)
                .expect("marker metadata")
                .permissions()
                .mode()
                & 0o777,
            0o600
        );
    }

    let bytes_after_first = fs::read(&spool_path).expect("spool bytes");
    let duplicate = append_spool_event(&root, &spool_relative, &first).expect("duplicate");
    assert!(!duplicate.appended);
    assert!(duplicate.duplicate);
    assert_eq!(duplicate.line, 1);
    assert_eq!(
        fs::read(&spool_path).expect("unchanged spool"),
        bytes_after_first
    );

    fs::remove_file(&state_path).expect("drop index state");
    let duplicate_after_lost_state =
        append_spool_event(&root, &spool_relative, &first).expect("rebuild after lost state");
    assert!(!duplicate_after_lost_state.appended);
    assert!(duplicate_after_lost_state.duplicate);
    assert_eq!(duplicate_after_lost_state.line, 1);
    assert_eq!(
        fs::read(&spool_path).expect("unchanged spool"),
        bytes_after_first
    );

    fs::remove_file(&state_path).expect("drop recreated state");
    fs::remove_dir_all(&marker_dir).expect("drop marker directory");
    let duplicate_after_lost_markers =
        append_spool_event(&root, &spool_relative, &first).expect("rebuild markers");
    assert!(!duplicate_after_lost_markers.appended);
    assert!(duplicate_after_lost_markers.duplicate);
    assert_eq!(duplicate_after_lost_markers.line, 1);

    let third_outcome = append_spool_event(&root, &spool_relative, &third).expect("append third");
    assert!(third_outcome.appended);
    assert_eq!(third_outcome.line, 2);
    let recovered = recover_spool(&root, &spool_relative).expect("recover");
    assert_eq!(
        recovered
            .events
            .iter()
            .map(|entry| entry.event.clone())
            .collect::<Vec<_>>(),
        vec![first, third]
    );
}

#[test]
fn concurrent_first_spool_appends_are_serialized_without_loss() {
    let (_directory, root) = setup_root();
    let spool_relative = agent_hook::RelativePath::new("state/outbox.jsonl").expect("spool");
    let barrier = Arc::new(Barrier::new(3));
    let mut handles = Vec::new();
    for timestamp in [1_700_000_000_040, 1_700_000_000_041] {
        let root = root.clone();
        let spool_relative = spool_relative.clone();
        let barrier = Arc::clone(&barrier);
        handles.push(thread::spawn(move || {
            let event = sample_event(timestamp);
            barrier.wait();
            let outcome =
                append_spool_event(&root, &spool_relative, &event).expect("concurrent append");
            (event, outcome)
        }));
    }
    barrier.wait();
    let results = handles
        .into_iter()
        .map(|handle| handle.join().expect("append thread"))
        .collect::<Vec<_>>();
    assert!(results.iter().all(|(_, outcome)| outcome.appended));
    let mut lines = results
        .iter()
        .map(|(_, outcome)| outcome.line)
        .collect::<Vec<_>>();
    lines.sort_unstable();
    assert_eq!(lines, vec![1, 2]);

    let recovered = recover_spool(&root, &spool_relative).expect("recover");
    assert_eq!(recovered.events.len(), 2);
    assert_eq!(recovered.skipped_lines, 0);
    let expected = results
        .into_iter()
        .map(|(event, _)| event)
        .collect::<Vec<_>>();
    for event in expected {
        assert!(recovered.events.iter().any(|entry| entry.event == event));
    }
}

#[test]
fn hook_path_has_no_approval_return_fields_and_budget_counts_only_observations() {
    let (_directory, root) = setup_root();
    let disabled = HookRuntimeConfig::default();
    let mut reader = PanicReader;
    let mut output = Vec::new();
    let disabled_report = run_hook_io(&mut reader, &mut output, &disabled);
    assert_eq!(disabled_report.exit_code, 0);
    assert_eq!(disabled_report.status, DeliveryStatus::Disabled);
    assert!(output.is_empty());
    assert!(!root.canonical_path().join("state").exists());

    let config = HookRuntimeConfig {
        root: root.canonical_path().to_path_buf(),
        mode: DeliveryMode::Spool,
        socket_path: None,
        spool_path: Some(agent_hook::RelativePath::new("state/outbox.jsonl").expect("spool")),
        timeout_ms: 40,
        max_payload_bytes: 16 * 1024,
    };
    let secret = "SECRET_APPROVAL_AND_PROMPT";
    let forbidden = format!(
        "{{\"schema_version\":1,\"source\":\"codex\",\"event\":\"permission_request\",\"session_ref\":\"session:0123456789abcdef0123456789abcdef\",\"turn_ref\":\"turn:0123456789abcdef0123456789abcdef\",\"phase\":\"waiting_approval\",\"observed_at_ms\":1,\"prompt\":\"{secret}\",\"decision\":\"allow\"}}"
    );
    let mut output = Vec::new();
    let rejected = run_hook_io(
        &mut Cursor::new(forbidden.into_bytes()),
        &mut output,
        &config,
    );
    assert!(output.is_empty());
    assert_eq!(rejected.exit_code, 0);
    assert!(matches!(
        rejected.status,
        DeliveryStatus::Rejected {
            code: agent_hook::ObservationErrorCode::ForbiddenField
        }
    ));
    let rejected_json = serde_json::to_string(&rejected).expect("rejected json");
    assert!(!rejected_json.contains(secret));
    assert!(!rejected_json.contains("\"decision\""));
    assert!(!rejected_json.contains("\"answer\""));
    assert!(!rejected_json.contains("\"approved\""));
    assert!(!rejected_json.contains("\"response\""));
    let budget: Value = serde_json::to_value(rejected.budget).expect("budget");
    let mut budget_keys: Vec<_> = budget
        .as_object()
        .expect("budget object")
        .keys()
        .cloned()
        .collect();
    budget_keys.sort();
    assert_eq!(
        budget_keys,
        vec!["elapsed_ms", "max_elapsed_ms", "payload_bytes"]
    );
    assert!(!root.canonical_path().join("state/outbox.jsonl").exists());

    let event = sample_event(1_700_000_000_020);
    let event_json = serde_json::to_string(&event).expect("event json");
    let mut output = Vec::new();
    let accepted = run_hook_io(
        &mut Cursor::new(event_json.into_bytes()),
        &mut output,
        &config,
    );
    assert!(output.is_empty());
    assert_eq!(accepted.exit_code, 0);
    assert!(matches!(accepted.status, DeliveryStatus::Spooled { .. }));
    let accepted_json = serde_json::to_string(&accepted).expect("accepted json");
    for forbidden in [
        "decision", "answer", "approved", "response", "reply", "prompt",
    ] {
        assert!(!accepted_json.contains(forbidden));
        assert!(!serde_json::to_string(&event)
            .expect("event")
            .contains(forbidden));
    }
}

struct PanicReader;

impl Read for PanicReader {
    fn read(&mut self, _buffer: &mut [u8]) -> std::io::Result<usize> {
        panic!("disabled hook path must not read host input");
    }
}

#[test]
fn malformed_observation_via_invoke_is_rejected_and_failure_still_exits_zero() {
    let (_directory, root) = setup_root();
    let config = HookRuntimeConfig::spool(
        root.canonical_path(),
        agent_hook::RelativePath::new("state/outbox.jsonl").expect("spool"),
    );
    let report = invoke_host_event(
        r#"{"schema_version":1,"source":"codex","event":"stop","session_ref":"raw-session","turn_ref":"raw-turn","phase":"completed","observed_at_ms":1}"#,
        &config,
    );
    assert_eq!(report.exit_code, 0);
    assert!(matches!(
        report.status,
        DeliveryStatus::Rejected {
            code: agent_hook::ObservationErrorCode::InvalidOpaqueRef
        }
    ));
    assert!(!root.canonical_path().join("state/outbox.jsonl").exists());
}

#[test]
fn explicit_controlled_root_rejects_symlink_escape_and_bad_roots() {
    assert!(matches!(
        ControlledRoot::new(Path::new("")),
        Err(HookError::InvalidRoot(_))
    ));
    let missing = tempdir().expect("temp");
    assert!(ControlledRoot::new(missing.path().join("absent")).is_err());

    let (_directory, root) = setup_root();
    let config_relative = agent_hook::RelativePath::new("linked/hooks.json").expect("relative");
    #[cfg(unix)]
    {
        let outside = tempdir().expect("outside");
        let outside_config = outside.path().join("hooks.json");
        std::os::unix::fs::symlink(outside.path(), root.canonical_path().join("linked"))
            .expect("symlink");
        let error = preview_install(&root, HookSource::Codex, &config_relative, &sample_spec())
            .expect_err("symlink escape");
        assert!(matches!(error, HookError::SymlinkNotAllowed));
        assert!(!outside_config.exists());
    }
    assert!(agent_hook::RelativePath::new("../hooks.json").is_err());
    assert!(agent_hook::RelativePath::new("/tmp/hooks.json").is_err());
}

#[test]
fn operations_use_only_the_explicit_root_and_never_touch_fake_home() {
    let (_directory, root) = setup_root();
    let fake_home = tempdir().expect("fake home");
    let sentinel = fake_home.path().join("hooks.json");
    let sentinel_bytes = b"poisoned real-home fixture";
    fs::write(&sentinel, sentinel_bytes).expect("home sentinel");
    fs::create_dir_all(fake_home.path().join(".codex")).expect("fake .codex");
    fs::write(fake_home.path().join(".codex/config.json"), b"{}").expect("fake config");
    let before = snapshot_tree(fake_home.path());
    let _env = FakeHomeEnvironment::set(fake_home.path());

    let config_relative = agent_hook::RelativePath::new("hooks.json").expect("relative");
    let preview = preview_install(&root, HookSource::Codex, &config_relative, &sample_spec())
        .expect("preview under explicit root");
    apply_install(&root, &preview).expect("apply under explicit root");
    let uninstall = preview_uninstall(&root, &config_relative).expect("uninstall preview");
    apply_uninstall(&root, &uninstall).expect("uninstall under explicit root");

    let spool_relative = agent_hook::RelativePath::new("state/outbox.jsonl").expect("spool");
    let config = HookRuntimeConfig::spool(root.canonical_path(), spool_relative.clone());
    let event = sample_event(1_700_000_000_030);
    let report = invoke_host_event(&serde_json::to_string(&event).expect("json"), &config);
    assert!(matches!(report.status, DeliveryStatus::Spooled { .. }));
    assert_eq!(
        recover_spool(&root, &spool_relative)
            .expect("recovery")
            .events
            .len(),
        1
    );

    assert_eq!(snapshot_tree(fake_home.path()), before);
    assert_eq!(fs::read(&sentinel).expect("sentinel"), sentinel_bytes);
}

fn snapshot_tree(root: &Path) -> BTreeMap<PathBuf, Vec<u8>> {
    let mut snapshot = BTreeMap::new();
    let mut pending = vec![root.to_path_buf()];
    while let Some(path) = pending.pop() {
        let metadata = fs::symlink_metadata(&path).expect("snapshot metadata");
        if metadata.is_dir() {
            snapshot.insert(path.clone(), Vec::new());
            for entry in fs::read_dir(&path).expect("snapshot dir") {
                pending.push(entry.expect("snapshot entry").path());
            }
        } else {
            snapshot.insert(path.clone(), fs::read(&path).expect("snapshot file"));
        }
    }
    snapshot
}

struct FakeHomeEnvironment {
    saved: Vec<(&'static str, Option<OsString>)>,
}

impl FakeHomeEnvironment {
    fn set(fake_home: &Path) -> Self {
        const KEYS: [&str; 5] = [
            "HOME",
            "USERPROFILE",
            "XDG_CONFIG_HOME",
            "APPDATA",
            "LOCALAPPDATA",
        ];
        let mut saved = Vec::with_capacity(KEYS.len());
        for key in KEYS {
            saved.push((key, std::env::var_os(key)));
            unsafe {
                std::env::set_var(key, fake_home);
            }
        }
        Self { saved }
    }
}

impl Drop for FakeHomeEnvironment {
    fn drop(&mut self) {
        for (key, value) in self.saved.drain(..) {
            unsafe {
                match value {
                    Some(value) => std::env::set_var(key, value),
                    None => std::env::remove_var(key),
                }
            }
        }
    }
}
