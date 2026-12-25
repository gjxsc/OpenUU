use std::ffi::{CStr, CString};
use std::os::raw::{c_char, c_void};
use std::sync::atomic::{AtomicBool, AtomicPtr, Ordering};
use std::sync::mpsc::{self, Receiver, Sender};
use std::sync::{Arc, Condvar, Mutex};
use std::thread;
use std::time::{Duration, Instant};

use base64::Engine;
use openuu_core::ffi::{
    openuu_agent_accept_hello, openuu_agent_approve_approval_grant,
    openuu_agent_approve_coding_grant, openuu_agent_approve_grant, openuu_agent_configure_host,
    openuu_agent_connect_client, openuu_agent_decode_approval_frame_json,
    openuu_agent_decode_projection_frame_json, openuu_agent_disconnect, openuu_agent_grants_json,
    openuu_agent_pending_approval_grant_json, openuu_agent_pending_subscription_json,
    openuu_agent_reject_grant, openuu_agent_request_approval_grant,
    openuu_agent_request_subscription, openuu_agent_resolve_approval_decision_json,
    openuu_agent_revoke_grant, openuu_agent_send_approval_decision_json,
    openuu_agent_send_approval_request_json, openuu_agent_send_frame,
    openuu_agent_send_projection_snapshot_json, openuu_agent_status_json,
    openuu_agent_withdraw_approval_json, openuu_connect_client, openuu_disconnect,
    openuu_free_string, openuu_get_identity_json, openuu_runtime_create_with_dir,
    openuu_runtime_destroy, openuu_send_badge_update, openuu_start_host, openuu_stop_host,
    OpenUURuntime,
};
use openuu_core::identity::now_epoch_ms;
use openuu_core::protocol::pb;
use prost::Message;

struct ChannelCtx {
    sender: Mutex<Sender<String>>,
}

impl ChannelCtx {
    fn new() -> (Arc<Self>, Receiver<String>) {
        let (sender, receiver) = mpsc::channel();
        (
            Arc::new(Self {
                sender: Mutex::new(sender),
            }),
            receiver,
        )
    }

    fn pointer(self: &Arc<Self>) -> *mut c_void {
        Arc::as_ptr(self) as *mut c_void
    }

    fn send(&self, message: String) {
        let _ = self.sender.lock().unwrap().send(message);
    }
}

unsafe fn string_callback(ctx: *mut c_void, value: *const c_char) {
    if ctx.is_null() || value.is_null() {
        return;
    }
    let context = &*(ctx as *const ChannelCtx);
    context.send(CStr::from_ptr(value).to_string_lossy().into_owned());
}

extern "C" fn agent_frame_callback(ctx: *mut c_void, value: *const c_char) {
    unsafe { string_callback(ctx, value) };
}

extern "C" fn status_callback(ctx: *mut c_void, value: *const c_char) {
    unsafe { string_callback(ctx, value) };
}

extern "C" fn control_callback(ctx: *mut c_void, value: *const c_char) {
    unsafe { string_callback(ctx, value) };
}

fn wait_for_prefix(receiver: &Receiver<String>, prefix: &str) -> String {
    let deadline = Instant::now() + Duration::from_secs(8);
    let mut seen = Vec::new();
    loop {
        let remaining = deadline.saturating_duration_since(Instant::now());
        let message = match receiver.recv_timeout(remaining) {
            Ok(message) => message,
            Err(_) => panic!("timed out waiting for prefix {prefix}; seen={seen:?}"),
        };
        if message.starts_with(prefix) {
            return message;
        }
        seen.push(message);
    }
}

fn wait_for_frame(receiver: &Receiver<String>, expected_tag: u32) -> serde_json::Value {
    let deadline = Instant::now() + Duration::from_secs(8);
    loop {
        let remaining = deadline.saturating_duration_since(Instant::now());
        let message = receiver
            .recv_timeout(remaining)
            .unwrap_or_else(|_| panic!("timed out waiting for Agent frame tag {expected_tag}"));
        let Ok(value) = serde_json::from_str::<serde_json::Value>(&message) else {
            continue;
        };
        if value["frame_tag"].as_u64() == Some(expected_tag as u64) {
            return value;
        }
    }
}

fn frame_payload_bytes(frame: &serde_json::Value) -> Vec<u8> {
    let encoded = frame["frame_protobuf_b64"]
        .as_str()
        .expect("Agent frame payload must be base64");
    base64::engine::general_purpose::STANDARD
        .decode(encoded)
        .expect("Agent frame payload base64 must decode")
}

fn has_frame_with_tag(receiver: &Receiver<String>, tag: u32, timeout: Duration) -> bool {
    let deadline = Instant::now() + timeout;
    loop {
        let remaining = deadline.saturating_duration_since(Instant::now());
        if remaining.is_zero() {
            return false;
        }
        match receiver.recv_timeout(remaining) {
            Ok(message) => {
                if let Ok(value) = serde_json::from_str::<serde_json::Value>(&message) {
                    if value["frame_tag"].as_u64() == Some(tag as u64) {
                        return true;
                    }
                }
            }
            Err(_) => return false,
        }
    }
}

fn wait_for_control_event(receiver: &Receiver<String>, marker: &str) -> String {
    let deadline = Instant::now() + Duration::from_secs(8);
    loop {
        let remaining = deadline.saturating_duration_since(Instant::now());
        let message = receiver
            .recv_timeout(remaining)
            .unwrap_or_else(|_| panic!("timed out waiting for control event {marker}"));
        if message.contains(marker) {
            return message;
        }
    }
}

unsafe fn send_agent_frame<T: Message>(
    runtime: *mut OpenUURuntime,
    tag: u32,
    message: &T,
) -> i32 {
    let bytes = message.encode_to_vec();
    openuu_agent_send_frame(runtime, tag, bytes.as_ptr(), bytes.len())
}

unsafe fn runtime_device_id(runtime: *mut OpenUURuntime) -> String {
    let ptr = openuu_get_identity_json(runtime);
    assert!(!ptr.is_null(), "runtime identity JSON must be available");
    let json = CStr::from_ptr(ptr).to_str().unwrap().to_string();
    openuu_free_string(ptr);
    let value: serde_json::Value = serde_json::from_str(&json).unwrap();
    value["device_id"].as_str().unwrap().to_string()
}

unsafe fn agent_status(runtime: *mut OpenUURuntime) -> serde_json::Value {
    let ptr = openuu_agent_status_json(runtime);
    assert!(!ptr.is_null(), "Agent status JSON must be available");
    let json = CStr::from_ptr(ptr).to_str().unwrap().to_string();
    openuu_free_string(ptr);
    serde_json::from_str(&json).unwrap()
}

unsafe fn agent_grants(runtime: *mut OpenUURuntime) -> serde_json::Value {
    let ptr = openuu_agent_grants_json(runtime);
    assert!(!ptr.is_null(), "Agent grant list JSON must be available");
    let json = CStr::from_ptr(ptr).to_str().unwrap().to_string();
    openuu_free_string(ptr);
    serde_json::from_str(&json).unwrap()
}

unsafe fn agent_pending(runtime: *mut OpenUURuntime) -> serde_json::Value {
    let ptr = openuu_agent_pending_subscription_json(runtime);
    assert!(!ptr.is_null(), "Agent pending JSON must be available");
    let json = CStr::from_ptr(ptr).to_str().unwrap().to_string();
    openuu_free_string(ptr);
    serde_json::from_str(&json).unwrap()
}

fn decode_frame_payload<T: Message + Default>(frame: &serde_json::Value) -> T {
    let bytes = frame_payload_bytes(frame);
    T::decode(bytes.as_slice()).expect("frame payload protobuf must decode")
}

unsafe fn decode_projection_ffi(
    frame_tag: u32,
    frame_bytes: &[u8],
) -> Option<(String, serde_json::Value)> {
    let ptr = openuu_agent_decode_projection_frame_json(
        frame_tag,
        frame_bytes.as_ptr(),
        frame_bytes.len(),
    );
    if ptr.is_null() {
        return None;
    }
    let text = CStr::from_ptr(ptr).to_str().ok().map(str::to_owned);
    openuu_free_string(ptr);
    text.map(|text| {
        let value = serde_json::from_str(&text).expect("projection JSON must parse");
        (text, value)
    })
}

unsafe fn decode_approval_ffi(
    frame_tag: u32,
    frame_bytes: &[u8],
) -> Option<(String, serde_json::Value)> {
    let ptr = openuu_agent_decode_approval_frame_json(
        frame_tag,
        frame_bytes.as_ptr(),
        frame_bytes.len(),
    );
    if ptr.is_null() {
        return None;
    }
    let text = CStr::from_ptr(ptr).to_str().ok().map(str::to_owned);
    openuu_free_string(ptr);
    text.map(|text| {
        let value = serde_json::from_str(&text).expect("approval frame JSON must parse");
        (text, value)
    })
}

fn sample_snapshot(source: pb::AgentSourceKind, watermark: u64) -> pb::AgentSnapshot {
    pb::AgentSnapshot {
        stream_id: "stream-ffi".into(),
        watermark,
        earliest_replayable: 1,
        generated_at_ms: 1_700_000_000_100 + watermark,
        sources: vec![],
        records: vec![pb::AgentTaskProjection {
            task_id: format!("task-ffi-{watermark}"),
            canonical_session_id: "session-ffi".into(),
            turn_id: "turn-ffi".into(),
            source: source as i32,
            host_alias: "host".into(),
            project_alias: "project".into(),
            session_alias: "session".into(),
            phase: pb::AgentPhase::Completed as i32,
            wait_reason: pb::AgentWaitReason::AgentWaitUnspecified as i32,
            confidence: pb::AgentConfidence::Confirmed as i32,
            coverage: "synthetic".into(),
            observed_at_ms: 1_700_000_000_000,
            updated_at_ms: 1_700_000_000_100,
            last_progress_at_ms: 1_700_000_000_000,
            actionable: false,
            stale: false,
            project_label: String::new(),
            task_label: String::new(),
        }],
    }
}

unsafe fn acknowledge_hello(
    host_rt: *mut OpenUURuntime,
    host_device_id: &str,
    host_frame_rx: &Receiver<String>,
    agent_event_rx: &Receiver<String>,
) -> serde_json::Value {
    let hello = wait_for_frame(host_frame_rx, 10);
    assert_eq!(
        send_agent_frame(
            host_rt,
            11,
            &pb::AgentMonitorHelloAck {
                accepted: true,
                reason_code: String::new(),
                device_id: host_device_id.into(),
                host_generation: 1,
                supported_sources: vec![pb::AgentSourceKind::AgentSourceCodex as i32],
            },
        ),
        0
    );
    let _ = wait_for_frame(agent_event_rx, 11);
    hello
}

unsafe fn request_and_approve_grant(
    host_rt: *mut OpenUURuntime,
    agent_rt: *mut OpenUURuntime,
    observer_device_id: &str,
    expected_revision: u32,
    scopes: &[&str],
    host_frame_rx: &Receiver<String>,
    agent_event_rx: &Receiver<String>,
) -> serde_json::Value {
    let request = pb::AgentSubscriptionRequest {
        device_id: observer_device_id.into(),
        direction: pb::AgentDirection::HostToObserver as i32,
        purpose: pb::AgentPurpose::StatusProjection as i32,
        expected_revision,
        expires_at_ms: now_epoch_ms() + 60_000,
        scopes: scopes.iter().map(|scope| (*scope).to_string()).collect(),
        nonce: vec![1, 2, 3, 4],
    };
    assert_eq!(send_agent_frame(agent_rt, 12, &request), 0);
    let _ = wait_for_frame(host_frame_rx, 12);
    assert_eq!(openuu_agent_approve_grant(host_rt), 0);
    wait_for_frame(agent_event_rx, 13)
}

#[test]
fn agent_channel_ffi_is_independent_from_remote_session() {
    let unique = uuid::Uuid::new_v4().to_string();
    let root = std::env::temp_dir().join(format!("openuu-agent-channel-{unique}"));
    let host_dir = CString::new(root.join("host").to_string_lossy().as_ref()).unwrap();
    let remote_dir = CString::new(root.join("remote").to_string_lossy().as_ref()).unwrap();
    let agent_dir = CString::new(root.join("agent").to_string_lossy().as_ref()).unwrap();
    let host_name = CString::new("Agent-Host").unwrap();
    let remote_name = CString::new("Remote-Client").unwrap();
    let agent_name = CString::new("Agent-Observer").unwrap();

    let (host_frames, host_frame_rx) = ChannelCtx::new();
    let (host_statuses, host_status_rx) = ChannelCtx::new();
    let (remote_events, remote_event_rx) = ChannelCtx::new();
    let (agent_events, agent_event_rx) = ChannelCtx::new();

    unsafe {
        let host_rt = openuu_runtime_create_with_dir(host_name.as_ptr(), host_dir.as_ptr());
        let remote_rt =
            openuu_runtime_create_with_dir(remote_name.as_ptr(), remote_dir.as_ptr());
        let agent_rt = openuu_runtime_create_with_dir(agent_name.as_ptr(), agent_dir.as_ptr());
        assert!(!host_rt.is_null() && !remote_rt.is_null() && !agent_rt.is_null());
        let host_device_id = runtime_device_id(host_rt);
        let agent_device_id = runtime_device_id(agent_rt);

        assert_eq!(
            openuu_agent_configure_host(
                host_rt,
                true,
                Some(agent_frame_callback),
                host_frames.pointer(),
            ),
            0
        );
        let mut pin_buf = [0 as c_char; 16];
        let host_port = openuu_start_host(
            host_rt,
            0,
            pin_buf.as_mut_ptr(),
            pin_buf.len(),
            Some(control_callback),
            None,
            Some(status_callback),
            host_statuses.pointer(),
        );
        assert!(host_port > 0);
        let pin = CStr::from_ptr(pin_buf.as_ptr()).to_str().unwrap().to_string();

        let host_ip = CString::new("127.0.0.1").unwrap();
        let pin_c = CString::new(pin.clone()).unwrap();
        assert_eq!(
            openuu_connect_client(
                remote_rt,
                host_ip.as_ptr(),
                host_port,
                pin_c.as_ptr(),
                Some(control_callback),
                None,
                Some(status_callback),
                remote_events.pointer(),
            ),
            0
        );
        let _ = wait_for_prefix(&remote_event_rx, "connected to host:");
        let _ = wait_for_prefix(&host_status_rx, "client connected:");

        let subscription = CString::new("sub-ffi-1").unwrap();
        assert_eq!(
            openuu_agent_connect_client(
                agent_rt,
                host_ip.as_ptr(),
                host_port,
                pin_c.as_ptr(),
                subscription.as_ptr(),
                1,
                1 | 2 | 4 | 8,
                Some(agent_frame_callback),
                Some(status_callback),
                agent_events.pointer(),
            ),
            0
        );
        let _ = wait_for_prefix(&agent_event_rx, "connected to host:");

        let hello = acknowledge_hello(
            host_rt,
            &host_device_id,
            &host_frame_rx,
            &agent_event_rx,
        );
        assert_eq!(hello["subscription_id"], "sub-ffi-1");
        let before_grant = agent_status(agent_rt);
        assert_eq!(before_grant["connected"], true);
        assert_eq!(before_grant["logical_open"], true);
        assert_eq!(before_grant["authorized"], false);
        assert_eq!(before_grant["hello_ack_accepted"], true);
        assert_eq!(before_grant["pending_subscription"], false);

        let snapshot = sample_snapshot(pb::AgentSourceKind::AgentSourceCodex, 2);
        assert_eq!(send_agent_frame(host_rt, 15, &snapshot), -6);

        let _grant = request_and_approve_grant(
            host_rt,
            agent_rt,
            &agent_device_id,
            0,
            &["status.read", "codex"],
            &host_frame_rx,
            &agent_event_rx,
        );
        let authorized = agent_status(agent_rt);
        assert_eq!(authorized["authorized"], true);
        assert_eq!(authorized["grant_state"], "active");
        assert_eq!(authorized["grant_revision"], 1);
        assert_eq!(authorized["grant_id"].as_str().is_some(), true);
        let host_status = agent_status(host_rt);
        assert_eq!(host_status["authorized"], true);
        assert_eq!(host_status["pending_subscription"], false);
        assert_eq!(host_status["grant_id"], authorized["grant_id"]);

        assert_eq!(send_agent_frame(host_rt, 15, &snapshot), 0);
        let _ = wait_for_frame(&agent_event_rx, 15);

        let empty_target = CString::new("").unwrap();
        let invalid_utf8_target = CString::from_vec_with_nul(vec![0xff, 0]).unwrap();
        let probe_subscription = CString::new("sub-invalid-target").unwrap();
        assert_eq!(
            openuu_agent_connect_client(
                agent_rt,
                empty_target.as_ptr(),
                host_port,
                pin_c.as_ptr(),
                probe_subscription.as_ptr(),
                1,
                1,
                Some(agent_frame_callback),
                Some(status_callback),
                agent_events.pointer(),
            ),
            -4
        );
        assert_eq!(
            openuu_agent_connect_client(
                agent_rt,
                invalid_utf8_target.as_ptr(),
                host_port,
                pin_c.as_ptr(),
                probe_subscription.as_ptr(),
                1,
                1,
                Some(agent_frame_callback),
                Some(status_callback),
                agent_events.pointer(),
            ),
            -2
        );
        let retained_status = agent_status(agent_rt);
        assert_eq!(retained_status["connected"], true);
        assert_eq!(retained_status["logical_open"], true);
        assert_eq!(retained_status["authorized"], true);

        openuu_agent_disconnect(agent_rt);
        let bundle = CString::new("com.openuu.agent-test").unwrap();
        let badge = CString::new("1").unwrap();
        assert_eq!(openuu_send_badge_update(host_rt, bundle.as_ptr(), badge.as_ptr()), 0);
        let _ = wait_for_control_event(&remote_event_rx, "\"type\":\"badge_update\"");

        let subscription_two = CString::new("sub-ffi-2").unwrap();
        assert_eq!(
            openuu_agent_connect_client(
                agent_rt,
                host_ip.as_ptr(),
                host_port,
                pin_c.as_ptr(),
                subscription_two.as_ptr(),
                1,
                1,
                Some(agent_frame_callback),
                Some(status_callback),
                agent_events.pointer(),
            ),
            0
        );
        let _ = wait_for_prefix(&agent_event_rx, "connected to host:");
        let _ = acknowledge_hello(
            host_rt,
            &host_device_id,
            &host_frame_rx,
            &agent_event_rx,
        );
        let _ = wait_for_prefix(&host_status_rx, "Agent Monitor connected:");
        let _grant_two = request_and_approve_grant(
            host_rt,
            agent_rt,
            &agent_device_id,
            1,
            &["status.read", "codex"],
            &host_frame_rx,
            &agent_event_rx,
        );
        let renewed = agent_status(agent_rt);
        assert_eq!(renewed["authorized"], true);
        assert_eq!(renewed["grant_revision"], 2);

        openuu_disconnect(remote_rt);
        std::thread::sleep(Duration::from_millis(150));
        let snapshot_two = pb::AgentSnapshot {
            watermark: 3,
            generated_at_ms: 1_700_000_000_200,
            ..snapshot
        };
        assert_eq!(send_agent_frame(host_rt, 15, &snapshot_two), 0);
        let _ = wait_for_frame(&agent_event_rx, 15);

        let status = agent_status(agent_rt);
        assert_eq!(status["connected"], true);
        assert_eq!(status["logical_open"], true);
        assert_eq!(status["authorized"], true);
        assert_eq!(status["grant_revision"], 2);

        openuu_agent_disconnect(agent_rt);
        openuu_disconnect(remote_rt);
        openuu_stop_host(host_rt);
        openuu_runtime_destroy(agent_rt);
        openuu_runtime_destroy(remote_rt);
        openuu_runtime_destroy(host_rt);
        let _ = std::fs::remove_dir_all(&root);
    }
}

#[test]
fn coding_grant_requires_active_matching_viewer_and_preserves_pending() {
    let unique = uuid::Uuid::new_v4().to_string();
    let root = std::env::temp_dir().join(format!("openuu-agent-coding-approve-{unique}"));
    let host_dir = CString::new(root.join("host").to_string_lossy().as_ref()).unwrap();
    let observer_dir = CString::new(root.join("observer").to_string_lossy().as_ref()).unwrap();
    let other_dir = CString::new(root.join("other").to_string_lossy().as_ref()).unwrap();
    let host_name = CString::new("CodingApproval-Host").unwrap();
    let observer_name = CString::new("CodingApproval-Observer").unwrap();
    let other_name = CString::new("CodingApproval-OtherViewer").unwrap();

    let (host_frames, host_frame_rx) = ChannelCtx::new();
    let (host_statuses, host_status_rx) = ChannelCtx::new();
    let (observer_agent_events, observer_agent_event_rx) = ChannelCtx::new();
    let (observer_viewer_events, observer_viewer_event_rx) = ChannelCtx::new();
    let (other_viewer_events, _other_viewer_event_rx) = ChannelCtx::new();

    unsafe {
        let host_rt = openuu_runtime_create_with_dir(host_name.as_ptr(), host_dir.as_ptr());
        let observer_rt =
            openuu_runtime_create_with_dir(observer_name.as_ptr(), observer_dir.as_ptr());
        let other_rt = openuu_runtime_create_with_dir(other_name.as_ptr(), other_dir.as_ptr());
        assert!(!host_rt.is_null() && !observer_rt.is_null() && !other_rt.is_null());
        assert_eq!(openuu_agent_approve_coding_grant(std::ptr::null_mut()), -1);
        assert_eq!(openuu_agent_approve_coding_grant(host_rt), -3);
        assert_eq!(
            openuu_agent_configure_host(
                host_rt,
                true,
                Some(agent_frame_callback),
                host_frames.pointer(),
            ),
            0
        );
        let mut pin_buf = [0 as c_char; 16];
        let host_port = openuu_start_host(
            host_rt,
            0,
            pin_buf.as_mut_ptr(),
            pin_buf.len(),
            Some(control_callback),
            None,
            Some(status_callback),
            host_statuses.pointer(),
        );
        assert!(host_port > 0);
        let pin = CStr::from_ptr(pin_buf.as_ptr()).to_str().unwrap().to_string();
        let host_ip = CString::new("127.0.0.1").unwrap();
        let pin_c = CString::new(pin).unwrap();
        let host_device_id = runtime_device_id(host_rt);
        let observer_device_id = runtime_device_id(observer_rt);

        // 1) Coding observer connects while the Host has no active Viewer: -6, pending kept.
        let subscription_id = format!("coding-mode:{}", uuid::Uuid::new_v4());
        let subscription = CString::new(subscription_id).unwrap();
        assert_eq!(
            openuu_agent_connect_client(
                observer_rt,
                host_ip.as_ptr(),
                host_port,
                pin_c.as_ptr(),
                subscription.as_ptr(),
                1,
                1,
                Some(agent_frame_callback),
                Some(status_callback),
                observer_agent_events.pointer(),
            ),
            0
        );
        let _ = wait_for_prefix(&observer_agent_event_rx, "connected to host:");
        let _ = acknowledge_hello(
            host_rt,
            &host_device_id,
            &host_frame_rx,
            &observer_agent_event_rx,
        );
        assert_eq!(openuu_agent_request_subscription(observer_rt, 1, 60_000), 0);
        let _ = wait_for_frame(&host_frame_rx, 12);
        let pending = agent_pending(host_rt);
        assert_eq!(pending["pending"], true);
        assert_eq!(pending["subject_device_id"], observer_device_id.as_str());
        assert_eq!(pending["coding_mode"], true);
        assert_eq!(
            openuu_agent_approve_coding_grant(host_rt),
            -6,
            "no active viewer must never auto-approve Coding mode"
        );
        assert_eq!(agent_pending(host_rt)["pending"], true);
        assert_eq!(agent_status(observer_rt)["authorized"], false);

        // 2) A different device is connected as Viewer: -6, pending kept.
        assert_eq!(
            openuu_connect_client(
                other_rt,
                host_ip.as_ptr(),
                host_port,
                pin_c.as_ptr(),
                Some(control_callback),
                None,
                Some(status_callback),
                other_viewer_events.pointer(),
            ),
            0
        );
        let _ = wait_for_prefix(&host_status_rx, "client connected:");
        assert_eq!(
            openuu_agent_approve_coding_grant(host_rt),
            -6,
            "a Viewer with another device identity must not auto-approve Coding mode"
        );
        assert_eq!(agent_pending(host_rt)["pending"], true);

        // 3) Connect the same authenticated device as the Coding observer as Viewer: the Host
        //    replaces its single active Viewer slot with this inbound session, so the pending
        //    request is auto-approved via GrantEngine.
        assert_eq!(
            openuu_connect_client(
                observer_rt,
                host_ip.as_ptr(),
                host_port,
                pin_c.as_ptr(),
                Some(control_callback),
                None,
                Some(status_callback),
                observer_viewer_events.pointer(),
            ),
            0
        );
        let _ = wait_for_prefix(&observer_viewer_event_rx, "connected to host:");
        let _ = wait_for_prefix(&host_status_rx, "client connected:");
        assert_eq!(
            openuu_agent_approve_coding_grant(host_rt),
            0,
            "matching active inbound Viewer must allow Coding auto-approval"
        );
        let _ = wait_for_frame(&observer_agent_event_rx, 13);
        assert_eq!(agent_status(observer_rt)["authorized"], true);
        let host_agent_status = agent_status(host_rt);
        assert_eq!(host_agent_status["authorized"], true);
        let pending_after = agent_pending(host_rt);
        assert_eq!(pending_after["pending"], false);
        assert_eq!(pending_after["coding_mode"], false);
        let grants = agent_grants(host_rt);
        let records = grants["grants"].as_array().unwrap();
        assert_eq!(records.len(), 1);
        assert_eq!(records[0]["status"], "active");

        // 4) The original Viewer session keeps working with the Coding grant active.
        let bundle = CString::new("com.openuu.coding-approve").unwrap();
        let badge = CString::new("1").unwrap();
        assert_eq!(
            openuu_send_badge_update(host_rt, bundle.as_ptr(), badge.as_ptr()),
            0
        );
        let _ = wait_for_control_event(&observer_viewer_event_rx, "\"type\":\"badge_update\"");

        // 5) Disconnecting only the Agent observer leaves the original Viewer intact.
        openuu_agent_disconnect(observer_rt);
        let _ = wait_for_prefix(&host_status_rx, "Agent Monitor client disconnected");
        let badge_two = CString::new("2").unwrap();
        assert_eq!(
            openuu_send_badge_update(host_rt, bundle.as_ptr(), badge_two.as_ptr()),
            0
        );
        let _ = wait_for_control_event(&observer_viewer_event_rx, "\"type\":\"badge_update\"");

        openuu_disconnect(observer_rt);
        openuu_disconnect(other_rt);
        openuu_stop_host(host_rt);
        openuu_runtime_destroy(observer_rt);
        openuu_runtime_destroy(other_rt);
        openuu_runtime_destroy(host_rt);
        let _ = std::fs::remove_dir_all(&root);
    }
}

#[test]
fn coding_grant_rejects_non_coding_subscription_and_keeps_manual_approval() {
    let unique = uuid::Uuid::new_v4().to_string();
    let root = std::env::temp_dir().join(format!("openuu-agent-coding-manual-{unique}"));
    let host_dir = CString::new(root.join("host").to_string_lossy().as_ref()).unwrap();
    let observer_dir = CString::new(root.join("observer").to_string_lossy().as_ref()).unwrap();
    let host_name = CString::new("CodingManual-Host").unwrap();
    let observer_name = CString::new("CodingManual-Observer").unwrap();
    let (host_frames, host_frame_rx) = ChannelCtx::new();
    let (host_statuses, host_status_rx) = ChannelCtx::new();
    let (observer_events, observer_event_rx) = ChannelCtx::new();

    unsafe {
        let host_rt = openuu_runtime_create_with_dir(host_name.as_ptr(), host_dir.as_ptr());
        let observer_rt =
            openuu_runtime_create_with_dir(observer_name.as_ptr(), observer_dir.as_ptr());
        assert!(!host_rt.is_null() && !observer_rt.is_null());
        assert_eq!(
            openuu_agent_configure_host(
                host_rt,
                true,
                Some(agent_frame_callback),
                host_frames.pointer(),
            ),
            0
        );
        let mut pin_buf = [0 as c_char; 16];
        let host_port = openuu_start_host(
            host_rt,
            0,
            pin_buf.as_mut_ptr(),
            pin_buf.len(),
            Some(control_callback),
            None,
            Some(status_callback),
            host_statuses.pointer(),
        );
        assert!(host_port > 0);
        let pin = CStr::from_ptr(pin_buf.as_ptr()).to_str().unwrap().to_string();
        let host_ip = CString::new("127.0.0.1").unwrap();
        let pin_c = CString::new(pin).unwrap();
        let host_device_id = runtime_device_id(host_rt);
        let host_device_id_c = CString::new(host_device_id).unwrap();
        assert_eq!(
            openuu_connect_client(
                observer_rt,
                host_ip.as_ptr(),
                host_port,
                pin_c.as_ptr(),
                Some(control_callback),
                None,
                Some(status_callback),
                observer_events.pointer(),
            ),
            0
        );
        let _ = wait_for_prefix(&observer_event_rx, "connected to host:");
        let _ = wait_for_prefix(&host_status_rx, "client connected:");

        let subscription = CString::new("sub-manual-not-coding").unwrap();
        assert_eq!(
            openuu_agent_connect_client(
                observer_rt,
                host_ip.as_ptr(),
                host_port,
                pin_c.as_ptr(),
                subscription.as_ptr(),
                1,
                1,
                Some(agent_frame_callback),
                Some(status_callback),
                observer_events.pointer(),
            ),
            0
        );
        let _ = wait_for_prefix(&observer_event_rx, "connected to host:");
        let _ = acknowledge_hello(
            host_rt,
            host_device_id_c.to_str().unwrap(),
            &host_frame_rx,
            &observer_event_rx,
        );
        assert_eq!(openuu_agent_request_subscription(observer_rt, 1, 60_000), 0);
        let _ = wait_for_frame(&host_frame_rx, 12);
        let pending = agent_pending(host_rt);
        assert_eq!(pending["pending"], true);
        assert_eq!(pending["coding_mode"], false);
        assert_eq!(openuu_agent_approve_coding_grant(host_rt), -6);
        assert_eq!(agent_pending(host_rt)["pending"], true);
        assert_eq!(
            openuu_agent_approve_coding_grant(observer_rt),
            -6,
            "an Observer runtime cannot approve Host grants"
        );

        assert_eq!(openuu_agent_approve_grant(host_rt), 0);
        let _ = wait_for_frame(&observer_event_rx, 13);
        assert_eq!(agent_status(observer_rt)["authorized"], true);
        assert_eq!(agent_pending(host_rt)["pending"], false);

        openuu_disconnect(observer_rt);
        openuu_agent_disconnect(observer_rt);
        openuu_stop_host(host_rt);
        openuu_runtime_destroy(observer_rt);
        openuu_runtime_destroy(host_rt);
        let _ = std::fs::remove_dir_all(&root);
    }
}

#[test]
fn coding_grant_revoke_keeps_original_viewer_session_usable() {
    let unique = uuid::Uuid::new_v4().to_string();
    let root = std::env::temp_dir().join(format!("openuu-agent-coding-revoke-{unique}"));
    let host_dir = CString::new(root.join("host").to_string_lossy().as_ref()).unwrap();
    let client_dir = CString::new(root.join("client").to_string_lossy().as_ref()).unwrap();
    let host_name = CString::new("CodingRevoke-Host").unwrap();
    let client_name = CString::new("CodingRevoke-Client").unwrap();
    let (host_frames, host_frame_rx) = ChannelCtx::new();
    let (host_statuses, host_status_rx) = ChannelCtx::new();
    let (client_agent_events, client_agent_event_rx) = ChannelCtx::new();
    let (client_viewer_events, client_viewer_event_rx) = ChannelCtx::new();

    unsafe {
        let host_rt = openuu_runtime_create_with_dir(host_name.as_ptr(), host_dir.as_ptr());
        let client_rt = openuu_runtime_create_with_dir(client_name.as_ptr(), client_dir.as_ptr());
        assert!(!host_rt.is_null() && !client_rt.is_null());
        assert_eq!(
            openuu_agent_configure_host(
                host_rt,
                true,
                Some(agent_frame_callback),
                host_frames.pointer(),
            ),
            0
        );
        let mut pin_buf = [0 as c_char; 16];
        let host_port = openuu_start_host(
            host_rt,
            0,
            pin_buf.as_mut_ptr(),
            pin_buf.len(),
            Some(control_callback),
            None,
            Some(status_callback),
            host_statuses.pointer(),
        );
        assert!(host_port > 0);
        let pin = CStr::from_ptr(pin_buf.as_ptr()).to_str().unwrap().to_string();
        let host_ip = CString::new("127.0.0.1").unwrap();
        let pin_c = CString::new(pin).unwrap();
        let host_device_id = runtime_device_id(host_rt);

        assert_eq!(
            openuu_connect_client(
                client_rt,
                host_ip.as_ptr(),
                host_port,
                pin_c.as_ptr(),
                Some(control_callback),
                None,
                Some(status_callback),
                client_viewer_events.pointer(),
            ),
            0
        );
        let _ = wait_for_prefix(&client_viewer_event_rx, "connected to host:");
        let _ = wait_for_prefix(&host_status_rx, "client connected:");

        let subscription_id = format!("coding-mode:{}", uuid::Uuid::new_v4());
        let subscription = CString::new(subscription_id).unwrap();
        assert_eq!(
            openuu_agent_connect_client(
                client_rt,
                host_ip.as_ptr(),
                host_port,
                pin_c.as_ptr(),
                subscription.as_ptr(),
                1,
                1,
                Some(agent_frame_callback),
                Some(status_callback),
                client_agent_events.pointer(),
            ),
            0
        );
        let _ = wait_for_prefix(&client_agent_event_rx, "connected to host:");
        let _ = acknowledge_hello(
            host_rt,
            &host_device_id,
            &host_frame_rx,
            &client_agent_event_rx,
        );
        assert_eq!(openuu_agent_request_subscription(client_rt, 1, 60_000), 0);
        let _ = wait_for_frame(&host_frame_rx, 12);
        assert_eq!(agent_pending(host_rt)["coding_mode"], true);
        assert_eq!(openuu_agent_approve_coding_grant(host_rt), 0);
        let _ = wait_for_frame(&client_agent_event_rx, 13);

        let granted = agent_status(client_rt);
        assert_eq!(granted["authorized"], true);
        let grant_id = granted["grant_id"].as_str().unwrap().to_string();
        let revision = granted["grant_revision"].as_u64().unwrap() as u32;
        assert!(revision > 0);
        let grant_id_c = CString::new(grant_id).unwrap();
        let reason = CString::new("user_revoked").unwrap();
        assert_eq!(
            openuu_agent_revoke_grant(host_rt, grant_id_c.as_ptr(), revision, reason.as_ptr()),
            0
        );
        let _ = wait_for_prefix(&client_agent_event_rx, "disconnected from host");
        assert_eq!(agent_status(client_rt)["authorized"], false);
        assert_eq!(agent_grants(host_rt)["grants"][0]["status"], "revoked");

        let bundle = CString::new("com.openuu.coding-revoke").unwrap();
        let badge = CString::new("3").unwrap();
        assert_eq!(
            openuu_send_badge_update(host_rt, bundle.as_ptr(), badge.as_ptr()),
            0
        );
        let _ = wait_for_control_event(&client_viewer_event_rx, "\"type\":\"badge_update\"");

        openuu_disconnect(client_rt);
        openuu_stop_host(host_rt);
        openuu_runtime_destroy(client_rt);
        openuu_runtime_destroy(host_rt);
        let _ = std::fs::remove_dir_all(&root);
    }
}

#[test]
fn coding_grant_rejects_outbound_client_session_even_with_matching_peer_id() {
    let unique = uuid::Uuid::new_v4().to_string();
    let root = std::env::temp_dir().join(format!("openuu-agent-coding-origin-{unique}"));
    let host_dir = CString::new(root.join("host").to_string_lossy().as_ref()).unwrap();
    let other_dir = CString::new(root.join("other").to_string_lossy().as_ref()).unwrap();
    let host_name = CString::new("CodingOrigin-Host").unwrap();
    let other_name = CString::new("CodingOrigin-Other").unwrap();
    let (host_frames, host_frame_rx) = ChannelCtx::new();
    let (host_statuses, _host_status_rx) = ChannelCtx::new();
    let (host_viewer_events, host_viewer_event_rx) = ChannelCtx::new();
    let (other_host_statuses, other_host_status_rx) = ChannelCtx::new();
    let (other_agent_events, other_agent_event_rx) = ChannelCtx::new();

    unsafe {
        let host_rt = openuu_runtime_create_with_dir(host_name.as_ptr(), host_dir.as_ptr());
        let other_rt = openuu_runtime_create_with_dir(other_name.as_ptr(), other_dir.as_ptr());
        assert!(!host_rt.is_null() && !other_rt.is_null());
        assert_eq!(
            openuu_agent_configure_host(
                host_rt,
                true,
                Some(agent_frame_callback),
                host_frames.pointer(),
            ),
            0
        );
        let mut host_pin_buf = [0 as c_char; 16];
        let host_port = openuu_start_host(
            host_rt,
            0,
            host_pin_buf.as_mut_ptr(),
            host_pin_buf.len(),
            Some(control_callback),
            None,
            Some(status_callback),
            host_statuses.pointer(),
        );
        assert!(host_port > 0);
        let host_pin = CStr::from_ptr(host_pin_buf.as_ptr())
            .to_str()
            .unwrap()
            .to_string();
        let mut other_pin_buf = [0 as c_char; 16];
        let other_port = openuu_start_host(
            other_rt,
            0,
            other_pin_buf.as_mut_ptr(),
            other_pin_buf.len(),
            Some(control_callback),
            None,
            Some(status_callback),
            other_host_statuses.pointer(),
        );
        assert!(other_port > 0);
        let other_pin = CStr::from_ptr(other_pin_buf.as_ptr())
            .to_str()
            .unwrap()
            .to_string();
        let host_ip = CString::new("127.0.0.1").unwrap();
        let host_pin_c = CString::new(host_pin).unwrap();
        let other_pin_c = CString::new(other_pin).unwrap();
        let host_device_id = runtime_device_id(host_rt);

        // host_rt becomes an OUTBOUND viewer of other_rt; its active_session now has
        // peer_device_id == other_rt's device id, but origin is ClientOutbound.
        assert_eq!(
            openuu_connect_client(
                host_rt,
                host_ip.as_ptr(),
                other_port,
                other_pin_c.as_ptr(),
                Some(control_callback),
                None,
                Some(status_callback),
                host_viewer_events.pointer(),
            ),
            0
        );
        let _ = wait_for_prefix(&host_viewer_event_rx, "connected to host:");
        let _ = wait_for_prefix(&other_host_status_rx, "client connected:");

        // other_rt (whose device id equals host_rt's outbound peer id) acts as Coding observer.
        let subscription_id = format!("coding-mode:{}", uuid::Uuid::new_v4());
        let subscription = CString::new(subscription_id).unwrap();
        assert_eq!(
            openuu_agent_connect_client(
                other_rt,
                host_ip.as_ptr(),
                host_port,
                host_pin_c.as_ptr(),
                subscription.as_ptr(),
                1,
                1,
                Some(agent_frame_callback),
                Some(status_callback),
                other_agent_events.pointer(),
            ),
            0
        );
        let _ = wait_for_prefix(&other_agent_event_rx, "connected to host:");
        let _ = acknowledge_hello(
            host_rt,
            &host_device_id,
            &host_frame_rx,
            &other_agent_event_rx,
        );
        assert_eq!(openuu_agent_request_subscription(other_rt, 1, 60_000), 0);
        let _ = wait_for_frame(&host_frame_rx, 12);
        let pending = agent_pending(host_rt);
        assert_eq!(pending["pending"], true);
        assert_eq!(pending["coding_mode"], true);
        assert_eq!(
            openuu_agent_approve_coding_grant(host_rt),
            -6,
            "an outbound client session must never count as the original inbound Viewer"
        );
        assert_eq!(agent_pending(host_rt)["pending"], true);

        openuu_agent_disconnect(other_rt);
        openuu_disconnect(host_rt);
        openuu_stop_host(other_rt);
        openuu_stop_host(host_rt);
        openuu_runtime_destroy(other_rt);
        openuu_runtime_destroy(host_rt);
        let _ = std::fs::remove_dir_all(&root);
    }
}

#[test]
fn high_level_hello_and_subscription_helpers_roundtrip_and_renew() {
    let unique = uuid::Uuid::new_v4().to_string();
    let root = std::env::temp_dir().join(format!("openuu-agent-high-level-{unique}"));
    let host_dir = CString::new(root.join("host").to_string_lossy().as_ref()).unwrap();
    let agent_dir = CString::new(root.join("agent").to_string_lossy().as_ref()).unwrap();
    let host_name = CString::new("High-Level-Host").unwrap();
    let agent_name = CString::new("High-Level-Observer").unwrap();
    let (host_frames, host_frame_rx) = ChannelCtx::new();
    let (host_statuses, host_status_rx) = ChannelCtx::new();
    let (agent_events, agent_event_rx) = ChannelCtx::new();

    unsafe {
        let host_rt = openuu_runtime_create_with_dir(host_name.as_ptr(), host_dir.as_ptr());
        let agent_rt = openuu_runtime_create_with_dir(agent_name.as_ptr(), agent_dir.as_ptr());
        assert!(!host_rt.is_null() && !agent_rt.is_null());
        let host_device_id = runtime_device_id(host_rt);
        let agent_device_id = runtime_device_id(agent_rt);

        assert_eq!(
            openuu_agent_configure_host(
                host_rt,
                true,
                Some(agent_frame_callback),
                host_frames.pointer(),
            ),
            0
        );
        let mut pin_buf = [0 as c_char; 16];
        let host_port = openuu_start_host(
            host_rt,
            0,
            pin_buf.as_mut_ptr(),
            pin_buf.len(),
            Some(control_callback),
            None,
            Some(status_callback),
            host_statuses.pointer(),
        );
        assert!(host_port > 0);
        let pin = CStr::from_ptr(pin_buf.as_ptr()).to_str().unwrap().to_string();
        let host_ip = CString::new("127.0.0.1").unwrap();
        let pin_c = CString::new(pin).unwrap();
        let subscription = CString::new("sub-high-level-1").unwrap();
        assert_eq!(
            openuu_agent_connect_client(
                agent_rt,
                host_ip.as_ptr(),
                host_port,
                pin_c.as_ptr(),
                subscription.as_ptr(),
                1,
                1 | 2 | 4 | 8,
                Some(agent_frame_callback),
                Some(status_callback),
                agent_events.pointer(),
            ),
            0
        );
        let _ = wait_for_prefix(&agent_event_rx, "connected to host:");
        let _ = wait_for_prefix(&host_status_rx, "Agent Monitor connected:");

        let hello = wait_for_frame(&host_frame_rx, 10);
        assert_eq!(hello["subscription_id"], "sub-high-level-1");
        let before_ack = agent_status(host_rt);
        assert_eq!(before_ack["connected"], true);
        assert_eq!(before_ack["logical_open"], true);
        assert_eq!(before_ack["hello_received"], true);
        assert_eq!(before_ack["hello_ack_accepted"], false);
        assert_eq!(before_ack["host_agent_enabled"], true);
        assert_eq!(agent_pending(host_rt)["pending"], false);
        assert!(openuu_agent_pending_subscription_json(std::ptr::null_mut()).is_null());

        let manual_hello_ack = pb::AgentMonitorHelloAck {
            accepted: true,
            reason_code: String::new(),
            device_id: host_device_id.clone(),
            host_generation: 1,
            supported_sources: vec![pb::AgentSourceKind::AgentSourceCodex as i32],
        };
        let invalid_hello_ack = pb::AgentMonitorHelloAck {
            host_generation: 2,
            ..manual_hello_ack.clone()
        };
        assert_eq!(send_agent_frame(host_rt, 11, &invalid_hello_ack), -4);
        assert_eq!(agent_status(host_rt)["hello_ack_accepted"], false);

        // Invalid arguments must not consume the Host's one HelloAck.
        let bad_reason = CString::new("bad reason!").unwrap();
        assert_eq!(
            openuu_agent_accept_hello(host_rt, false, 15, bad_reason.as_ptr()),
            -4
        );
        let bad_utf8 = CString::from_vec_with_nul(vec![0xff, 0]).unwrap();
        assert_eq!(
            openuu_agent_accept_hello(host_rt, false, 15, bad_utf8.as_ptr()),
            -2
        );
        assert_eq!(
            openuu_agent_accept_hello(std::ptr::null_mut(), true, 15, std::ptr::null()),
            -1
        );
        assert_eq!(
            openuu_agent_accept_hello(agent_rt, true, 15, std::ptr::null()),
            -6
        );
        assert_eq!(openuu_agent_request_subscription(host_rt, 15, 60_000), -6);
        assert_eq!(openuu_agent_request_subscription(agent_rt, 15, 0), -4);
        assert_eq!(
            openuu_agent_request_subscription(agent_rt, 15, 24 * 60 * 60 * 1_000 + 1),
            -4
        );
        assert_eq!(
            openuu_agent_request_subscription(std::ptr::null_mut(), 15, 60_000),
            -1
        );

        assert_eq!(
            openuu_agent_accept_hello(host_rt, true, 1 | 2, std::ptr::null()),
            0
        );
        let ack_frame = wait_for_frame(&agent_event_rx, 11);
        let ack: pb::AgentMonitorHelloAck = decode_frame_payload(&ack_frame);
        assert!(ack.accepted);
        assert_eq!(ack.reason_code, "");
        assert_eq!(ack.device_id, host_device_id);
        assert_eq!(ack.host_generation, 1);
        assert_eq!(
            ack.supported_sources,
            vec![
                pb::AgentSourceKind::AgentSourceCodex as i32,
                pb::AgentSourceKind::AgentSourceOrca as i32,
            ]
        );
        assert_eq!(
            openuu_agent_accept_hello(host_rt, true, 1 | 2, std::ptr::null()),
            0
        );
        assert_eq!(
            openuu_agent_accept_hello(host_rt, true, 1 | 4, std::ptr::null()),
            -4
        );
        assert_eq!(
            openuu_agent_accept_hello(host_rt, false, 1 | 2, std::ptr::null()),
            -4
        );
        let matching_raw_ack = pb::AgentMonitorHelloAck {
            supported_sources: vec![
                pb::AgentSourceKind::AgentSourceCodex as i32,
                pb::AgentSourceKind::AgentSourceOrca as i32,
            ],
            ..manual_hello_ack.clone()
        };
        assert_eq!(send_agent_frame(host_rt, 11, &matching_raw_ack), 0);
        let conflicting_raw_ack = pb::AgentMonitorHelloAck {
            accepted: false,
            reason_code: "user_denied".into(),
            ..matching_raw_ack
        };
        assert_eq!(send_agent_frame(host_rt, 11, &conflicting_raw_ack), -4);
        assert!(
            agent_event_rx.recv_timeout(Duration::from_millis(150)).is_err(),
            "idempotent HelloAck calls must not emit a second frame"
        );
        let observer_after_ack = agent_status(agent_rt);
        assert_eq!(observer_after_ack["hello_ack_accepted"], true);
        assert_eq!(observer_after_ack["authorized"], false);
        assert_eq!(observer_after_ack["pending_subscription"], false);

        let now_before = now_epoch_ms();
        assert_eq!(
            openuu_agent_request_subscription(agent_rt, 1 | 4, 60_000),
            0
        );
        let request_frame = wait_for_frame(&host_frame_rx, 12);
        let request: pb::AgentSubscriptionRequest = decode_frame_payload(&request_frame);
        assert_eq!(request.device_id, agent_device_id);
        assert_eq!(request.expected_revision, 0);
        assert_eq!(
            request.scopes,
            vec![
                "claude".to_string(),
                "codex".to_string(),
                "metadata.read".to_string(),
                "status.read".to_string(),
            ]
        );
        assert!(!request.nonce.is_empty() && request.nonce.len() <= 64);
        assert!(request.expires_at_ms >= now_before + 60_000);
        assert!(openuu_agent_pending_subscription_json(std::ptr::null_mut()).is_null());

        let pending = agent_pending(host_rt);
        assert_eq!(pending["pending"], true);
        assert_eq!(pending["subject_device_id"], agent_device_id.as_str());
        assert_eq!(pending["supported_sources_mask"], 5);
        assert_eq!(
            pending["scopes"],
            serde_json::json!(["claude", "codex", "metadata.read", "status.read"])
        );
        assert_eq!(pending["expected_revision"], 0);
        assert_eq!(pending["expires_at_ms"], request.expires_at_ms);
        assert_eq!(pending["direction"], "host_to_observer");
        assert_eq!(pending["purpose"], "status_projection");
        assert!(
            pending.get("nonce").is_none(),
            "pending JSON must not reveal the subscription nonce"
        );
        assert_eq!(agent_status(host_rt)["pending_subscription"], true);

        assert_eq!(openuu_agent_approve_grant(host_rt), 0);
        let grant_frame = wait_for_frame(&agent_event_rx, 13);
        let grant: pb::AgentSubscriptionGrant = decode_frame_payload(&grant_frame);
        assert!(grant.accepted);
        assert_eq!(grant.revision, 1);
        let observer_granted = agent_status(agent_rt);
        assert_eq!(observer_granted["authorized"], true);
        assert_eq!(observer_granted["grant_state"], "active");
        assert_eq!(observer_granted["grant_revision"], 1);
        assert_eq!(observer_granted["grant_id"], grant.grant_id.as_str());
        assert_eq!(agent_pending(host_rt)["pending"], false);
        assert_eq!(agent_pending(host_rt)["expires_at_ms"], serde_json::Value::Null);
        let first_expiry = observer_granted["grant_expires_at_ms"].as_u64().unwrap();
        assert_eq!(agent_grants(host_rt)["grants"][0]["revision"], 1);

        // Renewal derives revision 1 automatically and expands the source scopes.
        assert_eq!(
            openuu_agent_request_subscription(agent_rt, 15, 3_600_000),
            0
        );
        let renewal_frame = wait_for_frame(&host_frame_rx, 12);
        let renewal: pb::AgentSubscriptionRequest = decode_frame_payload(&renewal_frame);
        assert_eq!(renewal.device_id, agent_device_id);
        assert_eq!(renewal.expected_revision, 1);
        assert_eq!(
            renewal.scopes,
            vec![
                "antigravity".to_string(),
                "claude".to_string(),
                "codex".to_string(),
                "metadata.read".to_string(),
                "orca".to_string(),
                "status.read".to_string(),
            ]
        );
        assert!(renewal.expires_at_ms > request.expires_at_ms);
        let renewed_pending = agent_pending(host_rt);
        assert_eq!(renewed_pending["pending"], true);
        assert_eq!(renewed_pending["expected_revision"], 1);
        assert_eq!(renewed_pending["supported_sources_mask"], 15);
        assert_eq!(renewed_pending["expires_at_ms"], renewal.expires_at_ms);

        assert_eq!(openuu_agent_approve_grant(host_rt), 0);
        let renewal_grant_frame = wait_for_frame(&agent_event_rx, 13);
        let renewal_grant: pb::AgentSubscriptionGrant =
            decode_frame_payload(&renewal_grant_frame);
        assert_eq!(renewal_grant.revision, 2);
        let observer_renewed = agent_status(agent_rt);
        assert_eq!(observer_renewed["authorized"], true);
        assert_eq!(observer_renewed["grant_revision"], 2);
        assert_eq!(observer_renewed["grant_id"], grant.grant_id.as_str());
        let renewed_expiry = observer_renewed["grant_expires_at_ms"].as_u64().unwrap();
        assert!(renewed_expiry > first_expiry);
        let grants = agent_grants(host_rt);
        let records = grants["grants"].as_array().unwrap();
        assert_eq!(records.len(), 1);
        assert_eq!(records[0]["revision"], 2);
        assert_eq!(records[0]["status"], "active");
        assert_eq!(
            records[0]["scopes"],
            serde_json::json!([
                "antigravity",
                "claude",
                "codex",
                "metadata.read",
                "orca",
                "status.read"
            ])
        );
        assert_eq!(agent_pending(host_rt)["pending"], false);

        let grant_id_c = CString::new(grant.grant_id.clone()).unwrap();
        let reason = CString::new("user_revoked").unwrap();
        assert_eq!(
            openuu_agent_revoke_grant(host_rt, grant_id_c.as_ptr(), 2, reason.as_ptr()),
            0
        );
        let _ = wait_for_prefix(&agent_event_rx, "disconnected from host");
        assert_eq!(agent_status(agent_rt)["connected"], false);
        assert_eq!(agent_status(host_rt)["connected"], false);
        assert_eq!(agent_pending(host_rt)["pending"], false);
        assert_eq!(agent_grants(host_rt)["grants"][0]["status"], "revoked");

        // Reconnecting after an offline-style revoke must still replay the
        // revocation when the Host accepts Hello through the high-level API.
        while host_frame_rx.try_recv().is_ok() {}
        while host_status_rx.try_recv().is_ok() {}
        let subscription_two = CString::new("sub-high-level-2").unwrap();
        assert_eq!(
            openuu_agent_connect_client(
                agent_rt,
                host_ip.as_ptr(),
                host_port,
                pin_c.as_ptr(),
                subscription_two.as_ptr(),
                1,
                1 | 2 | 4 | 8,
                Some(agent_frame_callback),
                Some(status_callback),
                agent_events.pointer(),
            ),
            0
        );
        let _ = wait_for_prefix(&agent_event_rx, "connected to host:");
        let _ = wait_for_prefix(&host_status_rx, "Agent Monitor connected:");
        let hello_two = wait_for_frame(&host_frame_rx, 10);
        assert_eq!(hello_two["subscription_id"], "sub-high-level-2");
        assert_eq!(
            openuu_agent_accept_hello(host_rt, true, 15, std::ptr::null()),
            0
        );
        let _ = wait_for_frame(&agent_event_rx, 11);
        let _ = wait_for_prefix(&agent_event_rx, "disconnected from host");
        let _ = wait_for_prefix(&host_status_rx, "Agent Monitor client disconnected");
        assert_eq!(agent_status(agent_rt)["connected"], false);
        assert_eq!(agent_status(host_rt)["connected"], false);
        assert_eq!(agent_grants(host_rt)["grants"][0]["status"], "revoked");

        openuu_agent_disconnect(agent_rt);
        openuu_stop_host(host_rt);
        openuu_runtime_destroy(agent_rt);
        openuu_runtime_destroy(host_rt);
        let _ = std::fs::remove_dir_all(&root);
    }
}

#[test]
fn revoking_inactive_grant_does_not_disrupt_other_agent_session() {
    let unique = uuid::Uuid::new_v4().to_string();
    let root = std::env::temp_dir().join(format!("openuu-agent-inactive-revoke-{unique}"));
    let host_dir = CString::new(root.join("host").to_string_lossy().as_ref()).unwrap();
    let agent_a_dir = CString::new(root.join("agent-a").to_string_lossy().as_ref()).unwrap();
    let agent_b_dir = CString::new(root.join("agent-b").to_string_lossy().as_ref()).unwrap();
    let host_name = CString::new("Inactive-Host").unwrap();
    let agent_a_name = CString::new("Inactive-A").unwrap();
    let agent_b_name = CString::new("Inactive-B").unwrap();
    let (host_frames, host_frame_rx) = ChannelCtx::new();
    let (host_statuses, host_status_rx) = ChannelCtx::new();
    let (agent_a_events, agent_a_event_rx) = ChannelCtx::new();
    let (agent_b_events, agent_b_event_rx) = ChannelCtx::new();

    unsafe {
        let host_rt = openuu_runtime_create_with_dir(host_name.as_ptr(), host_dir.as_ptr());
        let agent_a =
            openuu_runtime_create_with_dir(agent_a_name.as_ptr(), agent_a_dir.as_ptr());
        let agent_b =
            openuu_runtime_create_with_dir(agent_b_name.as_ptr(), agent_b_dir.as_ptr());
        assert!(!host_rt.is_null() && !agent_a.is_null() && !agent_b.is_null());
        let host_device_id = runtime_device_id(host_rt);
        let agent_a_id = runtime_device_id(agent_a);
        let agent_b_id = runtime_device_id(agent_b);
        assert_eq!(
            openuu_agent_configure_host(
                host_rt,
                true,
                Some(agent_frame_callback),
                host_frames.pointer(),
            ),
            0
        );
        let mut pin_buf = [0 as c_char; 16];
        let host_port = openuu_start_host(
            host_rt,
            0,
            pin_buf.as_mut_ptr(),
            pin_buf.len(),
            Some(control_callback),
            None,
            Some(status_callback),
            host_statuses.pointer(),
        );
        assert!(host_port > 0);
        let pin = CStr::from_ptr(pin_buf.as_ptr()).to_str().unwrap().to_string();
        let host_ip = CString::new("127.0.0.1").unwrap();
        let pin_c = CString::new(pin).unwrap();

        let subscription_a = CString::new("sub-inactive-a").unwrap();
        assert_eq!(
            openuu_agent_connect_client(
                agent_a,
                host_ip.as_ptr(),
                host_port,
                pin_c.as_ptr(),
                subscription_a.as_ptr(),
                1,
                1,
                Some(agent_frame_callback),
                Some(status_callback),
                agent_a_events.pointer(),
            ),
            0
        );
        let _ = wait_for_prefix(&agent_a_event_rx, "connected to host:");
        let _ = acknowledge_hello(
            host_rt,
            &host_device_id,
            &host_frame_rx,
            &agent_a_event_rx,
        );
        let _ = request_and_approve_grant(
            host_rt,
            agent_a,
            &agent_a_id,
            0,
            &["status.read"],
            &host_frame_rx,
            &agent_a_event_rx,
        );
        let grant_a = agent_status(agent_a)["grant_id"].as_str().unwrap().to_string();
        openuu_agent_disconnect(agent_a);
        let _ = wait_for_prefix(&host_status_rx, "Agent Monitor client disconnected");

        let subscription_b = CString::new("sub-inactive-b").unwrap();
        assert_eq!(
            openuu_agent_connect_client(
                agent_b,
                host_ip.as_ptr(),
                host_port,
                pin_c.as_ptr(),
                subscription_b.as_ptr(),
                1,
                1,
                Some(agent_frame_callback),
                Some(status_callback),
                agent_b_events.pointer(),
            ),
            0
        );
        let _ = wait_for_prefix(&agent_b_event_rx, "connected to host:");
        let _ = acknowledge_hello(
            host_rt,
            &host_device_id,
            &host_frame_rx,
            &agent_b_event_rx,
        );
        let _ = request_and_approve_grant(
            host_rt,
            agent_b,
            &agent_b_id,
            0,
            &["status.read"],
            &host_frame_rx,
            &agent_b_event_rx,
        );
        assert_eq!(agent_status(agent_b)["authorized"], true);

        let grant_a_c = CString::new(grant_a.clone()).unwrap();
        let reason = CString::new("user_revoked").unwrap();
        assert_eq!(
            openuu_agent_revoke_grant(host_rt, grant_a_c.as_ptr(), 1, reason.as_ptr()),
            0
        );
        assert_eq!(agent_status(host_rt)["connected"], true);
        assert_eq!(agent_status(host_rt)["authorized"], true);
        assert_eq!(agent_status(agent_b)["authorized"], true);

        let snapshot = sample_snapshot(pb::AgentSourceKind::AgentSourceCodex, 33);
        assert_eq!(send_agent_frame(host_rt, 15, &snapshot), 0);
        let _ = wait_for_frame(&agent_b_event_rx, 15);

        let grants = agent_grants(host_rt);
        let records = grants["grants"].as_array().unwrap();
        assert_eq!(records.len(), 2);
        let record_a = records
            .iter()
            .find(|record| record["grant_id"] == grant_a.as_str())
            .expect("revoked inactive grant must remain in the store");
        assert_eq!(record_a["status"], "revoked");
        assert_eq!(record_a["revision"], 2);
        assert!(
            records
                .iter()
                .any(|record| record["grant_id"] != grant_a.as_str()
                    && record["status"] == "active")
        );

        openuu_agent_disconnect(agent_b);
        openuu_stop_host(host_rt);
        openuu_runtime_destroy(agent_a);
        openuu_runtime_destroy(agent_b);
        openuu_runtime_destroy(host_rt);
        let _ = std::fs::remove_dir_all(&root);
    }
}

#[test]
fn offline_observer_revoke_reconciles_after_reconnect() {
    let unique = uuid::Uuid::new_v4().to_string();
    let root = std::env::temp_dir().join(format!("openuu-agent-offline-revoke-{unique}"));
    let host_dir = CString::new(root.join("host").to_string_lossy().as_ref()).unwrap();
    let agent_dir = CString::new(root.join("agent").to_string_lossy().as_ref()).unwrap();
    let host_name = CString::new("Offline-Revoke-Host").unwrap();
    let agent_name = CString::new("Offline-Revoke-Observer").unwrap();
    let (host_frames, host_frame_rx) = ChannelCtx::new();
    let (host_statuses, host_status_rx) = ChannelCtx::new();
    let (agent_events, agent_event_rx) = ChannelCtx::new();

    unsafe {
        let host_rt = openuu_runtime_create_with_dir(host_name.as_ptr(), host_dir.as_ptr());
        let agent_rt = openuu_runtime_create_with_dir(agent_name.as_ptr(), agent_dir.as_ptr());
        assert!(!host_rt.is_null() && !agent_rt.is_null());
        let host_device_id = runtime_device_id(host_rt);
        let agent_device_id = runtime_device_id(agent_rt);
        assert_eq!(
            openuu_agent_configure_host(
                host_rt,
                true,
                Some(agent_frame_callback),
                host_frames.pointer(),
            ),
            0
        );
        let mut pin_buf = [0 as c_char; 16];
        let host_port = openuu_start_host(
            host_rt,
            0,
            pin_buf.as_mut_ptr(),
            pin_buf.len(),
            Some(control_callback),
            None,
            Some(status_callback),
            host_statuses.pointer(),
        );
        assert!(host_port > 0);
        let pin = CStr::from_ptr(pin_buf.as_ptr()).to_str().unwrap().to_string();
        let host_ip = CString::new("127.0.0.1").unwrap();
        let pin_c = CString::new(pin).unwrap();
        let subscription_one = CString::new("sub-offline-revoke-1").unwrap();
        assert_eq!(
            openuu_agent_connect_client(
                agent_rt,
                host_ip.as_ptr(),
                host_port,
                pin_c.as_ptr(),
                subscription_one.as_ptr(),
                1,
                1,
                Some(agent_frame_callback),
                Some(status_callback),
                agent_events.pointer(),
            ),
            0
        );
        let _ = wait_for_prefix(&agent_event_rx, "connected to host:");
        let _ = acknowledge_hello(
            host_rt,
            &host_device_id,
            &host_frame_rx,
            &agent_event_rx,
        );
        let _ = request_and_approve_grant(
            host_rt,
            agent_rt,
            &agent_device_id,
            0,
            &["status.read"],
            &host_frame_rx,
            &agent_event_rx,
        );
        let grant_id = agent_status(agent_rt)["grant_id"].as_str().unwrap().to_string();

        openuu_agent_disconnect(agent_rt);
        let _ = wait_for_prefix(&host_status_rx, "Agent Monitor client disconnected");
        let grant_id_c = CString::new(grant_id.clone()).unwrap();
        let reason = CString::new("user_revoked").unwrap();
        assert_eq!(
            openuu_agent_revoke_grant(agent_rt, grant_id_c.as_ptr(), 1, reason.as_ptr()),
            0
        );
        let observer_grants = agent_grants(agent_rt);
        assert_eq!(observer_grants["grants"][0]["status"], "revoked");
        assert_eq!(observer_grants["grants"][0]["revision"], 2);
        let host_grants_before = agent_grants(host_rt);
        assert_eq!(host_grants_before["grants"][0]["status"], "active");
        assert_eq!(host_grants_before["grants"][0]["revision"], 1);

        let subscription_two = CString::new("sub-offline-revoke-2").unwrap();
        assert_eq!(
            openuu_agent_connect_client(
                agent_rt,
                host_ip.as_ptr(),
                host_port,
                pin_c.as_ptr(),
                subscription_two.as_ptr(),
                1,
                1,
                Some(agent_frame_callback),
                Some(status_callback),
                agent_events.pointer(),
            ),
            0
        );
        let _ = wait_for_prefix(&agent_event_rx, "connected to host:");
        let _ = acknowledge_hello(
            host_rt,
            &host_device_id,
            &host_frame_rx,
            &agent_event_rx,
        );
        let _ = wait_for_frame(&host_frame_rx, 14);
        let _ = wait_for_prefix(&agent_event_rx, "disconnected from host");
        let _ = wait_for_prefix(&host_status_rx, "Agent Monitor client disconnected");

        let host_grants_after = agent_grants(host_rt);
        assert_eq!(host_grants_after["grants"][0]["status"], "revoked");
        assert_eq!(host_grants_after["grants"][0]["revision"], 2);
        let observer_grants_after = agent_grants(agent_rt);
        assert_eq!(observer_grants_after["grants"][0]["status"], "revoked");
        assert_eq!(observer_grants_after["grants"][0]["revision"], 2);
        assert_eq!(agent_status(host_rt)["authorized"], false);
        assert_eq!(agent_status(agent_rt)["authorized"], false);

        openuu_stop_host(host_rt);
        openuu_agent_disconnect(agent_rt);
        openuu_runtime_destroy(agent_rt);
        openuu_runtime_destroy(host_rt);
        let _ = std::fs::remove_dir_all(&root);
    }
}

#[test]
fn configure_host_disable_disconnects_observer_and_stops_callbacks() {
    let unique = uuid::Uuid::new_v4().to_string();
    let root = std::env::temp_dir().join(format!("openuu-agent-disable-{unique}"));
    let host_dir = CString::new(root.join("host").to_string_lossy().as_ref()).unwrap();
    let agent_dir = CString::new(root.join("agent").to_string_lossy().as_ref()).unwrap();
    let host_name = CString::new("Agent-Disable-Host").unwrap();
    let agent_name = CString::new("Agent-Disable-Observer").unwrap();

    let (host_frames, host_frame_rx) = ChannelCtx::new();
    let (host_statuses, host_status_rx) = ChannelCtx::new();
    let (agent_events, agent_event_rx) = ChannelCtx::new();

    unsafe {
        let host_rt = openuu_runtime_create_with_dir(host_name.as_ptr(), host_dir.as_ptr());
        let agent_rt = openuu_runtime_create_with_dir(agent_name.as_ptr(), agent_dir.as_ptr());
        assert!(!host_rt.is_null() && !agent_rt.is_null());
        assert_eq!(
            openuu_agent_configure_host(
                host_rt,
                true,
                Some(agent_frame_callback),
                host_frames.pointer(),
            ),
            0
        );
        let mut pin_buf = [0 as c_char; 16];
        let host_port = openuu_start_host(
            host_rt,
            0,
            pin_buf.as_mut_ptr(),
            pin_buf.len(),
            Some(control_callback),
            None,
            Some(status_callback),
            host_statuses.pointer(),
        );
        assert!(host_port > 0);
        let pin = CStr::from_ptr(pin_buf.as_ptr()).to_str().unwrap().to_string();
        let host_ip = CString::new("127.0.0.1").unwrap();
        let pin_c = CString::new(pin).unwrap();
        let subscription = CString::new("sub-disable-1").unwrap();
        assert_eq!(
            openuu_agent_connect_client(
                agent_rt,
                host_ip.as_ptr(),
                host_port,
                pin_c.as_ptr(),
                subscription.as_ptr(),
                1,
                1,
                Some(agent_frame_callback),
                Some(status_callback),
                agent_events.pointer(),
            ),
            0
        );
        let _ = wait_for_prefix(&agent_event_rx, "connected to host:");
        let _ = wait_for_frame(&host_frame_rx, 10);
        let _ = wait_for_prefix(&host_status_rx, "Agent Monitor connected:");
        let connected_status = agent_status(agent_rt);
        assert_eq!(connected_status["authorized"], false);
        assert_eq!(connected_status["hello_received"], false);

        assert_eq!(
            openuu_agent_configure_host(host_rt, false, None, std::ptr::null_mut()),
            0
        );
        let _ = wait_for_prefix(&agent_event_rx, "disconnected from host");
        assert_eq!(
            send_agent_frame(
                host_rt,
                18,
                &pb::AgentHeartbeat { sent_at_ms: 1 }
            ),
            -3
        );
        let host_status_ptr = openuu_agent_status_json(host_rt);
        assert!(!host_status_ptr.is_null());
        let host_status_json = CStr::from_ptr(host_status_ptr).to_str().unwrap().to_string();
        openuu_free_string(host_status_ptr);
        let host_status: serde_json::Value = serde_json::from_str(&host_status_json).unwrap();
        assert_eq!(host_status["connected"], false);
        assert_eq!(host_status["logical_open"], false);
        assert_eq!(host_status["authorized"], false);
        assert_eq!(host_status["host_agent_enabled"], false);

        let agent_status_ptr = openuu_agent_status_json(agent_rt);
        assert!(!agent_status_ptr.is_null());
        let agent_status_json = CStr::from_ptr(agent_status_ptr).to_str().unwrap().to_string();
        openuu_free_string(agent_status_ptr);
        let agent_status: serde_json::Value = serde_json::from_str(&agent_status_json).unwrap();
        assert_eq!(agent_status["connected"], false);
        assert_eq!(agent_status["logical_open"], false);
        assert_eq!(agent_status["authorized"], false);

        let subscription_two = CString::new("sub-disable-2").unwrap();
        assert_eq!(
            openuu_agent_connect_client(
                agent_rt,
                host_ip.as_ptr(),
                host_port,
                pin_c.as_ptr(),
                subscription_two.as_ptr(),
                1,
                1,
                Some(agent_frame_callback),
                Some(status_callback),
                agent_events.pointer(),
            ),
            0
        );
        let _ = wait_for_prefix(&agent_event_rx, "connect failed:");
        std::thread::sleep(Duration::from_millis(150));
        assert!(
            host_frame_rx.try_recv().is_err(),
            "disabled host must not invoke the old frame callback"
        );
        openuu_stop_host(host_rt);
        openuu_agent_disconnect(agent_rt);
        openuu_runtime_destroy(agent_rt);
        openuu_runtime_destroy(host_rt);
        let _ = std::fs::remove_dir_all(&root);
    }
}

#[test]
fn viewer_and_agent_sessions_coexist_on_one_runtime() {
    let unique = uuid::Uuid::new_v4().to_string();
    let root = std::env::temp_dir().join(format!("openuu-agent-coexist-{unique}"));
    let host_dir = CString::new(root.join("host").to_string_lossy().as_ref()).unwrap();
    let client_dir = CString::new(root.join("client").to_string_lossy().as_ref()).unwrap();
    let host_name = CString::new("Coexist-Host").unwrap();
    let client_name = CString::new("Coexist-Client").unwrap();

    let (host_frames, host_frame_rx) = ChannelCtx::new();
    let (host_statuses, host_status_rx) = ChannelCtx::new();
    let (client_events, client_event_rx) = ChannelCtx::new();
    let (agent_events, agent_event_rx) = ChannelCtx::new();

    unsafe {
        let host_rt = openuu_runtime_create_with_dir(host_name.as_ptr(), host_dir.as_ptr());
        let client_rt = openuu_runtime_create_with_dir(client_name.as_ptr(), client_dir.as_ptr());
        assert!(!host_rt.is_null() && !client_rt.is_null());
        assert_eq!(
            openuu_agent_configure_host(
                host_rt,
                true,
                Some(agent_frame_callback),
                host_frames.pointer(),
            ),
            0
        );
        let mut pin_buf = [0 as c_char; 16];
        let host_port = openuu_start_host(
            host_rt,
            0,
            pin_buf.as_mut_ptr(),
            pin_buf.len(),
            Some(control_callback),
            None,
            Some(status_callback),
            host_statuses.pointer(),
        );
        assert!(host_port > 0);
        let pin = CStr::from_ptr(pin_buf.as_ptr()).to_str().unwrap().to_string();
        let host_ip = CString::new("127.0.0.1").unwrap();
        let pin_c = CString::new(pin).unwrap();

        assert_eq!(
            openuu_connect_client(
                client_rt,
                host_ip.as_ptr(),
                host_port,
                pin_c.as_ptr(),
                Some(control_callback),
                None,
                Some(status_callback),
                client_events.pointer(),
            ),
            0
        );
        let _ = wait_for_prefix(&client_event_rx, "connected to host:");
        let _ = wait_for_prefix(&host_status_rx, "client connected:");

        let subscription = CString::new("sub-coexist-1").unwrap();
        assert_eq!(
            openuu_agent_connect_client(
                client_rt,
                host_ip.as_ptr(),
                host_port,
                pin_c.as_ptr(),
                subscription.as_ptr(),
                1,
                1,
                Some(agent_frame_callback),
                Some(status_callback),
                agent_events.pointer(),
            ),
            0
        );
        let _ = wait_for_prefix(&agent_event_rx, "connected to host:");
        let _ = wait_for_frame(&host_frame_rx, 10);
        assert_eq!(agent_status(client_rt)["authorized"], false);

        openuu_agent_disconnect(client_rt);
        std::thread::sleep(Duration::from_millis(150));
        let bundle = CString::new("com.openuu.coexist-test").unwrap();
        let badge = CString::new("1").unwrap();
        assert_eq!(
            openuu_send_badge_update(host_rt, bundle.as_ptr(), badge.as_ptr()),
            0
        );
        let _ = wait_for_control_event(&client_event_rx, "\"type\":\"badge_update\"");

        let status_ptr = openuu_agent_status_json(client_rt);
        assert!(!status_ptr.is_null());
        let status_json = CStr::from_ptr(status_ptr).to_str().unwrap().to_string();
        openuu_free_string(status_ptr);
        let status: serde_json::Value = serde_json::from_str(&status_json).unwrap();
        assert_eq!(status["connected"], false);
        assert_eq!(status["logical_open"], false);
        assert_eq!(status["authorized"], false);

        openuu_disconnect(client_rt);
        openuu_stop_host(host_rt);
        openuu_runtime_destroy(client_rt);
        openuu_runtime_destroy(host_rt);
        let _ = std::fs::remove_dir_all(&root);
    }
}

struct ReentrantStatusCtx {
    rt: AtomicPtr<OpenUURuntime>,
    sender: Mutex<Sender<String>>,
}

extern "C" fn reentrant_status_callback(ctx: *mut c_void, value: *const c_char) {
    unsafe {
        if ctx.is_null() || value.is_null() {
            return;
        }
        let context = &*(ctx as *const ReentrantStatusCtx);
        let message = CStr::from_ptr(value).to_string_lossy().into_owned();
        let rt = context.rt.load(Ordering::SeqCst);
        if !rt.is_null()
            && (message.contains("connected to host")
                || message.contains("disconnected from host")
                || message.contains("rejected"))
        {
            let status_ptr = openuu_agent_status_json(rt);
            let status = if status_ptr.is_null() {
                "null".to_string()
            } else {
                let value = CStr::from_ptr(status_ptr).to_string_lossy().into_owned();
                openuu_free_string(status_ptr);
                value
            };
            let _ = context
                .sender
                .lock()
                .unwrap()
                .send(format!("{message} => {status}"));
        }
    }
}

#[test]
fn status_callback_can_reenter_agent_status_and_arguments_are_validated() {
    let unique = uuid::Uuid::new_v4().to_string();
    let root = std::env::temp_dir().join(format!("openuu-agent-reenter-{unique}"));
    let host_dir = CString::new(root.join("host").to_string_lossy().as_ref()).unwrap();
    let agent_dir = CString::new(root.join("agent").to_string_lossy().as_ref()).unwrap();
    let host_name = CString::new("Reenter-Host").unwrap();
    let agent_name = CString::new("Reenter-Observer").unwrap();
    let (events, _event_rx) = ChannelCtx::new();
    let (reentrant_tx, reentrant_rx) = mpsc::channel();

    unsafe {
        let host_rt = openuu_runtime_create_with_dir(host_name.as_ptr(), host_dir.as_ptr());
        let agent_rt = openuu_runtime_create_with_dir(agent_name.as_ptr(), agent_dir.as_ptr());
        assert!(!host_rt.is_null() && !agent_rt.is_null());

        assert_eq!(openuu_agent_configure_host(host_rt, true, None, std::ptr::null_mut()), 0);
        let mut pin_buf = [0 as c_char; 16];
        let host_port = openuu_start_host(
            host_rt,
            0,
            pin_buf.as_mut_ptr(),
            pin_buf.len(),
            Some(control_callback),
            None,
            Some(status_callback),
            events.pointer(),
        );
        assert!(host_port > 0);
        let pin = CStr::from_ptr(pin_buf.as_ptr()).to_str().unwrap().to_string();
        let host_ip = CString::new("127.0.0.1").unwrap();
        let pin_c = CString::new(pin).unwrap();
        let subscription = CString::new("sub-reenter-1").unwrap();
        let reentrant = Arc::new(ReentrantStatusCtx {
            rt: AtomicPtr::new(agent_rt),
            sender: Mutex::new(reentrant_tx),
        });
        assert_eq!(
            openuu_agent_connect_client(
                agent_rt,
                host_ip.as_ptr(),
                host_port,
                pin_c.as_ptr(),
                subscription.as_ptr(),
                1,
                1,
                None,
                Some(reentrant_status_callback),
                Arc::as_ptr(&reentrant) as *mut c_void,
            ),
            0
        );
        let connected_report = reentrant_rx
            .recv_timeout(Duration::from_secs(8))
            .expect("status callback re-entering status_json must not deadlock");
        assert!(connected_report.contains("connected to host"));
        assert!(connected_report.contains("\"connected\":true"));
        assert!(connected_report.contains("\"logical_open\":true"));
        assert!(connected_report.contains("\"authorized\":false"));

        assert_eq!(
            openuu_agent_configure_host(host_rt, false, None, std::ptr::null_mut()),
            0
        );
        let disconnected_report = reentrant_rx
            .recv_timeout(Duration::from_secs(8))
            .expect("disconnect status callback re-entry must not deadlock");
        assert!(disconnected_report.contains("disconnected from host"));
        assert!(disconnected_report.contains("\"connected\":false"));
        assert!(disconnected_report.contains("\"authorized\":false"));

        // Null runtime and invalid send inputs fail closed without panicking.
        assert!(openuu_agent_status_json(std::ptr::null_mut()).is_null());
        assert!(openuu_agent_grants_json(std::ptr::null_mut()).is_null());
        assert_eq!(openuu_agent_approve_grant(std::ptr::null_mut()), -1);
        assert_eq!(
            openuu_agent_reject_grant(std::ptr::null_mut(), std::ptr::null()),
            -1
        );
        assert_eq!(
            openuu_agent_revoke_grant(
                std::ptr::null_mut(),
                std::ptr::null(),
                1,
                std::ptr::null(),
            ),
            -1
        );
        assert_eq!(openuu_agent_approve_grant(host_rt), -3);
        assert_eq!(
            openuu_agent_send_frame(std::ptr::null_mut(), 10, std::ptr::null(), 0),
            -1
        );
        assert_eq!(
            openuu_agent_send_frame(
                host_rt,
                10,
                std::ptr::null(),
                0
            ),
            -3
        );
        let heartbeat = pb::AgentHeartbeat { sent_at_ms: 1 };
        let bytes = heartbeat.encode_to_vec();
        assert_eq!(
            openuu_agent_send_frame(host_rt, 10, std::ptr::null(), bytes.len()),
            -2
        );
        assert_eq!(
            openuu_agent_send_frame(
                host_rt,
                10,
                bytes.as_ptr(),
                openuu_core::agent_wire::MAX_AGENT_FRAME_LEN + 1,
            ),
            -2
        );
        assert_eq!(
            openuu_agent_send_frame(host_rt, 99, bytes.as_ptr(), bytes.len()),
            -4
        );
        openuu_agent_disconnect(std::ptr::null_mut());
        assert_eq!(
            openuu_agent_configure_host(std::ptr::null_mut(), false, None, std::ptr::null_mut()),
            -1
        );

        openuu_stop_host(host_rt);
        openuu_agent_disconnect(agent_rt);
        openuu_runtime_destroy(agent_rt);
        openuu_runtime_destroy(host_rt);
        let _ = std::fs::remove_dir_all(&root);
    }
}

#[test]
fn automatic_hello_and_rapid_frames_preserve_send_order() {
    let unique = uuid::Uuid::new_v4().to_string();
    let root = std::env::temp_dir().join(format!("openuu-agent-order-{unique}"));
    let host_dir = CString::new(root.join("host").to_string_lossy().as_ref()).unwrap();
    let agent_dir = CString::new(root.join("agent").to_string_lossy().as_ref()).unwrap();
    let host_name = CString::new("Order-Host").unwrap();
    let agent_name = CString::new("Order-Observer").unwrap();
    let (host_frames, host_frame_rx) = ChannelCtx::new();
    let (host_statuses, _host_status_rx) = ChannelCtx::new();
    let (agent_frames, agent_frame_rx) = ChannelCtx::new();

    unsafe {
        let host_rt = openuu_runtime_create_with_dir(host_name.as_ptr(), host_dir.as_ptr());
        let agent_rt = openuu_runtime_create_with_dir(agent_name.as_ptr(), agent_dir.as_ptr());
        assert!(!host_rt.is_null() && !agent_rt.is_null());
        let host_device_id = runtime_device_id(host_rt);
        let agent_device_id = runtime_device_id(agent_rt);
        assert_eq!(
            openuu_agent_configure_host(
                host_rt,
                true,
                Some(agent_frame_callback),
                host_frames.pointer(),
            ),
            0
        );
        let mut pin_buf = [0 as c_char; 16];
        let host_port = openuu_start_host(
            host_rt,
            0,
            pin_buf.as_mut_ptr(),
            pin_buf.len(),
            Some(control_callback),
            None,
            Some(status_callback),
            host_statuses.pointer(),
        );
        assert!(host_port > 0);
        let pin = CStr::from_ptr(pin_buf.as_ptr()).to_str().unwrap().to_string();
        let host_ip = CString::new("127.0.0.1").unwrap();
        let pin_c = CString::new(pin).unwrap();
        let subscription = CString::new("sub-order-1").unwrap();
        assert_eq!(
            openuu_agent_connect_client(
                agent_rt,
                host_ip.as_ptr(),
                host_port,
                pin_c.as_ptr(),
                subscription.as_ptr(),
                1,
                1,
                Some(agent_frame_callback),
                None,
                agent_frames.pointer(),
            ),
            0
        );

        let hello = acknowledge_hello(
            host_rt,
            &host_device_id,
            &host_frame_rx,
            &agent_frame_rx,
        );
        assert_eq!(hello["sequence"], 1);
        assert_eq!(hello["subscription_id"], "sub-order-1");
        let request_frame = pb::AgentSubscriptionRequest {
            device_id: agent_device_id,
            direction: pb::AgentDirection::HostToObserver as i32,
            purpose: pb::AgentPurpose::StatusProjection as i32,
            expected_revision: 0,
            expires_at_ms: now_epoch_ms() + 60_000,
            scopes: vec!["status.read".into()],
            nonce: vec![1, 2, 3, 4],
        };
        assert_eq!(send_agent_frame(agent_rt, 12, &request_frame), 0);
        let request = wait_for_frame(&host_frame_rx, 12);
        assert_eq!(request["sequence"], 2);
        assert_eq!(request["subscription_id"], "sub-order-1");
        assert_eq!(openuu_agent_approve_grant(host_rt), 0);
        let _ = wait_for_frame(&agent_frame_rx, 13);

        for index in 1..=600u64 {
            assert_eq!(
                send_agent_frame(
                    host_rt,
                    18,
                    &pb::AgentHeartbeat {
                        sent_at_ms: index,
                    },
                ),
                0
            );
        }
        let deadline = Instant::now() + Duration::from_secs(8);
        let mut sequences = Vec::new();
        while sequences.len() < 600 {
            let remaining = deadline.saturating_duration_since(Instant::now());
            let message = agent_frame_rx
                .recv_timeout(remaining)
                .expect("timed out waiting for ordered heartbeat frames");
            let Ok(value) = serde_json::from_str::<serde_json::Value>(&message) else {
                continue;
            };
            if value["frame_tag"].as_u64() == Some(18) {
                sequences.push(value["sequence"].as_u64().unwrap());
            }
        }
        assert_eq!(sequences, (3..=602).collect::<Vec<_>>());

        openuu_stop_host(host_rt);
        openuu_agent_disconnect(agent_rt);
        openuu_runtime_destroy(agent_rt);
        openuu_runtime_destroy(host_rt);
        let _ = std::fs::remove_dir_all(&root);
    }
}

#[test]
fn disconnect_during_connect_leaves_no_attached_logical_session() {
    let unique = uuid::Uuid::new_v4().to_string();
    let root = std::env::temp_dir().join(format!("openuu-agent-race-{unique}"));
    let host_dir = CString::new(root.join("host").to_string_lossy().as_ref()).unwrap();
    let agent_dir = CString::new(root.join("agent").to_string_lossy().as_ref()).unwrap();
    let host_name = CString::new("Race-Host").unwrap();
    let agent_name = CString::new("Race-Observer").unwrap();
    let (host_frames, _host_frame_rx) = ChannelCtx::new();
    let (host_statuses, _host_status_rx) = ChannelCtx::new();
    let (agent_events, _agent_event_rx) = ChannelCtx::new();

    unsafe {
        let host_rt = openuu_runtime_create_with_dir(host_name.as_ptr(), host_dir.as_ptr());
        let agent_rt = openuu_runtime_create_with_dir(agent_name.as_ptr(), agent_dir.as_ptr());
        assert!(!host_rt.is_null() && !agent_rt.is_null());
        assert_eq!(
            openuu_agent_configure_host(
                host_rt,
                true,
                Some(agent_frame_callback),
                host_frames.pointer(),
            ),
            0
        );
        let mut pin_buf = [0 as c_char; 16];
        let host_port = openuu_start_host(
            host_rt,
            0,
            pin_buf.as_mut_ptr(),
            pin_buf.len(),
            Some(control_callback),
            None,
            Some(status_callback),
            host_statuses.pointer(),
        );
        assert!(host_port > 0);
        let pin = CStr::from_ptr(pin_buf.as_ptr()).to_str().unwrap().to_string();
        let host_ip = CString::new("127.0.0.1").unwrap();
        let pin_c = CString::new(pin).unwrap();
        for index in 0..4 {
            let subscription = CString::new(format!("sub-race-{index}")).unwrap();
            assert_eq!(
                openuu_agent_connect_client(
                    agent_rt,
                    host_ip.as_ptr(),
                    host_port,
                    pin_c.as_ptr(),
                    subscription.as_ptr(),
                    1,
                    1,
                    Some(agent_frame_callback),
                    Some(status_callback),
                    agent_events.pointer(),
                ),
                0
            );
            openuu_agent_disconnect(agent_rt);
            let status_ptr = openuu_agent_status_json(agent_rt);
            assert!(!status_ptr.is_null());
            let status_json = CStr::from_ptr(status_ptr).to_str().unwrap().to_string();
            openuu_free_string(status_ptr);
            let status: serde_json::Value = serde_json::from_str(&status_json).unwrap();
            assert_eq!(
                status["connected"], false,
                "disconnect must be linearizable with an in-flight connect"
            );
            assert_eq!(status["logical_open"], false);
        }
        std::thread::sleep(Duration::from_millis(250));
        let status_ptr = openuu_agent_status_json(agent_rt);
        let status_json = CStr::from_ptr(status_ptr).to_str().unwrap().to_string();
        openuu_free_string(status_ptr);
        let status: serde_json::Value = serde_json::from_str(&status_json).unwrap();
        assert_eq!(status["connected"], false);
        assert_eq!(status["logical_open"], false);
        openuu_stop_host(host_rt);
        openuu_runtime_destroy(agent_rt);
        openuu_runtime_destroy(host_rt);
        let _ = std::fs::remove_dir_all(&root);
    }
}

struct BlockingFrameCtx {
    entered: Mutex<Sender<()>>,
    release: Mutex<Receiver<()>>,
    blocked: AtomicBool,
    finished: AtomicBool,
    statuses: Mutex<Option<Sender<String>>>,
}

extern "C" fn blocking_frame_callback(ctx: *mut c_void, value: *const c_char) {
    unsafe {
        if ctx.is_null() || value.is_null() {
            return;
        }
        let context = &*(ctx as *const BlockingFrameCtx);
        let _ = CStr::from_ptr(value);
        if !context.blocked.swap(true, Ordering::SeqCst) {
            let _ = context.entered.lock().unwrap().send(());
            let release = context.release.lock().unwrap();
            let _ = release.recv_timeout(Duration::from_secs(10));
            context.finished.store(true, Ordering::SeqCst);
        }
    }
}

extern "C" fn blocking_frame_status_callback(ctx: *mut c_void, value: *const c_char) {
    unsafe {
        if ctx.is_null() || value.is_null() {
            return;
        }
        let context = &*(ctx as *const BlockingFrameCtx);
        let message = CStr::from_ptr(value).to_string_lossy().into_owned();
        if let Some(sender) = context.statuses.lock().unwrap().as_ref() {
            let _ = sender.send(message);
        }
    }
}

#[test]
fn runtime_destroy_waits_for_in_flight_observer_frame_callback() {
    let unique = uuid::Uuid::new_v4().to_string();
    let root = std::env::temp_dir().join(format!("openuu-agent-destroy-frame-{unique}"));
    let host_dir = CString::new(root.join("host").to_string_lossy().as_ref()).unwrap();
    let agent_dir = CString::new(root.join("agent").to_string_lossy().as_ref()).unwrap();
    let host_name = CString::new("Destroy-Frame-Host").unwrap();
    let agent_name = CString::new("Destroy-Frame-Observer").unwrap();
    let (host_frames, host_frame_rx) = ChannelCtx::new();
    let (host_statuses, _host_status_rx) = ChannelCtx::new();
    let (status_tx, status_rx) = mpsc::channel();
    let (entered_tx, entered_rx) = mpsc::channel();
    let (release_tx, release_rx) = mpsc::channel();
    let frame_ctx = Arc::new(BlockingFrameCtx {
        entered: Mutex::new(entered_tx),
        release: Mutex::new(release_rx),
        blocked: AtomicBool::new(false),
        finished: AtomicBool::new(false),
        statuses: Mutex::new(Some(status_tx)),
    });
    let (destroyed_tx, destroyed_rx) = mpsc::channel();

    unsafe {
        let host_rt = openuu_runtime_create_with_dir(host_name.as_ptr(), host_dir.as_ptr());
        let agent_rt = openuu_runtime_create_with_dir(agent_name.as_ptr(), agent_dir.as_ptr());
        assert!(!host_rt.is_null() && !agent_rt.is_null());
        let host_device_id = runtime_device_id(host_rt);
        assert_eq!(
            openuu_agent_configure_host(
                host_rt,
                true,
                Some(agent_frame_callback),
                host_frames.pointer(),
            ),
            0
        );
        let mut pin_buf = [0 as c_char; 16];
        let host_port = openuu_start_host(
            host_rt,
            0,
            pin_buf.as_mut_ptr(),
            pin_buf.len(),
            Some(control_callback),
            None,
            Some(status_callback),
            host_statuses.pointer(),
        );
        assert!(host_port > 0);
        let pin = CStr::from_ptr(pin_buf.as_ptr()).to_str().unwrap().to_string();
        let host_ip = CString::new("127.0.0.1").unwrap();
        let pin_c = CString::new(pin).unwrap();
        let subscription = CString::new("sub-destroy-frame-1").unwrap();
        assert_eq!(
            openuu_agent_connect_client(
                agent_rt,
                host_ip.as_ptr(),
                host_port,
                pin_c.as_ptr(),
                subscription.as_ptr(),
                1,
                1,
                Some(blocking_frame_callback),
                Some(blocking_frame_status_callback),
                Arc::as_ptr(&frame_ctx) as *mut c_void,
            ),
            0
        );
        let _ = wait_for_prefix(&status_rx, "connected to host:");
        let hello = wait_for_frame(&host_frame_rx, 10);
        assert_eq!(hello["subscription_id"], "sub-destroy-frame-1");
        assert_eq!(
            send_agent_frame(
                host_rt,
                11,
                &pb::AgentMonitorHelloAck {
                    accepted: true,
                    reason_code: String::new(),
                    device_id: host_device_id,
                    host_generation: 1,
                    supported_sources: vec![pb::AgentSourceKind::AgentSourceCodex as i32],
                },
            ),
            0
        );
        entered_rx
            .recv_timeout(Duration::from_secs(8))
            .expect("observer frame callback should start");

        let agent_addr = agent_rt as usize;
        let destroy_thread = thread::spawn(move || {
            openuu_runtime_destroy(agent_addr as *mut OpenUURuntime);
            let _ = destroyed_tx.send(());
        });
        assert!(
            destroyed_rx
                .recv_timeout(Duration::from_millis(250))
                .is_err(),
            "runtime_destroy must wait for an in-flight observer frame callback"
        );
        assert!(!frame_ctx.finished.load(Ordering::SeqCst));
        release_tx.send(()).unwrap();
        destroy_thread.join().unwrap();
        destroyed_rx
            .recv_timeout(Duration::from_secs(2))
            .expect("runtime_destroy should return after callback completion");
        assert!(frame_ctx.finished.load(Ordering::SeqCst));

        openuu_stop_host(host_rt);
        openuu_runtime_destroy(host_rt);
        let _ = std::fs::remove_dir_all(&root);
    }
}

struct BlockingStatusCtx {
    events: Mutex<Sender<String>>,
    block_prefix: &'static str,
    blocked_once: AtomicBool,
    entered: Mutex<Sender<()>>,
    gate: Mutex<bool>,
    gate_cv: Condvar,
}

impl BlockingStatusCtx {
    fn open_gate(&self) {
        let mut open = self.gate.lock().unwrap();
        *open = true;
        self.gate_cv.notify_all();
    }
}

extern "C" fn blocking_status_callback(ctx: *mut c_void, value: *const c_char) {
    unsafe {
        if ctx.is_null() || value.is_null() {
            return;
        }
        let context = &*(ctx as *const BlockingStatusCtx);
        let message = CStr::from_ptr(value).to_string_lossy().into_owned();
        let _ = context.events.lock().unwrap().send(message.clone());
        if message.starts_with(context.block_prefix)
            && !context.blocked_once.swap(true, Ordering::SeqCst)
        {
            let _ = context.entered.lock().unwrap().send(());
            let mut open = context.gate.lock().unwrap();
            while !*open {
                open = context.gate_cv.wait(open).unwrap();
            }
        }
    }
}

#[test]
fn disconnected_status_finishes_before_reconnect_connected_status() {
    let unique = uuid::Uuid::new_v4().to_string();
    let root = std::env::temp_dir().join(format!("openuu-agent-status-order-{unique}"));
    let host_dir = CString::new(root.join("host").to_string_lossy().as_ref()).unwrap();
    let agent_dir = CString::new(root.join("agent").to_string_lossy().as_ref()).unwrap();
    let host_name = CString::new("Status-Order-Host").unwrap();
    let agent_name = CString::new("Status-Order-Observer").unwrap();
    let (host_frames, _host_frame_rx) = ChannelCtx::new();
    let (host_statuses, host_status_rx) = ChannelCtx::new();
    let (events_tx, events_rx) = mpsc::channel();
    let (entered_tx, entered_rx) = mpsc::channel();
    let status_ctx = Arc::new(BlockingStatusCtx {
        events: Mutex::new(events_tx),
        block_prefix: "disconnected from host",
        blocked_once: AtomicBool::new(false),
        entered: Mutex::new(entered_tx),
        gate: Mutex::new(false),
        gate_cv: Condvar::new(),
    });

    unsafe {
        let host_rt = openuu_runtime_create_with_dir(host_name.as_ptr(), host_dir.as_ptr());
        let agent_rt = openuu_runtime_create_with_dir(agent_name.as_ptr(), agent_dir.as_ptr());
        assert!(!host_rt.is_null() && !agent_rt.is_null());
        assert_eq!(
            openuu_agent_configure_host(
                host_rt,
                true,
                Some(agent_frame_callback),
                host_frames.pointer(),
            ),
            0
        );
        let mut pin_buf = [0 as c_char; 16];
        let host_port = openuu_start_host(
            host_rt,
            0,
            pin_buf.as_mut_ptr(),
            pin_buf.len(),
            Some(control_callback),
            None,
            Some(status_callback),
            host_statuses.pointer(),
        );
        assert!(host_port > 0);
        let pin = CStr::from_ptr(pin_buf.as_ptr()).to_str().unwrap().to_string();
        let host_ip = CString::new("127.0.0.1").unwrap();
        let pin_c = CString::new(pin.clone()).unwrap();
        let subscription_one = CString::new("sub-status-order-1").unwrap();
        let status_ctx_ptr = Arc::as_ptr(&status_ctx) as *mut c_void;
        assert_eq!(
            openuu_agent_connect_client(
                agent_rt,
                host_ip.as_ptr(),
                host_port,
                pin_c.as_ptr(),
                subscription_one.as_ptr(),
                1,
                1,
                Some(agent_frame_callback),
                Some(blocking_status_callback),
                status_ctx_ptr,
            ),
            0
        );
        let _ = wait_for_prefix(&events_rx, "connected to host:");
        let _ = wait_for_prefix(&host_status_rx, "Agent Monitor connected:");
        openuu_agent_disconnect(host_rt);
        entered_rx
            .recv_timeout(Duration::from_secs(8))
            .expect("disconnect status callback should start");
        let _ = wait_for_prefix(&events_rx, "disconnected from host");

        let agent_addr = agent_rt as usize;
        let ctx_addr = status_ctx_ptr as usize;
        let (connect_result_tx, connect_result_rx) = mpsc::channel();
        let connect_thread = thread::spawn(move || {
            let host_ip = CString::new("127.0.0.1").unwrap();
            let pin = CString::new(pin).unwrap();
            let subscription = CString::new("sub-status-order-2").unwrap();
            let rc = openuu_agent_connect_client(
                agent_addr as *mut OpenUURuntime,
                host_ip.as_ptr(),
                host_port,
                pin.as_ptr(),
                subscription.as_ptr(),
                1,
                1,
                Some(agent_frame_callback),
                Some(blocking_status_callback),
                ctx_addr as *mut c_void,
            );
            let _ = connect_result_tx.send(rc);
        });
        thread::sleep(Duration::from_millis(250));
        assert!(
            connect_result_rx.try_recv().is_err(),
            "reconnect must wait for the retiring status callback"
        );
        while let Ok(message) = events_rx.try_recv() {
            assert!(
                !message.starts_with("connected to host:"),
                "connected status must not overtake retiring disconnected status: {message}"
            );
        }
        status_ctx.open_gate();
        connect_thread.join().unwrap();
        assert_eq!(
            connect_result_rx
                .recv_timeout(Duration::from_secs(8))
                .expect("connect thread should return"),
            0
        );
        let _ = wait_for_prefix(&events_rx, "connected to host:");
        let status_ptr = openuu_agent_status_json(agent_rt);
        assert!(!status_ptr.is_null());
        let status_json = CStr::from_ptr(status_ptr).to_str().unwrap().to_string();
        openuu_free_string(status_ptr);
        let status: serde_json::Value = serde_json::from_str(&status_json).unwrap();
        assert_eq!(status["connected"], true);
        assert_eq!(status["logical_open"], true);
        assert_eq!(status["authorized"], false);

        openuu_stop_host(host_rt);
        openuu_agent_disconnect(agent_rt);
        openuu_runtime_destroy(agent_rt);
        openuu_runtime_destroy(host_rt);
        let _ = std::fs::remove_dir_all(&root);
    }
}

#[test]
fn runtime_destroy_waits_for_in_flight_observer_status_callback() {
    let unique = uuid::Uuid::new_v4().to_string();
    let root = std::env::temp_dir().join(format!("openuu-agent-destroy-status-{unique}"));
    let host_dir = CString::new(root.join("host").to_string_lossy().as_ref()).unwrap();
    let agent_dir = CString::new(root.join("agent").to_string_lossy().as_ref()).unwrap();
    let host_name = CString::new("Destroy-Status-Host").unwrap();
    let agent_name = CString::new("Destroy-Status-Observer").unwrap();
    let (host_frames, _host_frame_rx) = ChannelCtx::new();
    let (host_statuses, _host_status_rx) = ChannelCtx::new();
    let (events_tx, _events_rx) = mpsc::channel();
    let (entered_tx, entered_rx) = mpsc::channel();
    let status_ctx = Arc::new(BlockingStatusCtx {
        events: Mutex::new(events_tx),
        block_prefix: "connected to host",
        blocked_once: AtomicBool::new(false),
        entered: Mutex::new(entered_tx),
        gate: Mutex::new(false),
        gate_cv: Condvar::new(),
    });
    let (destroyed_tx, destroyed_rx) = mpsc::channel();

    unsafe {
        let host_rt = openuu_runtime_create_with_dir(host_name.as_ptr(), host_dir.as_ptr());
        let agent_rt = openuu_runtime_create_with_dir(agent_name.as_ptr(), agent_dir.as_ptr());
        assert!(!host_rt.is_null() && !agent_rt.is_null());
        assert_eq!(
            openuu_agent_configure_host(
                host_rt,
                true,
                Some(agent_frame_callback),
                host_frames.pointer(),
            ),
            0
        );
        let mut pin_buf = [0 as c_char; 16];
        let host_port = openuu_start_host(
            host_rt,
            0,
            pin_buf.as_mut_ptr(),
            pin_buf.len(),
            Some(control_callback),
            None,
            Some(status_callback),
            host_statuses.pointer(),
        );
        assert!(host_port > 0);
        let pin = CStr::from_ptr(pin_buf.as_ptr()).to_str().unwrap().to_string();
        let host_ip = CString::new("127.0.0.1").unwrap();
        let pin_c = CString::new(pin).unwrap();
        let subscription = CString::new("sub-destroy-status-1").unwrap();
        assert_eq!(
            openuu_agent_connect_client(
                agent_rt,
                host_ip.as_ptr(),
                host_port,
                pin_c.as_ptr(),
                subscription.as_ptr(),
                1,
                1,
                Some(agent_frame_callback),
                Some(blocking_status_callback),
                Arc::as_ptr(&status_ctx) as *mut c_void,
            ),
            0
        );
        entered_rx
            .recv_timeout(Duration::from_secs(8))
            .expect("connected status callback should start");

        let agent_addr = agent_rt as usize;
        let destroy_thread = thread::spawn(move || {
            openuu_runtime_destroy(agent_addr as *mut OpenUURuntime);
            let _ = destroyed_tx.send(());
        });
        assert!(
            destroyed_rx
                .recv_timeout(Duration::from_millis(250))
                .is_err(),
            "runtime_destroy must wait for an in-flight status callback"
        );
        status_ctx.open_gate();
        destroy_thread.join().unwrap();
        destroyed_rx
            .recv_timeout(Duration::from_secs(2))
            .expect("runtime_destroy should return after status callback completion");

        openuu_stop_host(host_rt);
        openuu_runtime_destroy(host_rt);
        let _ = std::fs::remove_dir_all(&root);
    }
}

#[test]
fn grant_scope_lifetime_revision_and_manual_bypasses_are_enforced() {
    let unique = uuid::Uuid::new_v4().to_string();
    let root = std::env::temp_dir().join(format!("openuu-agent-scope-{unique}"));
    let host_dir = CString::new(root.join("host").to_string_lossy().as_ref()).unwrap();
    let agent_dir = CString::new(root.join("agent").to_string_lossy().as_ref()).unwrap();
    let host_name = CString::new("Scope-Host").unwrap();
    let agent_name = CString::new("Scope-Observer").unwrap();
    let (host_frames, host_frame_rx) = ChannelCtx::new();
    let (host_statuses, _host_status_rx) = ChannelCtx::new();
    let (agent_events, agent_event_rx) = ChannelCtx::new();

    unsafe {
        let host_rt = openuu_runtime_create_with_dir(host_name.as_ptr(), host_dir.as_ptr());
        let agent_rt = openuu_runtime_create_with_dir(agent_name.as_ptr(), agent_dir.as_ptr());
        assert!(!host_rt.is_null() && !agent_rt.is_null());
        let host_device_id = runtime_device_id(host_rt);
        let agent_device_id = runtime_device_id(agent_rt);
        assert_eq!(
            openuu_agent_configure_host(
                host_rt,
                true,
                Some(agent_frame_callback),
                host_frames.pointer(),
            ),
            0
        );
        let mut pin_buf = [0 as c_char; 16];
        let host_port = openuu_start_host(
            host_rt,
            0,
            pin_buf.as_mut_ptr(),
            pin_buf.len(),
            Some(control_callback),
            None,
            Some(status_callback),
            host_statuses.pointer(),
        );
        assert!(host_port > 0);
        let pin = CStr::from_ptr(pin_buf.as_ptr()).to_str().unwrap().to_string();
        let host_ip = CString::new("127.0.0.1").unwrap();
        let pin_c = CString::new(pin).unwrap();
        let subscription = CString::new("sub-scope-1").unwrap();
        assert_eq!(
            openuu_agent_connect_client(
                agent_rt,
                host_ip.as_ptr(),
                host_port,
                pin_c.as_ptr(),
                subscription.as_ptr(),
                1,
                1,
                Some(agent_frame_callback),
                None,
                agent_events.pointer(),
            ),
            0
        );
        let _ = acknowledge_hello(
            host_rt,
            &host_device_id,
            &host_frame_rx,
            &agent_event_rx,
        );
        assert_eq!(openuu_agent_approve_grant(host_rt), -3);
        assert_eq!(agent_status(agent_rt)["authorized"], false);
        assert_eq!(agent_status(host_rt)["hello_received"], true);

        let expired = pb::AgentSubscriptionRequest {
            device_id: agent_device_id.clone(),
            direction: pb::AgentDirection::HostToObserver as i32,
            purpose: pb::AgentPurpose::StatusProjection as i32,
            expected_revision: 0,
            expires_at_ms: now_epoch_ms() + 1,
            scopes: vec!["orca".into()],
            nonce: vec![5, 6, 7, 8],
        };
        assert_eq!(send_agent_frame(agent_rt, 12, &expired), 0);
        let _ = wait_for_frame(&host_frame_rx, 12);
        thread::sleep(Duration::from_millis(10));
        assert_eq!(openuu_agent_approve_grant(host_rt), -6);

        let invalid_scope = pb::AgentSubscriptionRequest {
            expires_at_ms: now_epoch_ms() + 60_000,
            scopes: vec!["admin.write".into()],
            nonce: vec![9, 10, 11, 12],
            ..expired.clone()
        };
        assert_eq!(send_agent_frame(agent_rt, 12, &invalid_scope), 0);
        let _ = wait_for_frame(&host_frame_rx, 12);
        assert_eq!(openuu_agent_approve_grant(host_rt), -6);

        let valid = pb::AgentSubscriptionRequest {
            expires_at_ms: now_epoch_ms() + 60_000,
            scopes: vec!["orca".into()],
            nonce: vec![1, 2, 3, 4],
            ..expired.clone()
        };
        assert_eq!(send_agent_frame(agent_rt, 12, &valid), 0);
        let _ = wait_for_frame(&host_frame_rx, 12);
        assert_eq!(agent_status(host_rt)["pending_subscription"], true);

        let manual_grant = pb::AgentSubscriptionGrant {
            accepted: true,
            reason_code: String::new(),
            grant_id: "grant-manual-1".into(),
            subject_device_id: agent_device_id.clone(),
            issuer_device_id: host_device_id.clone(),
            direction: pb::AgentDirection::HostToObserver as i32,
            purpose: pb::AgentPurpose::StatusProjection as i32,
            revision: 1,
            issued_at_ms: now_epoch_ms(),
            expires_at_ms: now_epoch_ms() + 60_000,
            scopes: vec!["orca".into()],
        };
        assert_eq!(send_agent_frame(host_rt, 13, &manual_grant), -6);
        assert_eq!(
            send_agent_frame(
                host_rt,
                14,
                &pb::AgentSubscriptionRevoke {
                    grant_id: "grant-manual-1".into(),
                    revision: 2,
                    reason_code: "user_revoked".into(),
                },
            ),
            -6
        );
        assert_eq!(openuu_agent_approve_grant(host_rt), 0);
        let _ = wait_for_frame(&agent_event_rx, 13);
        let granted = agent_status(agent_rt);
        assert_eq!(granted["authorized"], true);
        assert_eq!(granted["grant_revision"], 1);
        let grants = agent_grants(host_rt);
        assert_eq!(grants["grants"][0]["status"], "active");
        assert_eq!(grants["grants"][0]["scopes"], serde_json::json!(["orca"]));

        let stale_revision = pb::AgentSubscriptionRequest {
            expected_revision: 0,
            ..valid
        };
        assert_eq!(send_agent_frame(agent_rt, 12, &stale_revision), 0);
        let _ = wait_for_frame(&host_frame_rx, 12);
        assert_eq!(openuu_agent_approve_grant(host_rt), -6);

        let codex_snapshot = sample_snapshot(pb::AgentSourceKind::AgentSourceCodex, 10);
        assert_eq!(send_agent_frame(host_rt, 15, &codex_snapshot), -6);
        assert!(
            agent_event_rx.recv_timeout(Duration::from_millis(250)).is_err(),
            "unauthorized source scope must not emit an Agent frame"
        );
        let orca_snapshot = sample_snapshot(pb::AgentSourceKind::AgentSourceOrca, 11);
        assert_eq!(send_agent_frame(host_rt, 15, &orca_snapshot), 0);
        let _ = wait_for_frame(&agent_event_rx, 15);

        openuu_stop_host(host_rt);
        openuu_agent_disconnect(agent_rt);
        openuu_runtime_destroy(agent_rt);
        openuu_runtime_destroy(host_rt);
        let _ = std::fs::remove_dir_all(&root);
    }
}

#[test]
fn rejected_grant_keeps_observer_unauthorized_and_allows_new_request() {
    let unique = uuid::Uuid::new_v4().to_string();
    let root = std::env::temp_dir().join(format!("openuu-agent-reject-{unique}"));
    let host_dir = CString::new(root.join("host").to_string_lossy().as_ref()).unwrap();
    let agent_dir = CString::new(root.join("agent").to_string_lossy().as_ref()).unwrap();
    let host_name = CString::new("Reject-Host").unwrap();
    let agent_name = CString::new("Reject-Observer").unwrap();
    let (host_frames, host_frame_rx) = ChannelCtx::new();
    let (host_statuses, _host_status_rx) = ChannelCtx::new();
    let (agent_events, agent_event_rx) = ChannelCtx::new();

    unsafe {
        let host_rt = openuu_runtime_create_with_dir(host_name.as_ptr(), host_dir.as_ptr());
        let agent_rt = openuu_runtime_create_with_dir(agent_name.as_ptr(), agent_dir.as_ptr());
        assert!(!host_rt.is_null() && !agent_rt.is_null());
        let host_device_id = runtime_device_id(host_rt);
        let agent_device_id = runtime_device_id(agent_rt);
        assert_eq!(
            openuu_agent_configure_host(
                host_rt,
                true,
                Some(agent_frame_callback),
                host_frames.pointer(),
            ),
            0
        );
        let mut pin_buf = [0 as c_char; 16];
        let host_port = openuu_start_host(
            host_rt,
            0,
            pin_buf.as_mut_ptr(),
            pin_buf.len(),
            Some(control_callback),
            None,
            Some(status_callback),
            host_statuses.pointer(),
        );
        assert!(host_port > 0);
        let pin = CStr::from_ptr(pin_buf.as_ptr()).to_str().unwrap().to_string();
        let host_ip = CString::new("127.0.0.1").unwrap();
        let pin_c = CString::new(pin).unwrap();
        let subscription = CString::new("sub-reject-1").unwrap();
        assert_eq!(
            openuu_agent_connect_client(
                agent_rt,
                host_ip.as_ptr(),
                host_port,
                pin_c.as_ptr(),
                subscription.as_ptr(),
                1,
                1,
                Some(agent_frame_callback),
                None,
                agent_events.pointer(),
            ),
            0
        );
        let _ = acknowledge_hello(
            host_rt,
            &host_device_id,
            &host_frame_rx,
            &agent_event_rx,
        );

        let invalid_reason = CString::new("bad reason").unwrap();
        assert_eq!(
            openuu_agent_reject_grant(host_rt, invalid_reason.as_ptr()),
            -4
        );
        let request = pb::AgentSubscriptionRequest {
            device_id: agent_device_id.clone(),
            direction: pb::AgentDirection::HostToObserver as i32,
            purpose: pb::AgentPurpose::StatusProjection as i32,
            expected_revision: 0,
            expires_at_ms: now_epoch_ms() + 60_000,
            scopes: vec!["status.read".into()],
            nonce: vec![1, 2, 3, 4],
        };
        assert_eq!(send_agent_frame(agent_rt, 12, &request), 0);
        let _ = wait_for_frame(&host_frame_rx, 12);
        let reason = CString::new("operator_denied").unwrap();
        assert_eq!(openuu_agent_reject_grant(host_rt, reason.as_ptr()), 0);
        let _ = wait_for_frame(&agent_event_rx, 13);
        assert_eq!(agent_status(agent_rt)["authorized"], false);
        assert_eq!(agent_status(host_rt)["pending_subscription"], false);
        assert_eq!(agent_grants(host_rt)["grants"].as_array().unwrap().len(), 0);

        let _grant = request_and_approve_grant(
            host_rt,
            agent_rt,
            &agent_device_id,
            0,
            &["status.read"],
            &host_frame_rx,
            &agent_event_rx,
        );
        let status = agent_status(agent_rt);
        assert_eq!(status["authorized"], true);
        assert_eq!(status["grant_revision"], 1);

        openuu_stop_host(host_rt);
        openuu_agent_disconnect(agent_rt);
        openuu_runtime_destroy(agent_rt);
        openuu_runtime_destroy(host_rt);
        let _ = std::fs::remove_dir_all(&root);
    }
}

#[test]
fn host_revoke_preserves_viewer_and_persists_revocation_across_restart() {
    let unique = uuid::Uuid::new_v4().to_string();
    let root = std::env::temp_dir().join(format!("openuu-agent-revoke-{unique}"));
    let host_dir = CString::new(root.join("host").to_string_lossy().as_ref()).unwrap();
    let remote_dir = CString::new(root.join("remote").to_string_lossy().as_ref()).unwrap();
    let agent_dir = CString::new(root.join("agent").to_string_lossy().as_ref()).unwrap();
    let host_name = CString::new("Revoke-Host").unwrap();
    let remote_name = CString::new("Revoke-Viewer").unwrap();
    let agent_name = CString::new("Revoke-Observer").unwrap();
    let (host_frames, host_frame_rx) = ChannelCtx::new();
    let (host_statuses, host_status_rx) = ChannelCtx::new();
    let (remote_events, remote_event_rx) = ChannelCtx::new();
    let (agent_events, agent_event_rx) = ChannelCtx::new();

    unsafe {
        let host_rt = openuu_runtime_create_with_dir(host_name.as_ptr(), host_dir.as_ptr());
        let remote_rt =
            openuu_runtime_create_with_dir(remote_name.as_ptr(), remote_dir.as_ptr());
        let agent_rt = openuu_runtime_create_with_dir(agent_name.as_ptr(), agent_dir.as_ptr());
        assert!(!host_rt.is_null() && !remote_rt.is_null() && !agent_rt.is_null());
        let host_device_id = runtime_device_id(host_rt);
        let agent_device_id = runtime_device_id(agent_rt);
        assert_eq!(
            openuu_agent_configure_host(
                host_rt,
                true,
                Some(agent_frame_callback),
                host_frames.pointer(),
            ),
            0
        );
        let mut pin_buf = [0 as c_char; 16];
        let host_port = openuu_start_host(
            host_rt,
            0,
            pin_buf.as_mut_ptr(),
            pin_buf.len(),
            Some(control_callback),
            None,
            Some(status_callback),
            host_statuses.pointer(),
        );
        assert!(host_port > 0);
        let pin = CStr::from_ptr(pin_buf.as_ptr()).to_str().unwrap().to_string();
        let host_ip = CString::new("127.0.0.1").unwrap();
        let pin_c = CString::new(pin).unwrap();

        assert_eq!(
            openuu_connect_client(
                remote_rt,
                host_ip.as_ptr(),
                host_port,
                pin_c.as_ptr(),
                Some(control_callback),
                None,
                Some(status_callback),
                remote_events.pointer(),
            ),
            0
        );
        let _ = wait_for_prefix(&remote_event_rx, "connected to host:");
        let _ = wait_for_prefix(&host_status_rx, "client connected:");

        let subscription = CString::new("sub-revoke-1").unwrap();
        assert_eq!(
            openuu_agent_connect_client(
                agent_rt,
                host_ip.as_ptr(),
                host_port,
                pin_c.as_ptr(),
                subscription.as_ptr(),
                1,
                1,
                Some(agent_frame_callback),
                Some(status_callback),
                agent_events.pointer(),
            ),
            0
        );
        let _ = wait_for_prefix(&agent_event_rx, "connected to host:");
        let _ = acknowledge_hello(
            host_rt,
            &host_device_id,
            &host_frame_rx,
            &agent_event_rx,
        );
        let _ = request_and_approve_grant(
            host_rt,
            agent_rt,
            &agent_device_id,
            0,
            &["status.read"],
            &host_frame_rx,
            &agent_event_rx,
        );
        let granted = agent_status(agent_rt);
        assert_eq!(granted["authorized"], true);
        let grant_id = granted["grant_id"].as_str().unwrap().to_string();
        let snapshot = sample_snapshot(pb::AgentSourceKind::AgentSourceCodex, 20);
        assert_eq!(send_agent_frame(host_rt, 15, &snapshot), 0);
        let _ = wait_for_frame(&agent_event_rx, 15);

        let grant_id_c = CString::new(grant_id.clone()).unwrap();
        let reason = CString::new("user_revoked").unwrap();
        assert_eq!(
            openuu_agent_revoke_grant(
                host_rt,
                grant_id_c.as_ptr(),
                1,
                reason.as_ptr(),
            ),
            0
        );
        assert_eq!(send_agent_frame(host_rt, 15, &snapshot), -3);
        let _ = wait_for_prefix(&agent_event_rx, "disconnected from host");
        let observer_status = agent_status(agent_rt);
        assert_eq!(observer_status["connected"], false);
        assert_eq!(observer_status["logical_open"], false);
        assert_eq!(observer_status["authorized"], false);
        let host_status = agent_status(host_rt);
        assert_eq!(host_status["connected"], false);
        assert_eq!(host_status["logical_open"], false);
        assert_eq!(host_status["authorized"], false);
        assert_eq!(host_status["host_agent_enabled"], true);

        let grants = agent_grants(host_rt);
        let records = grants["grants"].as_array().unwrap();
        assert_eq!(records.len(), 1);
        assert_eq!(records[0]["grant_id"], grant_id.as_str());
        assert_eq!(records[0]["status"], "revoked");
        assert_eq!(records[0]["revision"], 2);
        assert!(records[0]["revoked_at_ms"].as_u64().is_some());

        let bundle = CString::new("com.openuu.revoke-viewer").unwrap();
        let badge = CString::new("1").unwrap();
        assert_eq!(
            openuu_send_badge_update(host_rt, bundle.as_ptr(), badge.as_ptr()),
            0
        );
        let _ = wait_for_control_event(&remote_event_rx, "\"type\":\"badge_update\"");

        while host_status_rx.try_recv().is_ok() {}
        let subscription_two = CString::new("sub-revoke-2").unwrap();
        assert_eq!(
            openuu_agent_connect_client(
                agent_rt,
                host_ip.as_ptr(),
                host_port,
                pin_c.as_ptr(),
                subscription_two.as_ptr(),
                1,
                1,
                Some(agent_frame_callback),
                Some(status_callback),
                agent_events.pointer(),
            ),
            0
        );
        let _ = wait_for_prefix(&agent_event_rx, "connected to host:");
        let _ = acknowledge_hello(
            host_rt,
            &host_device_id,
            &host_frame_rx,
            &agent_event_rx,
        );
        let _ = wait_for_prefix(&agent_event_rx, "disconnected from host");
        let _ = wait_for_prefix(&host_status_rx, "Agent Monitor client disconnected");
        assert_eq!(agent_status(agent_rt)["authorized"], false);
        assert_eq!(agent_status(host_rt)["authorized"], false);
        assert_eq!(agent_grants(host_rt)["grants"][0]["status"], "revoked");

        openuu_disconnect(remote_rt);
        openuu_agent_disconnect(agent_rt);
        thread::sleep(Duration::from_millis(150));
        openuu_stop_host(host_rt);
        openuu_runtime_destroy(host_rt);

        let host_rt2 = openuu_runtime_create_with_dir(host_name.as_ptr(), host_dir.as_ptr());
        assert!(!host_rt2.is_null());
        let restored_host_id = runtime_device_id(host_rt2);
        assert_eq!(restored_host_id, host_device_id);
        let restored_grants = agent_grants(host_rt2);
        assert_eq!(restored_grants["grants"][0]["status"], "revoked");
        assert_eq!(restored_grants["grants"][0]["revision"], 2);

        assert_eq!(
            openuu_agent_configure_host(
                host_rt2,
                true,
                Some(agent_frame_callback),
                host_frames.pointer(),
            ),
            0
        );
        let mut pin_buf2 = [0 as c_char; 16];
        let host_port2 = openuu_start_host(
            host_rt2,
            0,
            pin_buf2.as_mut_ptr(),
            pin_buf2.len(),
            Some(control_callback),
            None,
            Some(status_callback),
            host_statuses.pointer(),
        );
        assert!(host_port2 > 0);
        let pin2 = CStr::from_ptr(pin_buf2.as_ptr()).to_str().unwrap().to_string();
        let pin2_c = CString::new(pin2).unwrap();
        let subscription_three = CString::new("sub-revoke-3").unwrap();
        assert_eq!(
            openuu_agent_connect_client(
                agent_rt,
                host_ip.as_ptr(),
                host_port2,
                pin2_c.as_ptr(),
                subscription_three.as_ptr(),
                1,
                1,
                Some(agent_frame_callback),
                Some(status_callback),
                agent_events.pointer(),
            ),
            0
        );
        let _ = wait_for_prefix(&agent_event_rx, "connected to host:");
        let _ = acknowledge_hello(
            host_rt2,
            &restored_host_id,
            &host_frame_rx,
            &agent_event_rx,
        );
        let _ = wait_for_prefix(&agent_event_rx, "disconnected from host");
        assert_eq!(agent_status(agent_rt)["authorized"], false);
        assert_eq!(agent_status(host_rt2)["authorized"], false);
        assert_eq!(agent_grants(host_rt2)["grants"][0]["status"], "revoked");
        assert_eq!(agent_grants(host_rt2)["grants"][0]["revision"], 2);

        openuu_stop_host(host_rt2);
        openuu_agent_disconnect(agent_rt);
        openuu_runtime_destroy(agent_rt);
        openuu_runtime_destroy(remote_rt);
        openuu_runtime_destroy(host_rt2);
        let _ = std::fs::remove_dir_all(&root);
    }
}

#[test]
fn wrong_host_generation_is_rejected_without_disturbing_viewer() {
    let unique = uuid::Uuid::new_v4().to_string();
    let root = std::env::temp_dir().join(format!("openuu-agent-generation-{unique}"));
    let host_dir = CString::new(root.join("host").to_string_lossy().as_ref()).unwrap();
    let remote_dir = CString::new(root.join("remote").to_string_lossy().as_ref()).unwrap();
    let agent_dir = CString::new(root.join("agent").to_string_lossy().as_ref()).unwrap();
    let host_name = CString::new("Generation-Host").unwrap();
    let remote_name = CString::new("Generation-Viewer").unwrap();
    let agent_name = CString::new("Generation-Observer").unwrap();
    let (host_frames, host_frame_rx) = ChannelCtx::new();
    let (host_statuses, host_status_rx) = ChannelCtx::new();
    let (remote_events, remote_event_rx) = ChannelCtx::new();
    let (agent_events, _agent_event_rx) = ChannelCtx::new();

    unsafe {
        let host_rt = openuu_runtime_create_with_dir(host_name.as_ptr(), host_dir.as_ptr());
        let remote_rt =
            openuu_runtime_create_with_dir(remote_name.as_ptr(), remote_dir.as_ptr());
        let agent_rt = openuu_runtime_create_with_dir(agent_name.as_ptr(), agent_dir.as_ptr());
        assert!(!host_rt.is_null() && !remote_rt.is_null() && !agent_rt.is_null());
        assert_eq!(
            openuu_agent_configure_host(
                host_rt,
                true,
                Some(agent_frame_callback),
                host_frames.pointer(),
            ),
            0
        );
        let mut pin_buf = [0 as c_char; 16];
        let host_port = openuu_start_host(
            host_rt,
            0,
            pin_buf.as_mut_ptr(),
            pin_buf.len(),
            Some(control_callback),
            None,
            Some(status_callback),
            host_statuses.pointer(),
        );
        assert!(host_port > 0);
        let pin = CStr::from_ptr(pin_buf.as_ptr()).to_str().unwrap().to_string();
        let host_ip = CString::new("127.0.0.1").unwrap();
        let pin_c = CString::new(pin).unwrap();
        assert_eq!(
            openuu_connect_client(
                remote_rt,
                host_ip.as_ptr(),
                host_port,
                pin_c.as_ptr(),
                Some(control_callback),
                None,
                Some(status_callback),
                remote_events.pointer(),
            ),
            0
        );
        let _ = wait_for_prefix(&remote_event_rx, "connected to host:");
        let _ = wait_for_prefix(&host_status_rx, "client connected:");

        let subscription = CString::new("sub-generation-1").unwrap();
        assert_eq!(
            openuu_agent_connect_client(
                agent_rt,
                host_ip.as_ptr(),
                host_port,
                pin_c.as_ptr(),
                subscription.as_ptr(),
                2,
                1,
                Some(agent_frame_callback),
                Some(status_callback),
                agent_events.pointer(),
            ),
            0
        );
        let _ = wait_for_prefix(&host_status_rx, "Agent Monitor frame rejected:");
        assert!(
            host_frame_rx.recv_timeout(Duration::from_millis(250)).is_err(),
            "mismatched host generation must not forward Hello to the Host callback"
        );
        let host_status = agent_status(host_rt);
        assert_eq!(host_status["connected"], true);
        assert_eq!(host_status["logical_open"], true);
        assert_eq!(host_status["authorized"], false);
        assert_eq!(host_status["hello_received"], false);
        let observer_status = agent_status(agent_rt);
        assert_eq!(observer_status["connected"], true);
        assert_eq!(observer_status["logical_open"], true);
        assert_eq!(observer_status["authorized"], false);
        assert_eq!(observer_status["hello_ack_accepted"], false);

        let bundle = CString::new("com.openuu.generation-viewer").unwrap();
        let badge = CString::new("1").unwrap();
        assert_eq!(
            openuu_send_badge_update(host_rt, bundle.as_ptr(), badge.as_ptr()),
            0
        );
        let _ = wait_for_control_event(&remote_event_rx, "\"type\":\"badge_update\"");

        openuu_agent_disconnect(agent_rt);
        openuu_disconnect(remote_rt);
        openuu_stop_host(host_rt);
        openuu_runtime_destroy(agent_rt);
        openuu_runtime_destroy(remote_rt);
        openuu_runtime_destroy(host_rt);
        let _ = std::fs::remove_dir_all(&root);
    }
}

#[test]
fn coding_snapshot_ffi_roundtrip_preserves_viewer_and_validates_inputs() {
    let unique = uuid::Uuid::new_v4().to_string();
    let root = std::env::temp_dir().join(format!("openuu-agent-projection-ffi-{unique}"));
    let host_dir = CString::new(root.join("host").to_string_lossy().as_ref()).unwrap();
    let observer_dir = CString::new(root.join("observer").to_string_lossy().as_ref()).unwrap();
    let host_name = CString::new("Projection-Host").unwrap();
    let observer_name = CString::new("Projection-Observer").unwrap();

    let (host_frames, host_frame_rx) = ChannelCtx::new();
    let (host_statuses, host_status_rx) = ChannelCtx::new();
    let (observer_agent_events, observer_agent_event_rx) = ChannelCtx::new();
    let (observer_viewer_events, observer_viewer_event_rx) = ChannelCtx::new();

    unsafe {
        let host_rt = openuu_runtime_create_with_dir(host_name.as_ptr(), host_dir.as_ptr());
        let observer_rt =
            openuu_runtime_create_with_dir(observer_name.as_ptr(), observer_dir.as_ptr());
        assert!(!host_rt.is_null() && !observer_rt.is_null());
        assert_eq!(
            openuu_agent_configure_host(
                host_rt,
                true,
                Some(agent_frame_callback),
                host_frames.pointer(),
            ),
            0
        );
        let mut pin_buf = [0 as c_char; 16];
        let host_port = openuu_start_host(
            host_rt,
            0,
            pin_buf.as_mut_ptr(),
            pin_buf.len(),
            Some(control_callback),
            None,
            Some(status_callback),
            host_statuses.pointer(),
        );
        assert!(host_port > 0);
        let pin = CStr::from_ptr(pin_buf.as_ptr()).to_str().unwrap().to_string();
        let host_ip = CString::new("127.0.0.1").unwrap();
        let pin_c = CString::new(pin).unwrap();
        let host_device_id = runtime_device_id(host_rt);
        let observer_device_id = runtime_device_id(observer_rt);

        let subscription_id = format!("coding-mode:{}", uuid::Uuid::new_v4());
        let subscription = CString::new(subscription_id).unwrap();
        assert_eq!(
            openuu_agent_connect_client(
                observer_rt,
                host_ip.as_ptr(),
                host_port,
                pin_c.as_ptr(),
                subscription.as_ptr(),
                1,
                1,
                Some(agent_frame_callback),
                Some(status_callback),
                observer_agent_events.pointer(),
            ),
            0
        );
        let _ = wait_for_prefix(&observer_agent_event_rx, "connected to host:");
        let _ = wait_for_prefix(&host_status_rx, "Agent Monitor connected:");
        let _ = acknowledge_hello(
            host_rt,
            &host_device_id,
            &host_frame_rx,
            &observer_agent_event_rx,
        );
        assert_eq!(openuu_agent_request_subscription(observer_rt, 1, 60_000), 0);
        let _ = wait_for_frame(&host_frame_rx, 12);
        assert_eq!(agent_pending(host_rt)["subject_device_id"], observer_device_id.as_str());
        assert_eq!(agent_pending(host_rt)["coding_mode"], true);

        let snapshot_value = serde_json::json!({
            "stream_id": "stream-projection-1",
            "watermark": 7,
            "earliest_replayable": 3,
            "generated_at_ms": 1_700_000_000_700u64,
            "sources": [{
                "source": "codex",
                "status": "ok",
                "host_version": "0.12.5",
                "coverage": "host_reported",
                "confidence": "confirmed",
                "observed_at_ms": 1_700_000_000_500u64,
            }],
            "records": [{
                "task_id": "task-running",
                "canonical_session_id": "session-projection-1",
                "turn_id": "turn-running-1",
                "source": "codex",
                "host_alias": "Studio Mac",
                "project_alias": "OpenUU Workspace",
                "session_alias": "Coding Monitor",
                "phase": "running",
                "wait_reason": "unspecified",
                "confidence": "confirmed",
                "coverage": "host_reported",
                "observed_at_ms": 1_700_000_000_501u64,
                "updated_at_ms": 1_700_000_000_620u64,
                "last_progress_at_ms": 1_700_000_000_600u64,
                "actionable": false,
                "stale": false,
                "project_label": "OpenUU Workspace",
                "task_label": "Coding Monitor",
            }, {
                "task_id": "task-completed",
                "canonical_session_id": "session-projection-2",
                "turn_id": "turn-completed-1",
                "source": "codex",
                "host_alias": "Studio Mac",
                "project_alias": "OpenUU Workspace",
                "session_alias": "Coding Monitor",
                "phase": "completed",
                "wait_reason": "unknown",
                "confidence": "reported",
                "coverage": "host_reported",
                "observed_at_ms": 1_700_000_000_510u64,
                "updated_at_ms": 1_700_000_000_700u64,
                "last_progress_at_ms": 1_700_000_000_700u64,
                "actionable": false,
                "stale": true,
                "project_label": "OpenUU Workspace",
                "task_label": "Completed checkout",
            }],
        });
        let snapshot_c = CString::new(snapshot_value.to_string()).unwrap();

        assert_eq!(
            openuu_agent_send_projection_snapshot_json(
                std::ptr::null_mut(),
                snapshot_c.as_ptr(),
            ),
            -1
        );
        assert_eq!(
            openuu_agent_send_projection_snapshot_json(host_rt, std::ptr::null()),
            -1
        );
        let invalid_utf8 = CString::from_vec_with_nul(vec![0xff, 0]).unwrap();
        assert_eq!(
            openuu_agent_send_projection_snapshot_json(host_rt, invalid_utf8.as_ptr()),
            -4
        );
        assert_eq!(
            openuu_agent_send_projection_snapshot_json(host_rt, snapshot_c.as_ptr()),
            -6,
            "snapshot must not send before the Coding grant is installed"
        );
        assert_eq!(agent_pending(host_rt)["pending"], true);

        assert_eq!(
            openuu_connect_client(
                observer_rt,
                host_ip.as_ptr(),
                host_port,
                pin_c.as_ptr(),
                Some(control_callback),
                None,
                Some(status_callback),
                observer_viewer_events.pointer(),
            ),
            0
        );
        let _ = wait_for_prefix(&observer_viewer_event_rx, "connected to host:");
        let _ = wait_for_prefix(&host_status_rx, "client connected:");
        assert_eq!(openuu_agent_approve_coding_grant(host_rt), 0);
        let _ = wait_for_frame(&observer_agent_event_rx, 13);
        assert_eq!(agent_status(observer_rt)["authorized"], true);
        assert_eq!(agent_pending(host_rt)["pending"], false);

        let mut missing_records = snapshot_value.clone();
        missing_records.as_object_mut().unwrap().remove("records");
        let mut unknown_field = snapshot_value.clone();
        unknown_field["prompt"] = serde_json::json!("must-not-pass");
        let mut invalid_enum = snapshot_value.clone();
        invalid_enum["records"][0]["phase"] = serde_json::json!("secret");
        let mut unsafe_label = snapshot_value.clone();
        unsafe_label["records"][0]["project_alias"] =
            serde_json::json!("/Users/alice/private");
        let mut empty_stream = snapshot_value.clone();
        empty_stream["stream_id"] = serde_json::json!("");

        let source_health = snapshot_value["sources"][0].clone();
        let too_many_sources = serde_json::json!({
            "stream_id": "stream-too-many-sources",
            "watermark": 1,
            "earliest_replayable": 1,
            "generated_at_ms": 1_700_000_000_001u64,
            "sources": vec![source_health; 17],
            "records": [],
        });
        let too_many_records = serde_json::json!({
            "stream_id": "stream-too-many-records",
            "watermark": 1,
            "earliest_replayable": 1,
            "generated_at_ms": 1_700_000_000_001u64,
            "sources": [],
            "records": vec![snapshot_value["records"][0].clone(); 2_049],
        });
        let oversized_record = serde_json::json!({
            "task_id": "a".repeat(120),
            "canonical_session_id": "a".repeat(120),
            "turn_id": "a".repeat(120),
            "source": "codex",
            "host_alias": "b".repeat(120),
            "project_alias": "b".repeat(120),
            "session_alias": "b".repeat(120),
            "phase": "running",
            "wait_reason": "unspecified",
            "confidence": "confirmed",
            "coverage": "c".repeat(120),
            "observed_at_ms": 1_700_000_000_501u64,
            "updated_at_ms": 1_700_000_000_620u64,
            "last_progress_at_ms": 1_700_000_000_600u64,
            "actionable": false,
            "stale": false,
        });
        let oversized_encoded = serde_json::json!({
            "stream_id": "stream-oversized",
            "watermark": 1,
            "earliest_replayable": 1,
            "generated_at_ms": 1_700_000_000_001u64,
            "sources": [],
            "records": vec![oversized_record; 100],
        });

        for invalid in [
            "{".to_string(),
            missing_records.to_string(),
            unknown_field.to_string(),
            invalid_enum.to_string(),
            unsafe_label.to_string(),
            empty_stream.to_string(),
            too_many_sources.to_string(),
            too_many_records.to_string(),
            oversized_encoded.to_string(),
        ] {
            let invalid_c = CString::new(invalid).unwrap();
            assert_eq!(
                openuu_agent_send_projection_snapshot_json(host_rt, invalid_c.as_ptr()),
                -4
            );
        }

        assert_eq!(
            openuu_agent_send_projection_snapshot_json(observer_rt, snapshot_c.as_ptr()),
            -4,
            "the Observer role cannot send Host projection frames"
        );
        assert_eq!(
            openuu_agent_send_projection_snapshot_json(host_rt, snapshot_c.as_ptr()),
            0
        );

        let frame = wait_for_frame(&observer_agent_event_rx, 15);
        let encoded = frame["frame_protobuf_b64"]
            .as_str()
            .expect("snapshot frame payload must be base64");
        let frame_bytes = base64::engine::general_purpose::STANDARD
            .decode(encoded)
            .expect("snapshot frame payload base64 must decode");
        let (text, decoded) = decode_projection_ffi(15, &frame_bytes)
            .expect("valid snapshot must decode through FFI");
        let expected = serde_json::json!({
            "frame_tag": 15,
            "snapshot": snapshot_value,
        });
        assert_eq!(decoded, expected);
        let lowered = text.to_ascii_lowercase();
        for forbidden in [
            "prompt",
            "secret",
            "password",
            "command",
            "stdout",
            "stderr",
            "/users/",
        ] {
            assert!(
                !lowered.contains(forbidden),
                "projection JSON must contain only projection fields, found {forbidden}"
            );
        }

        let bundle = CString::new("com.openuu.projection-viewer").unwrap();
        let badge = CString::new("7").unwrap();
        assert_eq!(
            openuu_send_badge_update(host_rt, bundle.as_ptr(), badge.as_ptr()),
            0
        );
        let _ = wait_for_control_event(
            &observer_viewer_event_rx,
            "\"type\":\"badge_update\"",
        );
        assert_eq!(agent_status(observer_rt)["authorized"], true);
        assert_eq!(agent_status(host_rt)["authorized"], true);
        assert_eq!(agent_grants(host_rt)["grants"][0]["status"], "active");

        openuu_agent_disconnect(observer_rt);
        openuu_disconnect(observer_rt);
        openuu_stop_host(host_rt);
        openuu_runtime_destroy(observer_rt);
        openuu_runtime_destroy(host_rt);
        let _ = std::fs::remove_dir_all(&root);
    }
}

#[test]
fn projection_frame_decode_is_strict_and_covers_delta_enums() {
    let delta = pb::AgentDelta {
        stream_id: "stream-delta-1".into(),
        range_id: 4,
        watermark: 7,
        observed_at_ms: 1_700_000_001_000,
        sources: vec![pb::AgentSourceHealth {
            source: pb::AgentSourceKind::AgentSourceAntigravity as i32,
            health: pb::AgentSourceHealthStatus::AgentSourceHealthDegraded as i32,
            host_version: "0.12.5".into(),
            coverage: "partial".into(),
            confidence: pb::AgentConfidence::Reported as i32,
            observed_at_ms: 1_700_000_000_900,
        }],
        upserted: vec![pb::AgentTaskProjection {
            task_id: "task-waiting".into(),
            canonical_session_id: "session-delta-1".into(),
            turn_id: "turn-delta-1".into(),
            source: pb::AgentSourceKind::AgentSourceAntigravity as i32,
            host_alias: "Studio Mac".into(),
            project_alias: "OpenUU Workspace".into(),
            session_alias: "Coding Monitor".into(),
            phase: pb::AgentPhase::WaitingApproval as i32,
            wait_reason: pb::AgentWaitReason::AgentWaitApproval as i32,
            confidence: pb::AgentConfidence::Confirmed as i32,
            coverage: "host_reported".into(),
            observed_at_ms: 1_700_000_000_800,
            updated_at_ms: 1_700_000_000_950,
            last_progress_at_ms: 1_700_000_000_850,
            actionable: true,
            stale: false,
            project_label: "OpenUU Workspace".into(),
            task_label: "Coding Monitor".into(),
        }],
        resolved_task_ids: vec!["task-resolved".into()],
        notifications: vec![pb::AgentNotification {
            dedupe_key: "notify-waiting-1".into(),
            kind: pb::AgentNotificationKind::AgentNotificationNeedsReview as i32,
            task_id: "task-waiting".into(),
            created_at_ms: 1_700_000_000_960,
            actionable: true,
        }],
    };
    let encoded = delta.encode_to_vec();
    let (_, decoded) = unsafe { decode_projection_ffi(16, &encoded) }
        .expect("valid delta must decode through FFI");
    assert_eq!(
        decoded,
        serde_json::json!({
            "frame_tag": 16,
            "delta": {
                "stream_id": "stream-delta-1",
                "range_id": 4,
                "watermark": 7,
                "observed_at_ms": 1_700_000_001_000u64,
                "sources": [{
                    "source": "antigravity",
                    "status": "degraded",
                    "host_version": "0.12.5",
                    "coverage": "partial",
                    "confidence": "reported",
                    "observed_at_ms": 1_700_000_000_900u64,
                }],
                "upserted": [{
                    "task_id": "task-waiting",
                    "canonical_session_id": "session-delta-1",
                    "turn_id": "turn-delta-1",
                    "source": "antigravity",
                    "host_alias": "Studio Mac",
                    "project_alias": "OpenUU Workspace",
                    "session_alias": "Coding Monitor",
                    "phase": "waiting_approval",
                    "wait_reason": "approval",
                    "confidence": "confirmed",
                    "coverage": "host_reported",
                    "observed_at_ms": 1_700_000_000_800u64,
                    "updated_at_ms": 1_700_000_000_950u64,
                    "last_progress_at_ms": 1_700_000_000_850u64,
                    "actionable": true,
                    "stale": false,
                    "project_label": "OpenUU Workspace",
                    "task_label": "Coding Monitor",
                }],
                "resolved_task_ids": ["task-resolved"],
                "notifications": [{
                    "dedupe_key": "notify-waiting-1",
                    "kind": "needs_review",
                    "task_id": "task-waiting",
                    "created_at_ms": 1_700_000_000_960u64,
                    "actionable": true,
                }],
            },
        })
    );

    unsafe {
        assert!(decode_projection_ffi(14, &encoded).is_none());
        assert!(decode_projection_ffi(17, &encoded).is_none());
        assert!(
            openuu_agent_decode_projection_frame_json(15, std::ptr::null(), 0).is_null(),
            "empty snapshot must fail validation"
        );
        assert!(
            openuu_agent_decode_projection_frame_json(16, std::ptr::null(), 1).is_null(),
            "null non-empty payload must be rejected"
        );
        let invalid_utf8 = [0x0a, 0x01, 0xff];
        assert!(decode_projection_ffi(15, &invalid_utf8).is_none());

        let mut truncated = encoded.clone();
        truncated.push(0xff);
        assert!(decode_projection_ffi(16, &truncated).is_none());

        let oversized = vec![0u8; 64 * 1024 + 1];
        assert!(
            openuu_agent_decode_projection_frame_json(
                16,
                oversized.as_ptr(),
                oversized.len(),
            )
            .is_null()
        );

        let mut invalid_enum_delta = delta.clone();
        invalid_enum_delta.sources[0].health = 99;
        let invalid_enum_bytes = invalid_enum_delta.encode_to_vec();
        assert!(decode_projection_ffi(16, &invalid_enum_bytes).is_none());

        let invalid_snapshot = pb::AgentSnapshot {
            stream_id: "stream-invalid".into(),
            watermark: 1,
            earliest_replayable: 1,
            generated_at_ms: 1_700_000_000_001,
            sources: vec![pb::AgentSourceHealth {
                source: pb::AgentSourceKind::AgentSourceUnspecified as i32,
                health: pb::AgentSourceHealthStatus::AgentSourceHealthOk as i32,
                host_version: String::new(),
                coverage: "host_reported".into(),
                confidence: pb::AgentConfidence::Confirmed as i32,
                observed_at_ms: 1_700_000_000_000,
            }],
            records: vec![],
        };
        let invalid_snapshot_bytes = invalid_snapshot.encode_to_vec();
        assert!(decode_projection_ffi(15, &invalid_snapshot_bytes).is_none());
    }
}

#[test]
fn approval_bridge_roundtrip_is_single_use_and_requires_native_grant() {
    let unique = uuid::Uuid::new_v4().to_string();
    let root = std::env::temp_dir().join(format!("openuu-agent-approval-{unique}"));
    let host_dir = CString::new(root.join("host").to_string_lossy().as_ref()).unwrap();
    let observer_dir = CString::new(root.join("observer").to_string_lossy().as_ref()).unwrap();
    let host_name = CString::new("Approval-Host").unwrap();
    let observer_name = CString::new("Approval-Observer").unwrap();
    let (host_frames, host_frame_rx) = ChannelCtx::new();
    let (host_statuses, host_status_rx) = ChannelCtx::new();
    let (observer_events, observer_event_rx) = ChannelCtx::new();

    unsafe {
        let host_rt = openuu_runtime_create_with_dir(host_name.as_ptr(), host_dir.as_ptr());
        let observer_rt =
            openuu_runtime_create_with_dir(observer_name.as_ptr(), observer_dir.as_ptr());
        assert!(!host_rt.is_null() && !observer_rt.is_null());
        let host_device_id = runtime_device_id(host_rt);
        let observer_device_id = runtime_device_id(observer_rt);
        assert_eq!(
            openuu_agent_configure_host(
                host_rt,
                true,
                Some(agent_frame_callback),
                host_frames.pointer(),
            ),
            0
        );
        let mut pin_buf = [0 as c_char; 16];
        let host_port = openuu_start_host(
            host_rt,
            0,
            pin_buf.as_mut_ptr(),
            pin_buf.len(),
            Some(control_callback),
            None,
            Some(status_callback),
            host_statuses.pointer(),
        );
        assert!(host_port > 0);
        let pin = CStr::from_ptr(pin_buf.as_ptr()).to_str().unwrap().to_string();
        let host_ip = CString::new("127.0.0.1").unwrap();
        let pin_c = CString::new(pin).unwrap();
        let subscription = CString::new("sub-approval-1").unwrap();
        assert_eq!(
            openuu_agent_connect_client(
                observer_rt,
                host_ip.as_ptr(),
                host_port,
                pin_c.as_ptr(),
                subscription.as_ptr(),
                1,
                1,
                Some(agent_frame_callback),
                Some(status_callback),
                observer_events.pointer(),
            ),
            0
        );
        let _ = wait_for_prefix(&observer_event_rx, "connected to host:");
        let _ = wait_for_prefix(&host_status_rx, "Agent Monitor connected:");
        let _ = acknowledge_hello(
            host_rt,
            &host_device_id,
            &host_frame_rx,
            &observer_event_rx,
        );

        let _ = request_and_approve_grant(
            host_rt,
            observer_rt,
            &observer_device_id,
            0,
            &["status.read", "codex"],
            &host_frame_rx,
            &observer_event_rx,
        );
        assert_eq!(agent_status(host_rt)["authorized"], true);
        assert_eq!(agent_status(observer_rt)["authorized"], true);
        assert_eq!(agent_status(host_rt)["approval_authorized"], false);
        assert_eq!(agent_status(observer_rt)["approval_authorized"], false);

        let approval_request_value = serde_json::json!({
            "approval_id": "approval-ffi-1",
            "task_id": "task-ffi-1",
            "turn_id": "turn-ffi-1",
            "item_id": "item-ffi-1",
            "kind": "command",
            "title": "Run tests",
            "detail": "cargo test -p openuu-core",
            "ttl_ms": 60_000u64,
        });
        let approval_request_c = CString::new(approval_request_value.to_string()).unwrap();
        assert_eq!(
            openuu_agent_send_approval_request_json(host_rt, approval_request_c.as_ptr()),
            -6,
            "approval request requires an installed native action grant"
        );
        assert_eq!(
            openuu_agent_send_approval_request_json(observer_rt, approval_request_c.as_ptr()),
            -6,
            "only the Host may originate approval requests"
        );
        assert_eq!(
            openuu_agent_send_approval_request_json(std::ptr::null_mut(), approval_request_c.as_ptr()),
            -1
        );
        assert_eq!(
            openuu_agent_send_approval_request_json(host_rt, std::ptr::null()),
            -1
        );
        let invalid_utf8 = CString::from_vec_with_nul(vec![0xff, 0]).unwrap();
        assert_eq!(
            openuu_agent_send_approval_request_json(host_rt, invalid_utf8.as_ptr()),
            -2
        );

        for invalid in [
            "not-json".to_string(),
            {
                let mut value = approval_request_value.clone();
                value["ttl_ms"] = serde_json::json!(0);
                value.to_string()
            },
            {
                let mut value = approval_request_value.clone();
                value["ttl_ms"] = serde_json::json!(300_001u64);
                value.to_string()
            },
            {
                let mut value = approval_request_value.clone();
                value["kind"] = serde_json::json!("shell");
                value.to_string()
            },
            {
                let mut value = approval_request_value.clone();
                value["title"] = serde_json::json!("Run\ntests");
                value.to_string()
            },
            {
                let mut value = approval_request_value.clone();
                value["prompt"] = serde_json::json!("must-not-pass");
                value.to_string()
            },
            {
                let mut value = approval_request_value.clone();
                value["title"] = serde_json::json!("x".repeat(81));
                value.to_string()
            },
        ] {
            let invalid_c = CString::new(invalid).unwrap();
            assert_eq!(
                openuu_agent_send_approval_request_json(host_rt, invalid_c.as_ptr()),
                -4
            );
        }

        let decision_1_value = serde_json::json!({
            "approval_id": "approval-ffi-1",
            "expected_revision": 1,
            "choice": "approve",
            "idempotency_key": "idem-approval-0001",
        });
        let decision_1_c = CString::new(decision_1_value.to_string()).unwrap();
        assert_eq!(
            openuu_agent_send_approval_decision_json(observer_rt, decision_1_c.as_ptr()),
            -6,
            "approval decision requires an installed native action grant and request"
        );
        assert_eq!(
            openuu_agent_send_approval_decision_json(host_rt, decision_1_c.as_ptr()),
            -6,
            "only the Observer may send approval decisions"
        );
        assert_eq!(
            openuu_agent_send_approval_decision_json(std::ptr::null_mut(), decision_1_c.as_ptr()),
            -1
        );

        assert_eq!(openuu_agent_request_approval_grant(observer_rt, 0), -4);
        assert_eq!(
            openuu_agent_request_approval_grant(observer_rt, 86_400_001),
            -4
        );
        assert_eq!(
            openuu_agent_request_approval_grant(host_rt, 60_000),
            -6
        );
        assert_eq!(
            openuu_agent_request_approval_grant(observer_rt, 60_000),
            0
        );
        let _ = wait_for_frame(&host_frame_rx, 12);
        let pending_approval_ptr = openuu_agent_pending_approval_grant_json(host_rt);
        assert!(!pending_approval_ptr.is_null());
        let pending_approval: serde_json::Value =
            serde_json::from_str(CStr::from_ptr(pending_approval_ptr).to_str().unwrap()).unwrap();
        openuu_free_string(pending_approval_ptr);
        assert_eq!(pending_approval["pending"], true);
        assert_eq!(
            pending_approval["subject_device_id"],
            observer_device_id.as_str()
        );
        assert_eq!(
            pending_approval["scopes"],
            serde_json::json!(["approval.decide", "approval.read"])
        );
        assert_eq!(pending_approval["direction"], "observer_to_host");
        assert_eq!(pending_approval["purpose"], "native_action");
        assert_eq!(pending_approval["host_generation"], 1);
        let host_pending = agent_status(host_rt);
        assert_eq!(host_pending["pending_approval_grant"], true);
        assert_eq!(host_pending["approval_authorized"], false);
        assert_eq!(host_pending["approval_grant_state"], "none");
        assert_eq!(openuu_agent_approve_approval_grant(observer_rt), -6);
        assert_eq!(openuu_agent_approve_approval_grant(host_rt), 0);
        let _ = wait_for_frame(&observer_event_rx, 13);
        let host_approved = agent_status(host_rt);
        let observer_approved = agent_status(observer_rt);
        assert_eq!(host_approved["pending_approval_grant"], false);
        assert_eq!(host_approved["approval_authorized"], true);
        assert_eq!(host_approved["approval_grant_state"], "active");
        assert_eq!(host_approved["authorized"], true);
        let approval_grant_id = host_approved["approval_grant_id"]
            .as_str()
            .unwrap()
            .to_string();
        let approval_grant_revision = host_approved["approval_grant_revision"]
            .as_u64()
            .unwrap() as u32;
        assert!(!approval_grant_id.is_empty());
        assert_eq!(observer_approved["authorized"], true);
        assert_eq!(observer_approved["approval_authorized"], true);
        assert_eq!(observer_approved["approval_grant_state"], "active");
        assert_eq!(
            observer_approved["approval_grant_id"].as_str(),
            Some(approval_grant_id.as_str())
        );
        assert_eq!(
            observer_approved["approval_grant_revision"].as_u64(),
            Some(approval_grant_revision as u64)
        );

        let bypass_request = pb::AgentApprovalRequest {
            approval_id: "approval-bypass".into(),
            task_id: "task-ffi-1".into(),
            turn_id: "turn-ffi-1".into(),
            item_id: "item-ffi-1".into(),
            kind: pb::AgentApprovalKind::Command as i32,
            title: "Bypass generic send".into(),
            detail: String::new(),
            revision: 1,
            created_at_ms: now_epoch_ms(),
            expires_at_ms: now_epoch_ms() + 60_000,
        };
        assert_eq!(
            send_agent_frame(host_rt, 21, &bypass_request),
            -6,
            "generic send_frame must not bypass approval authorization"
        );

        assert_eq!(
            openuu_agent_send_approval_request_json(host_rt, approval_request_c.as_ptr()),
            0
        );
        let request_frame = wait_for_frame(&observer_event_rx, 21);
        let request_bytes = frame_payload_bytes(&request_frame);
        let request_proto: pb::AgentApprovalRequest = decode_frame_payload(&request_frame);
        assert_eq!(request_proto.approval_id, "approval-ffi-1");
        assert_eq!(request_proto.task_id, "task-ffi-1");
        assert_eq!(request_proto.turn_id, "turn-ffi-1");
        assert_eq!(request_proto.item_id, "item-ffi-1");
        assert_eq!(request_proto.kind, pb::AgentApprovalKind::Command as i32);
        assert_eq!(request_proto.title, "Run tests");
        assert_eq!(request_proto.detail, "cargo test -p openuu-core");
        assert_eq!(request_proto.revision, 1);
        assert!(request_proto.created_at_ms > 0);
        assert!(request_proto.expires_at_ms > request_proto.created_at_ms);
        let (_, decoded_request) = decode_approval_ffi(21, &request_bytes)
            .expect("approval request frame must decode through FFI");
        assert_eq!(decoded_request["frame_tag"], 21);
        let request_object = decoded_request["approval_request"].as_object().unwrap();
        assert_eq!(request_object.len(), 10);
        assert_eq!(request_object["approval_id"], "approval-ffi-1");
        assert_eq!(request_object["kind"], "command");
        assert_eq!(request_object["title"], "Run tests");
        assert_eq!(request_object["detail"], "cargo test -p openuu-core");
        assert_eq!(request_object["revision"], 1);
        assert_eq!(
            request_object["created_at_ms"].as_u64(),
            Some(request_proto.created_at_ms)
        );
        assert_eq!(
            request_object["expires_at_ms"].as_u64(),
            Some(request_proto.expires_at_ms)
        );

        assert_eq!(
            openuu_agent_send_approval_decision_json(observer_rt, decision_1_c.as_ptr()),
            0
        );
        let decision_frame = wait_for_frame(&host_frame_rx, 22);
        let decision_bytes = frame_payload_bytes(&decision_frame);
        let decision_proto: pb::AgentApprovalDecision = decode_frame_payload(&decision_frame);
        assert_eq!(decision_proto.approval_id, "approval-ffi-1");
        assert_eq!(decision_proto.expected_revision, 1);
        assert_eq!(decision_proto.choice, pb::AgentApprovalChoice::Approve as i32);
        assert_eq!(decision_proto.idempotency_key, "idem-approval-0001");
        assert!(decision_proto.decided_at_ms > 0);
        let (decoded_decision_text, decoded_decision) =
            decode_approval_ffi(22, &decision_bytes)
                .expect("approval decision frame must decode through FFI");
        assert_eq!(decoded_decision["frame_tag"], 22);
        let decision_object = decoded_decision["approval_decision"].as_object().unwrap();
        assert_eq!(decision_object.len(), 5);
        assert_eq!(decision_object["approval_id"], "approval-ffi-1");
        assert_eq!(decision_object["expected_revision"], 1);
        assert_eq!(decision_object["choice"], "approve");
        assert_eq!(decision_object["idempotency_key"], "idem-approval-0001");
        assert_eq!(
            decision_object["decided_at_ms"].as_u64(),
            Some(decision_proto.decided_at_ms)
        );
        assert_eq!(
            openuu_agent_send_approval_decision_json(observer_rt, decision_1_c.as_ptr()),
            -6,
            "queued decisions must not be resent"
        );
        assert!(
            !has_frame_with_tag(&host_frame_rx, 22, Duration::from_millis(250)),
            "duplicate observer decision must not be retransmitted"
        );

        let decoded_decision_c = CString::new(decoded_decision_text).unwrap();
        let resolved_ptr =
            openuu_agent_resolve_approval_decision_json(host_rt, decoded_decision_c.as_ptr());
        assert!(!resolved_ptr.is_null());
        let resolved_text = CStr::from_ptr(resolved_ptr).to_str().unwrap().to_string();
        openuu_free_string(resolved_ptr);
        let resolved: serde_json::Value = serde_json::from_str(&resolved_text).unwrap();
        let resolved_object = resolved.as_object().unwrap();
        assert_eq!(resolved_object.len(), 4);
        assert_eq!(resolved_object["approval_id"], "approval-ffi-1");
        assert_eq!(resolved_object["choice"], "approve");
        assert_eq!(resolved_object["status"], "applied");
        let resolved_at_ms = resolved_object["resolved_at_ms"].as_u64().unwrap();
        assert!(resolved_at_ms > 0);

        let result_frame = wait_for_frame(&observer_event_rx, 23);
        let result_bytes = frame_payload_bytes(&result_frame);
        let result_proto: pb::AgentApprovalResult = decode_frame_payload(&result_frame);
        assert_eq!(result_proto.approval_id, "approval-ffi-1");
        assert_eq!(result_proto.revision, 1);
        assert_eq!(result_proto.choice, pb::AgentApprovalChoice::Approve as i32);
        assert_eq!(
            result_proto.status,
            pb::AgentApprovalResultStatus::AgentApprovalResultApplied as i32
        );
        assert_eq!(result_proto.resolved_at_ms, resolved_at_ms);
        let (_, decoded_result) = decode_approval_ffi(23, &result_bytes)
            .expect("approval result frame must decode through FFI");
        assert_eq!(decoded_result["frame_tag"], 23);
        let result_object = decoded_result["approval_result"].as_object().unwrap();
        assert_eq!(result_object.len(), 5);
        assert_eq!(result_object["approval_id"], "approval-ffi-1");
        assert_eq!(result_object["revision"], 1);
        assert_eq!(result_object["choice"], "approve");
        assert_eq!(result_object["status"], "applied");
        assert_eq!(
            result_object["resolved_at_ms"].as_u64(),
            Some(resolved_at_ms)
        );

        let bare_decision =
            serde_json::to_string(&decoded_decision["approval_decision"]).unwrap();
        let bare_decision_c = CString::new(bare_decision).unwrap();
        let duplicate_ptr =
            openuu_agent_resolve_approval_decision_json(host_rt, bare_decision_c.as_ptr());
        assert!(!duplicate_ptr.is_null());
        let duplicate_text = CStr::from_ptr(duplicate_ptr).to_str().unwrap().to_string();
        openuu_free_string(duplicate_ptr);
        let duplicate: serde_json::Value = serde_json::from_str(&duplicate_text).unwrap();
        assert_eq!(duplicate["approval_id"], "approval-ffi-1");
        assert_eq!(duplicate["choice"], "approve");
        assert_eq!(duplicate["status"], "rejected_duplicate");
        assert!(
            !has_frame_with_tag(&observer_event_rx, 23, Duration::from_millis(250)),
            "duplicate resolve must not replay the applied result frame"
        );
        assert_eq!(
            openuu_agent_send_approval_decision_json(observer_rt, decision_1_c.as_ptr()),
            -6,
            "observer cannot re-decide after applied"
        );
        assert!(
            !has_frame_with_tag(&host_frame_rx, 22, Duration::from_millis(250)),
            "observer must not resend a decision after applied"
        );
        let conflict_decision = serde_json::json!({
            "approval_id": "approval-ffi-1",
            "expected_revision": 1,
            "choice": "deny",
            "idempotency_key": "idem-approval-0002",
        });
        let conflict_decision_c = CString::new(conflict_decision.to_string()).unwrap();
        assert_eq!(
            openuu_agent_send_approval_decision_json(observer_rt, conflict_decision_c.as_ptr()),
            -6
        );
        assert!(
            !has_frame_with_tag(&host_frame_rx, 22, Duration::from_millis(250)),
            "conflicting observer decision must not be sent"
        );

        let approval_2_request = serde_json::json!({
            "approval_id": "approval-ffi-2",
            "task_id": "task-ffi-2",
            "turn_id": "turn-ffi-2",
            "item_id": "item-ffi-2",
            "kind": "permissions",
            "title": "Allow network access",
            "detail": "",
            "ttl_ms": 60_000u64,
        });
        let approval_2_c = CString::new(approval_2_request.to_string()).unwrap();
        assert_eq!(
            openuu_agent_send_approval_request_json(host_rt, approval_2_c.as_ptr()),
            0
        );
        let _ = wait_for_frame(&observer_event_rx, 21);
        let approval_2_id = CString::new("approval-ffi-2").unwrap();
        let withdraw_reason = CString::new("user_withdrawn").unwrap();
        let bad_reason = CString::new("bad reason!").unwrap();
        assert_eq!(
            openuu_agent_withdraw_approval_json(
                host_rt,
                approval_2_id.as_ptr(),
                bad_reason.as_ptr()
            ),
            -4
        );
        assert_eq!(
            openuu_agent_withdraw_approval_json(
                observer_rt,
                approval_2_id.as_ptr(),
                withdraw_reason.as_ptr()
            ),
            -6
        );
        assert_eq!(
            openuu_agent_withdraw_approval_json(
                host_rt,
                approval_2_id.as_ptr(),
                withdraw_reason.as_ptr()
            ),
            0
        );
        let withdraw_frame = wait_for_frame(&observer_event_rx, 24);
        let withdraw_bytes = frame_payload_bytes(&withdraw_frame);
        let withdraw_proto: pb::AgentApprovalWithdraw = decode_frame_payload(&withdraw_frame);
        assert_eq!(withdraw_proto.approval_id, "approval-ffi-2");
        assert_eq!(withdraw_proto.revision, 1);
        assert_eq!(withdraw_proto.reason_code, "user_withdrawn");
        let (_, decoded_withdraw) = decode_approval_ffi(24, &withdraw_bytes)
            .expect("approval withdraw frame must decode through FFI");
        assert_eq!(decoded_withdraw["frame_tag"], 24);
        let withdraw_object = decoded_withdraw["approval_withdraw"].as_object().unwrap();
        assert_eq!(withdraw_object.len(), 3);
        assert_eq!(withdraw_object["approval_id"], "approval-ffi-2");
        assert_eq!(withdraw_object["revision"], 1);
        assert_eq!(withdraw_object["reason_code"], "user_withdrawn");

        let decision_2_c = CString::new(
            serde_json::json!({
                "approval_id": "approval-ffi-2",
                "expected_revision": 1,
                "choice": "approve",
                "idempotency_key": "idem-approval-0003",
            })
            .to_string(),
        )
        .unwrap();
        assert_eq!(
            openuu_agent_send_approval_decision_json(observer_rt, decision_2_c.as_ptr()),
            -6
        );
        assert!(
            !has_frame_with_tag(&host_frame_rx, 22, Duration::from_millis(250)),
            "withdrawn approval must not emit a decision"
        );
        assert_eq!(
            openuu_agent_withdraw_approval_json(
                host_rt,
                approval_2_id.as_ptr(),
                withdraw_reason.as_ptr()
            ),
            -6
        );
        assert!(
            !has_frame_with_tag(&observer_event_rx, 24, Duration::from_millis(250)),
            "withdraw must not be replayed"
        );
        let missing_id = CString::new("approval-missing").unwrap();
        assert_eq!(
            openuu_agent_withdraw_approval_json(
                host_rt,
                missing_id.as_ptr(),
                withdraw_reason.as_ptr()
            ),
            -3
        );
        let missing_decision = CString::new(
            serde_json::json!({
                "approval_id": "approval-missing",
                "expected_revision": 1,
                "choice": "approve",
                "idempotency_key": "idem-approval-0004",
                "decided_at_ms": 123u64,
            })
            .to_string(),
        )
        .unwrap();
        assert!(
            openuu_agent_resolve_approval_decision_json(host_rt, missing_decision.as_ptr())
                .is_null()
        );
        let wrong_wrapper = CString::new(
            serde_json::json!({
                "frame_tag": 21,
                "approval_decision": {
                    "approval_id": "approval-ffi-1",
                    "expected_revision": 1,
                    "choice": "approve",
                    "idempotency_key": "idem-approval-0001",
                    "decided_at_ms": 123u64,
                },
            })
            .to_string(),
        )
        .unwrap();
        assert!(
            openuu_agent_resolve_approval_decision_json(host_rt, wrong_wrapper.as_ptr())
                .is_null()
        );
        assert_eq!(
            openuu_agent_send_approval_decision_json(host_rt, invalid_utf8.as_ptr()),
            -2
        );
        assert_eq!(
            openuu_agent_withdraw_approval_json(host_rt, invalid_utf8.as_ptr(), std::ptr::null()),
            -2
        );
        assert!(openuu_agent_resolve_approval_decision_json(host_rt, invalid_utf8.as_ptr())
            .is_null());
        assert!(
            openuu_agent_resolve_approval_decision_json(std::ptr::null_mut(), missing_decision.as_ptr())
                .is_null()
        );

        let native_grant_id_c = CString::new(approval_grant_id.clone()).unwrap();
        let revoke_reason_c = CString::new("user_revoked").unwrap();
        assert_eq!(
            openuu_agent_revoke_grant(
                host_rt,
                native_grant_id_c.as_ptr(),
                approval_grant_revision,
                revoke_reason_c.as_ptr(),
            ),
            0
        );
        let revoke_frame = wait_for_frame(&observer_event_rx, 14);
        let revoke_proto: pb::AgentSubscriptionRevoke = decode_frame_payload(&revoke_frame);
        assert_eq!(revoke_proto.grant_id, approval_grant_id);
        assert_eq!(revoke_proto.revision, approval_grant_revision + 1);
        let host_revoked = agent_status(host_rt);
        let observer_revoked = agent_status(observer_rt);
        assert_eq!(host_revoked["authorized"], true);
        assert_eq!(host_revoked["approval_authorized"], false);
        assert!(host_revoked["approval_grant_id"].is_null());
        assert_eq!(observer_revoked["authorized"], true);
        assert_eq!(observer_revoked["approval_authorized"], false);
        assert!(observer_revoked["approval_grant_id"].is_null());
        assert_eq!(
            openuu_agent_send_approval_request_json(host_rt, approval_request_c.as_ptr()),
            -6,
            "revoking the native action grant blocks new approval requests"
        );
        assert_eq!(
            openuu_agent_request_approval_grant(observer_rt, 60_000),
            -6,
            "a revoked native action grant cannot be silently re-requested"
        );

        openuu_agent_disconnect(observer_rt);
        openuu_disconnect(observer_rt);
        openuu_stop_host(host_rt);
        openuu_runtime_destroy(observer_rt);
        openuu_runtime_destroy(host_rt);
        let _ = std::fs::remove_dir_all(&root);
    }
}

#[test]
fn approval_frame_decode_is_strict_and_covers_all_tags() {
    let request = pb::AgentApprovalRequest {
        approval_id: "approval-decode-1".into(),
        task_id: "task-decode-1".into(),
        turn_id: "turn-decode-1".into(),
        item_id: "item-decode-1".into(),
        kind: pb::AgentApprovalKind::FileChange as i32,
        title: "Edit config".into(),
        detail: "line one\nline two".into(),
        revision: 1,
        created_at_ms: 1_000,
        expires_at_ms: 61_000,
    };
    let decision = pb::AgentApprovalDecision {
        approval_id: "approval-decode-1".into(),
        expected_revision: 1,
        choice: pb::AgentApprovalChoice::Deny as i32,
        idempotency_key: "idem-decode-00000001".into(),
        decided_at_ms: 2_000,
    };
    let result = pb::AgentApprovalResult {
        approval_id: "approval-decode-1".into(),
        revision: 1,
        choice: pb::AgentApprovalChoice::Approve as i32,
        status: pb::AgentApprovalResultStatus::AgentApprovalResultRejectedExpired as i32,
        resolved_at_ms: 3_000,
    };
    let withdraw = pb::AgentApprovalWithdraw {
        approval_id: "approval-decode-1".into(),
        revision: 1,
        reason_code: "user_withdrawn".into(),
    };

    unsafe {
        let request_bytes = request.encode_to_vec();
        let (_, decoded) = decode_approval_ffi(21, &request_bytes).unwrap();
        assert_eq!(
            decoded,
            serde_json::json!({
                "frame_tag": 21,
                "approval_request": {
                    "approval_id": "approval-decode-1",
                    "task_id": "task-decode-1",
                    "turn_id": "turn-decode-1",
                    "item_id": "item-decode-1",
                    "kind": "file_change",
                    "title": "Edit config",
                    "detail": "line one\nline two",
                    "revision": 1,
                    "created_at_ms": 1_000u64,
                    "expires_at_ms": 61_000u64,
                },
            })
        );
        let decision_bytes = decision.encode_to_vec();
        let (_, decoded) = decode_approval_ffi(22, &decision_bytes).unwrap();
        assert_eq!(
            decoded,
            serde_json::json!({
                "frame_tag": 22,
                "approval_decision": {
                    "approval_id": "approval-decode-1",
                    "expected_revision": 1,
                    "choice": "deny",
                    "idempotency_key": "idem-decode-00000001",
                    "decided_at_ms": 2_000u64,
                },
            })
        );
        let result_bytes = result.encode_to_vec();
        let (_, decoded) = decode_approval_ffi(23, &result_bytes).unwrap();
        assert_eq!(
            decoded,
            serde_json::json!({
                "frame_tag": 23,
                "approval_result": {
                    "approval_id": "approval-decode-1",
                    "revision": 1,
                    "choice": "approve",
                    "status": "rejected_expired",
                    "resolved_at_ms": 3_000u64,
                },
            })
        );
        let withdraw_bytes = withdraw.encode_to_vec();
        let (_, decoded) = decode_approval_ffi(24, &withdraw_bytes).unwrap();
        assert_eq!(
            decoded,
            serde_json::json!({
                "frame_tag": 24,
                "approval_withdraw": {
                    "approval_id": "approval-decode-1",
                    "revision": 1,
                    "reason_code": "user_withdrawn",
                },
            })
        );

        assert!(decode_approval_ffi(20, &request_bytes).is_none());
        assert!(decode_approval_ffi(25, &request_bytes).is_none());
        assert!(
            openuu_agent_decode_approval_frame_json(
                21,
                std::ptr::null(),
                1,
            )
            .is_null()
        );
        let checked = openuu_agent_decode_approval_frame_json(
            21,
            request_bytes.as_ptr(),
            request_bytes.len(),
        );
        assert!(!checked.is_null());
        openuu_free_string(checked);
        let empty: [u8; 0] = [];
        assert!(
            openuu_agent_decode_approval_frame_json(
                21,
                empty.as_ptr(),
                empty.len(),
            )
            .is_null()
        );
        let oversized = vec![0u8; 64 * 1024 + 1];
        assert!(
            openuu_agent_decode_approval_frame_json(
                21,
                oversized.as_ptr(),
                oversized.len(),
            )
            .is_null()
        );

        let mut bad_kind = request.clone();
        bad_kind.kind = 99;
        assert!(decode_approval_ffi(21, &bad_kind.encode_to_vec()).is_none());
        let mut unsafe_title = request.clone();
        unsafe_title.title = "bad\ntitle".into();
        assert!(decode_approval_ffi(21, &unsafe_title.encode_to_vec()).is_none());
        let mut bad_revision = decision.clone();
        bad_revision.expected_revision = 2;
        assert!(decode_approval_ffi(22, &bad_revision.encode_to_vec()).is_none());
        let mut short_key = decision.clone();
        short_key.idempotency_key = "short".into();
        assert!(decode_approval_ffi(22, &short_key.encode_to_vec()).is_none());
        let mut unspecified_status = result.clone();
        unspecified_status.status =
            pb::AgentApprovalResultStatus::AgentApprovalResultUnspecified as i32;
        assert!(decode_approval_ffi(23, &unspecified_status.encode_to_vec()).is_none());
        let mut blank_reason = withdraw.clone();
        blank_reason.reason_code = String::new();
        assert!(decode_approval_ffi(24, &blank_reason.encode_to_vec()).is_none());

        assert_eq!(
            openuu_agent_send_approval_request_json(
                std::ptr::null_mut(),
                std::ptr::null(),
            ),
            -1
        );
        assert_eq!(
            openuu_agent_withdraw_approval_json(
                std::ptr::null_mut(),
                std::ptr::null(),
                std::ptr::null(),
            ),
            -1
        );
        assert_eq!(
            openuu_agent_send_approval_decision_json(
                std::ptr::null_mut(),
                std::ptr::null(),
            ),
            -1
        );
        assert!(openuu_agent_resolve_approval_decision_json(
            std::ptr::null_mut(),
            std::ptr::null(),
        )
        .is_null());
    }
}
