use bytes::Bytes;
use prost::Message;

use crate::error::{OpenUUError, Result};
use crate::protocol::{decode_control_payload, encode_control, pb};

pub const AGENT_PROTOCOL_VERSION: u32 = 1;
pub const MIN_AGENT_PROTOCOL_VERSION: u32 = 1;
pub const MAX_AGENT_PROTOCOL_VERSION: u32 = 1;
pub const MAX_AGENT_FRAME_LEN: usize = 64 * 1024;
pub const MAX_AGENT_CONTROL_WRAPPER_LEN: usize = MAX_AGENT_FRAME_LEN + 256;
pub const MAX_AGENT_FRAME_ID_LEN: usize = 64;
pub const MAX_AGENT_SUBSCRIPTION_ID_LEN: usize = 64;
pub const MAX_AGENT_ID_LEN: usize = 128;
pub const MAX_AGENT_LABEL_LEN: usize = 128;
pub const MAX_AGENT_VERSION_LABEL_LEN: usize = 64;
pub const MAX_AGENT_DEDUPE_KEY_LEN: usize = 256;
pub const MAX_AGENT_RECORDS: usize = 2048;
pub const MAX_AGENT_SOURCES: usize = 16;
pub const MAX_AGENT_NOTIFICATIONS: usize = 256;
pub const MAX_AGENT_SCOPES: usize = 16;

pub const AGENT_FEATURE_READ_ONLY_PROJECTION: u32 = 1 << 0;
pub const AGENT_FEATURE_SNAPSHOT: u32 = 1 << 1;
pub const AGENT_FEATURE_DELTA_ACK: u32 = 1 << 2;
pub const AGENT_FEATURE_REVOKE: u32 = 1 << 3;
pub const AGENT_FEATURE_DIRECT_ONLY: u32 = 1 << 4;
pub const AGENT_FEATURE_MONITOR_ONLY_SESSION: u32 = 1 << 5;

pub const M1_READ_ONLY_FEATURES: u32 = AGENT_FEATURE_READ_ONLY_PROJECTION
    | AGENT_FEATURE_SNAPSHOT
    | AGENT_FEATURE_DELTA_ACK
    | AGENT_FEATURE_REVOKE;

pub fn subscription_id_is_valid(value: &str) -> bool {
    !value.is_empty()
        && value.len() <= MAX_AGENT_SUBSCRIPTION_ID_LEN
        && value.bytes().all(|byte| {
            byte.is_ascii_alphanumeric() || matches!(byte, b'-' | b'_' | b'.' | b':')
        })
}

pub fn validate_frame_features(
    frame: &pb::agent_monitor_envelope::Frame,
    features: u32,
) -> Result<()> {
    let required = match frame {
        pb::agent_monitor_envelope::Frame::Snapshot(_) => AGENT_FEATURE_SNAPSHOT,
        pb::agent_monitor_envelope::Frame::Delta(_) | pb::agent_monitor_envelope::Frame::Ack(_) => {
            AGENT_FEATURE_DELTA_ACK
        }
        pb::agent_monitor_envelope::Frame::SubscriptionRevoke(_) => AGENT_FEATURE_REVOKE,
        _ => 0,
    };
    if required != 0 && (features & required) != required {
        return Err(protocol_error(
            "Agent Monitor frame is not covered by negotiated features",
        ));
    }
    Ok(())
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct LocalAgentCapabilities {
    pub enabled: bool,
    pub min_version: u32,
    pub max_version: u32,
    pub features: u32,
}

impl LocalAgentCapabilities {
    pub const fn read_only(enabled: bool) -> Self {
        Self {
            enabled,
            min_version: MIN_AGENT_PROTOCOL_VERSION,
            max_version: MAX_AGENT_PROTOCOL_VERSION,
            features: M1_READ_ONLY_FEATURES,
        }
    }

    pub const fn agent_only_session() -> Self {
        Self {
            enabled: true,
            min_version: MIN_AGENT_PROTOCOL_VERSION,
            max_version: MAX_AGENT_PROTOCOL_VERSION,
            features: M1_READ_ONLY_FEATURES | AGENT_FEATURE_MONITOR_ONLY_SESSION,
        }
    }

    pub fn advertisement(&self) -> Option<pb::AgentMonitorCapabilities> {
        if !self.enabled || self.min_version == 0 || self.min_version > self.max_version {
            return None;
        }
        Some(pb::AgentMonitorCapabilities {
            min_version: self.min_version,
            max_version: self.max_version,
            features: self.features,
            enabled: true,
        })
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct NegotiatedCapabilities {
    pub version: u32,
    pub features: u32,
}

impl NegotiatedCapabilities {
    pub fn supports_read_only_projection(self) -> bool {
        self.version == AGENT_PROTOCOL_VERSION
            && (self.features & AGENT_FEATURE_READ_ONLY_PROJECTION) != 0
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum CapabilityNegotiation {
    Agreed(NegotiatedCapabilities),
    LocalDisabled,
    RemoteAbsent,
    RemoteDisabled,
    InvalidAdvertisement,
    NoCommonVersion,
    NoCommonReadOnlyFeature,
}

pub fn negotiate_capabilities(
    local: LocalAgentCapabilities,
    remote: Option<&pb::AgentMonitorCapabilities>,
) -> CapabilityNegotiation {
    if !local.enabled {
        return CapabilityNegotiation::LocalDisabled;
    }
    if local.min_version == 0
        || local.min_version > local.max_version
        || (local.features & AGENT_FEATURE_READ_ONLY_PROJECTION) == 0
    {
        return CapabilityNegotiation::InvalidAdvertisement;
    }
    let Some(remote) = remote else {
        return CapabilityNegotiation::RemoteAbsent;
    };
    if !remote.enabled {
        return CapabilityNegotiation::RemoteDisabled;
    }
    if remote.min_version == 0 || remote.min_version > remote.max_version {
        return CapabilityNegotiation::InvalidAdvertisement;
    }
    let min_version = local.min_version.max(remote.min_version);
    let max_version = local.max_version.min(remote.max_version);
    if min_version > max_version {
        return CapabilityNegotiation::NoCommonVersion;
    }
    let features = local.features & remote.features;
    if (features & AGENT_FEATURE_READ_ONLY_PROJECTION) == 0 {
        return CapabilityNegotiation::NoCommonReadOnlyFeature;
    }
    CapabilityNegotiation::Agreed(NegotiatedCapabilities {
        version: min_version,
        features,
    })
}

pub fn host_acknowledgement(
    local: LocalAgentCapabilities,
    client_offer: Option<&pb::AgentMonitorCapabilities>,
) -> Option<pb::AgentMonitorCapabilities> {
    match negotiate_capabilities(local, client_offer) {
        CapabilityNegotiation::Agreed(agreed) => Some(pb::AgentMonitorCapabilities {
            min_version: agreed.version,
            max_version: agreed.version,
            features: agreed.features,
            enabled: true,
        }),
        _ => None,
    }
}

pub fn confirm_host_acknowledgement(
    local: LocalAgentCapabilities,
    host_ack: Option<&pb::AgentMonitorCapabilities>,
) -> CapabilityNegotiation {
    negotiate_capabilities(local, host_ack)
}

fn protocol_error(message: impl Into<String>) -> OpenUUError {
    OpenUUError::Protocol(message.into())
}

fn checked_enum<T>(value: i32, field: &str) -> Result<T>
where
    T: TryFrom<i32>,
{
    T::try_from(value).map_err(|_| protocol_error(format!("invalid {field}")))
}

fn validate_token(field: &str, value: &str, max_len: usize, allow_empty: bool) -> Result<()> {
    if value.is_empty() {
        return if allow_empty {
            Ok(())
        } else {
            Err(protocol_error(format!("{field} is empty")))
        };
    }
    if value.len() > max_len {
        return Err(protocol_error(format!("{field} is too long")));
    }
    if !value
        .bytes()
        .all(|b| b.is_ascii_alphanumeric() || matches!(b, b'-' | b'_' | b'.' | b':' | b'@' | b'#' | b'|'))
    {
        return Err(protocol_error(format!("{field} contains unsafe characters")));
    }
    Ok(())
}

fn validate_label(field: &str, value: &str, max_len: usize, allow_empty: bool) -> Result<()> {
    if value.is_empty() {
        return if allow_empty {
            Ok(())
        } else {
            Err(protocol_error(format!("{field} is empty")))
        };
    }
    if value.len() > max_len {
        return Err(protocol_error(format!("{field} is too long")));
    }
    if value.chars().any(|ch| {
        ch.is_control()
            || matches!(ch, '/' | '\\' | '<' | '>' | '"' | '\'' | '`')
    }) {
        return Err(protocol_error(format!("{field} contains unsafe characters")));
    }
    if !value.chars().all(|ch| {
        ch.is_alphanumeric()
            || matches!(
                ch,
                ' ' | '_' | '-' | '.' | ':' | '·' | '(' | ')' | '[' | ']' | '#' | '@'
            )
    }) {
        return Err(protocol_error(format!("{field} contains unsupported characters")));
    }
    Ok(())
}

fn validate_source(value: i32, field: &str) -> Result<pb::AgentSourceKind> {
    let source: pb::AgentSourceKind = checked_enum(value, field)?;
    if source == pb::AgentSourceKind::AgentSourceUnspecified {
        return Err(protocol_error(format!("{field} is unspecified")));
    }
    Ok(source)
}

fn validate_source_health(value: &pb::AgentSourceHealth) -> Result<()> {
    validate_source(value.source, "source health source")?;
    let health: pb::AgentSourceHealthStatus =
        checked_enum(value.health, "source health status")?;
    if health == pb::AgentSourceHealthStatus::AgentSourceHealthUnspecified {
        return Err(protocol_error("source health status is unspecified"));
    }
    let confidence: pb::AgentConfidence = checked_enum(value.confidence, "source confidence")?;
    if confidence == pb::AgentConfidence::Unspecified {
        return Err(protocol_error("source confidence is unspecified"));
    }
    validate_label(
        "source host version",
        &value.host_version,
        MAX_AGENT_VERSION_LABEL_LEN,
        true,
    )?;
    validate_label(
        "source coverage",
        &value.coverage,
        MAX_AGENT_LABEL_LEN,
        false,
    )?;
    if value.observed_at_ms == 0 {
        return Err(protocol_error("source observed_at_ms is zero"));
    }
    Ok(())
}

fn validate_projection(value: &pb::AgentTaskProjection) -> Result<()> {
    validate_token("task_id", &value.task_id, MAX_AGENT_ID_LEN, false)?;
    validate_token(
        "canonical_session_id",
        &value.canonical_session_id,
        MAX_AGENT_ID_LEN,
        false,
    )?;
    validate_token("turn_id", &value.turn_id, MAX_AGENT_ID_LEN, false)?;
    validate_source(value.source, "projection source")?;
    validate_label(
        "host_alias",
        &value.host_alias,
        MAX_AGENT_LABEL_LEN,
        false,
    )?;
    validate_label(
        "project_alias",
        &value.project_alias,
        MAX_AGENT_LABEL_LEN,
        false,
    )?;
    validate_label(
        "session_alias",
        &value.session_alias,
        MAX_AGENT_LABEL_LEN,
        false,
    )?;
    let phase: pb::AgentPhase = checked_enum(value.phase, "projection phase")?;
    if phase == pb::AgentPhase::Unspecified {
        return Err(protocol_error("projection phase is unspecified"));
    }
    let wait_reason: pb::AgentWaitReason = checked_enum(value.wait_reason, "wait_reason")?;
    let confidence: pb::AgentConfidence = checked_enum(value.confidence, "projection confidence")?;
    if confidence == pb::AgentConfidence::Unspecified {
        return Err(protocol_error("projection confidence is unspecified"));
    }
    validate_label(
        "coverage",
        &value.coverage,
        MAX_AGENT_LABEL_LEN,
        false,
    )?;
    if value.observed_at_ms == 0 || value.updated_at_ms == 0 {
        return Err(protocol_error("projection timestamps must be non-zero"));
    }
    if value.observed_at_ms > value.updated_at_ms {
        return Err(protocol_error("projection observed_at_ms exceeds updated_at_ms"));
    }
    if value.last_progress_at_ms > value.updated_at_ms {
        return Err(protocol_error("projection last_progress_at_ms exceeds updated_at_ms"));
    }
    match phase {
        pb::AgentPhase::WaitingApproval
            if wait_reason != pb::AgentWaitReason::AgentWaitApproval =>
        {
            return Err(protocol_error(
                "waiting_approval projection requires approval wait_reason",
            ));
        }
        pb::AgentPhase::WaitingInput if wait_reason != pb::AgentWaitReason::AgentWaitUserInput => {
            return Err(protocol_error(
                "waiting_input projection requires user_input wait_reason",
            ));
        }
        _ => {}
    }
    if value.actionable
        && !matches!(
            phase,
            pb::AgentPhase::WaitingApproval | pb::AgentPhase::WaitingInput
        )
    {
        return Err(protocol_error("only waiting projections may be actionable"));
    }
    Ok(())
}

fn validate_notification(value: &pb::AgentNotification) -> Result<()> {
    validate_token(
        "notification dedupe_key",
        &value.dedupe_key,
        MAX_AGENT_DEDUPE_KEY_LEN,
        false,
    )?;
    let kind: pb::AgentNotificationKind =
        checked_enum(value.kind, "notification kind")?;
    if kind == pb::AgentNotificationKind::AgentNotificationUnspecified {
        return Err(protocol_error("notification kind is unspecified"));
    }
    validate_token("notification task_id", &value.task_id, MAX_AGENT_ID_LEN, false)?;
    if value.created_at_ms == 0 {
        return Err(protocol_error("notification created_at_ms is zero"));
    }
    Ok(())
}

fn validate_sources(values: &[pb::AgentSourceHealth]) -> Result<()> {
    if values.len() > MAX_AGENT_SOURCES {
        return Err(protocol_error("too many source health records"));
    }
    for value in values {
        validate_source_health(value)?;
    }
    Ok(())
}

fn validate_records(values: &[pb::AgentTaskProjection]) -> Result<()> {
    if values.len() > MAX_AGENT_RECORDS {
        return Err(protocol_error("too many projection records"));
    }
    for value in values {
        validate_projection(value)?;
    }
    Ok(())
}

fn validate_hello(value: &pb::AgentMonitorHello) -> Result<()> {
    validate_token("hello device_id", &value.device_id, MAX_AGENT_ID_LEN, false)?;
    if value.host_generation == 0 {
        return Err(protocol_error("hello host_generation is zero"));
    }
    if !value.read_only {
        return Err(protocol_error("v1 Agent Monitor hello must be read-only"));
    }
    if value.supported_sources.len() > MAX_AGENT_SOURCES {
        return Err(protocol_error("too many hello sources"));
    }
    for source in &value.supported_sources {
        validate_source(*source, "hello source")?;
    }
    Ok(())
}

fn validate_hello_ack(value: &pb::AgentMonitorHelloAck) -> Result<()> {
    validate_label("hello_ack reason_code", &value.reason_code, 64, true)?;
    if value.accepted {
        validate_token(
            "hello_ack device_id",
            &value.device_id,
            MAX_AGENT_ID_LEN,
            false,
        )?;
        if value.host_generation == 0 {
            return Err(protocol_error("hello_ack host_generation is zero"));
        }
        if value.supported_sources.len() > MAX_AGENT_SOURCES {
            return Err(protocol_error("too many hello_ack sources"));
        }
        for source in &value.supported_sources {
            validate_source(*source, "hello_ack source")?;
        }
    } else if value.reason_code.is_empty() {
        return Err(protocol_error("rejected hello_ack requires reason_code"));
    }
    Ok(())
}

fn validate_subscribe_request(value: &pb::AgentSubscriptionRequest) -> Result<()> {
    validate_token(
        "subscribe device_id",
        &value.device_id,
        MAX_AGENT_ID_LEN,
        false,
    )?;
    let direction: pb::AgentDirection = checked_enum(value.direction, "subscribe direction")?;
    let purpose: pb::AgentPurpose = checked_enum(value.purpose, "subscribe purpose")?;
    if direction != pb::AgentDirection::HostToObserver
        || purpose != pb::AgentPurpose::StatusProjection
    {
        return Err(protocol_error(
            "v1 subscriptions require host_to_observer status_projection",
        ));
    }
    if value.expires_at_ms == 0 {
        return Err(protocol_error("subscribe expires_at_ms is zero"));
    }
    if value.scopes.len() > MAX_AGENT_SCOPES {
        return Err(protocol_error("too many subscription scopes"));
    }
    for scope in &value.scopes {
        validate_label("subscription scope", scope, MAX_AGENT_LABEL_LEN, false)?;
    }
    if value.nonce.is_empty() || value.nonce.len() > 64 {
        return Err(protocol_error("subscribe nonce must contain 1..=64 bytes"));
    }
    Ok(())
}

fn validate_grant(value: &pb::AgentSubscriptionGrant) -> Result<()> {
    validate_label("grant reason_code", &value.reason_code, 64, value.accepted)?;
    let direction: pb::AgentDirection = checked_enum(value.direction, "grant direction")?;
    let purpose: pb::AgentPurpose = checked_enum(value.purpose, "grant purpose")?;
    if value.accepted {
        validate_token(
            "grant_id",
            &value.grant_id,
            MAX_AGENT_SUBSCRIPTION_ID_LEN,
            false,
        )?;
        validate_token(
            "grant subject_device_id",
            &value.subject_device_id,
            MAX_AGENT_ID_LEN,
            false,
        )?;
        validate_token(
            "grant issuer_device_id",
            &value.issuer_device_id,
            MAX_AGENT_ID_LEN,
            false,
        )?;
        if direction != pb::AgentDirection::HostToObserver
            || purpose != pb::AgentPurpose::StatusProjection
        {
            return Err(protocol_error(
                "v1 grants require host_to_observer status_projection",
            ));
        }
        if value.revision == 0 {
            return Err(protocol_error("grant revision is zero"));
        }
        if value.issued_at_ms == 0 || value.expires_at_ms <= value.issued_at_ms {
            return Err(protocol_error("grant validity interval is invalid"));
        }
        if value.scopes.len() > MAX_AGENT_SCOPES {
            return Err(protocol_error("too many grant scopes"));
        }
        for scope in &value.scopes {
            validate_label("grant scope", scope, MAX_AGENT_LABEL_LEN, false)?;
        }
    } else if value.reason_code.is_empty() {
        return Err(protocol_error("rejected grant requires reason_code"));
    }
    Ok(())
}

fn validate_revoke(value: &pb::AgentSubscriptionRevoke) -> Result<()> {
    validate_token(
        "revoke grant_id",
        &value.grant_id,
        MAX_AGENT_SUBSCRIPTION_ID_LEN,
        false,
    )?;
    if value.revision == 0 {
        return Err(protocol_error("revoke revision is zero"));
    }
    validate_label("revoke reason_code", &value.reason_code, 64, false)?;
    Ok(())
}

pub(crate) fn validate_snapshot(value: &pb::AgentSnapshot) -> Result<()> {
    validate_token(
        "snapshot stream_id",
        &value.stream_id,
        MAX_AGENT_SUBSCRIPTION_ID_LEN,
        false,
    )?;
    if value.watermark == 0 {
        return Err(protocol_error("snapshot watermark is zero"));
    }
    if value.earliest_replayable > value.watermark {
        return Err(protocol_error("snapshot earliest_replayable exceeds watermark"));
    }
    if value.generated_at_ms == 0 {
        return Err(protocol_error("snapshot generated_at_ms is zero"));
    }
    validate_sources(&value.sources)?;
    validate_records(&value.records)
}

pub(crate) fn validate_delta(value: &pb::AgentDelta) -> Result<()> {
    validate_token(
        "delta stream_id",
        &value.stream_id,
        MAX_AGENT_SUBSCRIPTION_ID_LEN,
        false,
    )?;
    if value.range_id == 0 || value.watermark == 0 || value.watermark < value.range_id {
        return Err(protocol_error("delta range/watermark is invalid"));
    }
    if value.observed_at_ms == 0 {
        return Err(protocol_error("delta observed_at_ms is zero"));
    }
    validate_sources(&value.sources)?;
    validate_records(&value.upserted)?;
    if value.resolved_task_ids.len() > MAX_AGENT_RECORDS {
        return Err(protocol_error("too many resolved task ids"));
    }
    for task_id in &value.resolved_task_ids {
        validate_token("resolved task_id", task_id, MAX_AGENT_ID_LEN, false)?;
    }
    if value.notifications.len() > MAX_AGENT_NOTIFICATIONS {
        return Err(protocol_error("too many notifications"));
    }
    for notification in &value.notifications {
        validate_notification(notification)?;
    }
    Ok(())
}

fn validate_ack(value: &pb::AgentAck) -> Result<()> {
    validate_token(
        "ack stream_id",
        &value.stream_id,
        MAX_AGENT_SUBSCRIPTION_ID_LEN,
        false,
    )?;
    if value.range_id == 0 || value.watermark == 0 || value.watermark < value.range_id {
        return Err(protocol_error("ack range/watermark is invalid"));
    }
    Ok(())
}

fn validate_heartbeat(value: &pb::AgentHeartbeat) -> Result<()> {
    if value.sent_at_ms == 0 {
        return Err(protocol_error("heartbeat sent_at_ms is zero"));
    }
    Ok(())
}

fn validate_heartbeat_ack(value: &pb::AgentHeartbeatAck) -> Result<()> {
    if value.echo_at_ms == 0 || value.responder_at_ms == 0 {
        return Err(protocol_error("heartbeat_ack timestamps must be non-zero"));
    }
    Ok(())
}

fn validate_control(value: &pb::AgentControl) -> Result<()> {
    let code: pb::agent_control::Code = checked_enum(value.code, "control code")?;
    if code == pb::agent_control::Code::AgentControlUnspecified {
        return Err(protocol_error("control code is unspecified"));
    }
    validate_label("control detail_code", &value.detail_code, 64, true)?;
    Ok(())
}

pub fn validate_agent_envelope(value: &pb::AgentMonitorEnvelope) -> Result<()> {
    if value.protocol_version != AGENT_PROTOCOL_VERSION {
        return Err(protocol_error("unsupported Agent Monitor protocol version"));
    }
    if value.sequence == 0 {
        return Err(protocol_error("Agent Monitor sequence is zero"));
    }
    validate_token(
        "frame_id",
        &value.frame_id,
        MAX_AGENT_FRAME_ID_LEN,
        false,
    )?;
    if !value.subscription_id.is_empty() && !subscription_id_is_valid(&value.subscription_id) {
        return Err(protocol_error("subscription_id is invalid"));
    }
    let Some(frame) = value.frame.as_ref() else {
        return Err(protocol_error("Agent Monitor frame is absent"));
    };
    match frame {
        pb::agent_monitor_envelope::Frame::Hello(hello) => validate_hello(hello)?,
        pb::agent_monitor_envelope::Frame::HelloAck(ack) => validate_hello_ack(ack)?,
        pb::agent_monitor_envelope::Frame::SubscribeRequest(request) => {
            validate_subscribe_request(request)?
        }
        pb::agent_monitor_envelope::Frame::SubscriptionGrant(grant) => validate_grant(grant)?,
        pb::agent_monitor_envelope::Frame::SubscriptionRevoke(revoke) => validate_revoke(revoke)?,
        pb::agent_monitor_envelope::Frame::Snapshot(snapshot) => validate_snapshot(snapshot)?,
        pb::agent_monitor_envelope::Frame::Delta(delta) => validate_delta(delta)?,
        pb::agent_monitor_envelope::Frame::Ack(ack) => validate_ack(ack)?,
        pb::agent_monitor_envelope::Frame::Heartbeat(heartbeat) => {
            validate_heartbeat(heartbeat)?
        }
        pb::agent_monitor_envelope::Frame::HeartbeatAck(ack) => validate_heartbeat_ack(ack)?,
        pb::agent_monitor_envelope::Frame::Control(control) => validate_control(control)?,
    }
    if value.encoded_len() > MAX_AGENT_FRAME_LEN {
        return Err(protocol_error("Agent Monitor frame exceeds 64 KiB"));
    }
    Ok(())
}

pub fn encode_agent_envelope(value: &pb::AgentMonitorEnvelope) -> Result<Bytes> {
    validate_agent_envelope(value)?;
    Ok(Bytes::from(value.encode_to_vec()))
}

pub fn decode_agent_envelope(bytes: &[u8]) -> Result<pb::AgentMonitorEnvelope> {
    if bytes.is_empty() {
        return Err(protocol_error("Agent Monitor frame is empty"));
    }
    if bytes.len() > MAX_AGENT_FRAME_LEN {
        return Err(protocol_error("Agent Monitor frame exceeds 64 KiB"));
    }
    let value = pb::AgentMonitorEnvelope::decode(bytes)?;
    validate_agent_envelope(&value)?;
    Ok(value)
}

pub fn wrap_agent_envelope(value: &pb::AgentMonitorEnvelope) -> Result<pb::ControlEnvelope> {
    validate_agent_envelope(value)?;
    Ok(pb::ControlEnvelope {
        seq: value.sequence,
        payload: Some(pb::control_envelope::Payload::AgentMonitor(
            value.clone(),
        )),
    })
}

pub fn encode_agent_control(value: &pb::AgentMonitorEnvelope) -> Result<Bytes> {
    validate_agent_envelope(value)?;
    encode_control(&wrap_agent_envelope(value)?)
}

pub fn validate_agent_in_control_envelope(
    envelope: &pb::ControlEnvelope,
) -> Result<&pb::AgentMonitorEnvelope> {
    let Some(pb::control_envelope::Payload::AgentMonitor(agent)) = envelope.payload.as_ref() else {
        return Err(protocol_error("control envelope has no Agent Monitor payload"));
    };
    validate_agent_envelope(agent)?;
    if envelope.seq != agent.sequence {
        return Err(protocol_error(
            "outer control sequence does not match Agent Monitor sequence",
        ));
    }
    Ok(agent)
}

pub fn decode_agent_control_payload(bytes: &[u8]) -> Result<pb::AgentMonitorEnvelope> {
    if bytes.is_empty() {
        return Err(protocol_error("Agent Monitor control payload is empty"));
    }
    if bytes.len() > MAX_AGENT_CONTROL_WRAPPER_LEN {
        return Err(protocol_error("Agent Monitor control wrapper exceeds bound"));
    }
    let envelope = decode_control_payload(bytes)?;
    let agent = validate_agent_in_control_envelope(&envelope)?;
    Ok(agent.clone())
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::protocol::{decode_control_payload, encode_control};

    fn frame_id(seq: u64) -> String {
        format!("frame-{seq}")
    }

    fn hello_envelope(seq: u64) -> pb::AgentMonitorEnvelope {
        pb::AgentMonitorEnvelope {
            protocol_version: AGENT_PROTOCOL_VERSION,
            frame_id: frame_id(seq),
            sequence: seq,
            subscription_id: "sub-1".into(),
            frame: Some(pb::agent_monitor_envelope::Frame::Hello(
                pb::AgentMonitorHello {
                    device_id: "host-1".into(),
                    host_generation: 7,
                    supported_sources: vec![
                        pb::AgentSourceKind::AgentSourceCodex as i32,
                        pb::AgentSourceKind::AgentSourceOrca as i32,
                    ],
                    read_only: true,
                },
            )),
        }
    }

    fn projection(task_id: &str, phase: pb::AgentPhase, wait: pb::AgentWaitReason) -> pb::AgentTaskProjection {
        pb::AgentTaskProjection {
            task_id: task_id.into(),
            canonical_session_id: "session-1".into(),
            turn_id: "turn-1".into(),
            source: pb::AgentSourceKind::AgentSourceCodex as i32,
            host_alias: "Home Mac".into(),
            project_alias: "示例项目".into(),
            session_alias: "Codex 会话 1".into(),
            phase: phase as i32,
            wait_reason: wait as i32,
            confidence: pb::AgentConfidence::Confirmed as i32,
            coverage: "read-only".into(),
            observed_at_ms: 1_000,
            updated_at_ms: 1_001,
            last_progress_at_ms: 999,
            actionable: matches!(
                phase,
                pb::AgentPhase::WaitingApproval | pb::AgentPhase::WaitingInput
            ),
            stale: false,
        }
    }

    fn snapshot_envelope(seq: u64) -> pb::AgentMonitorEnvelope {
        pb::AgentMonitorEnvelope {
            protocol_version: AGENT_PROTOCOL_VERSION,
            frame_id: frame_id(seq),
            sequence: seq,
            subscription_id: "sub-1".into(),
            frame: Some(pb::agent_monitor_envelope::Frame::Snapshot(
                pb::AgentSnapshot {
                    stream_id: "stream-1".into(),
                    watermark: 10,
                    earliest_replayable: 1,
                    generated_at_ms: 2_000,
                    sources: vec![pb::AgentSourceHealth {
                        source: pb::AgentSourceKind::AgentSourceCodex as i32,
                        health: pb::AgentSourceHealthStatus::AgentSourceHealthOk as i32,
                        host_version: "codex 0.172.0".into(),
                        coverage: "loaded turns".into(),
                        confidence: pb::AgentConfidence::Confirmed as i32,
                        observed_at_ms: 1_900,
                    }],
                    records: vec![projection(
                        "task-1",
                        pb::AgentPhase::WaitingApproval,
                        pb::AgentWaitReason::AgentWaitApproval,
                    )],
                },
            )),
        }
    }

    #[test]
    fn capability_negotiation_requires_both_sides_and_common_version() {
        let enabled = LocalAgentCapabilities::read_only(true);
        assert_eq!(
            enabled.advertisement(),
            Some(pb::AgentMonitorCapabilities {
                min_version: 1,
                max_version: 1,
                features: M1_READ_ONLY_FEATURES,
                enabled: true,
            })
        );
        assert_eq!(
            LocalAgentCapabilities::read_only(false).advertisement(),
            None
        );
        assert_eq!(
            negotiate_capabilities(enabled, None),
            CapabilityNegotiation::RemoteAbsent
        );
        assert_eq!(
            negotiate_capabilities(enabled, Some(&pb::AgentMonitorCapabilities {
                min_version: 1,
                max_version: 1,
                features: M1_READ_ONLY_FEATURES,
                enabled: false,
            })),
            CapabilityNegotiation::RemoteDisabled
        );
        assert_eq!(
            negotiate_capabilities(enabled, Some(&pb::AgentMonitorCapabilities {
                min_version: 2,
                max_version: 3,
                features: M1_READ_ONLY_FEATURES,
                enabled: true,
            })),
            CapabilityNegotiation::NoCommonVersion
        );
        assert_eq!(
            negotiate_capabilities(enabled, Some(&pb::AgentMonitorCapabilities {
                min_version: 1,
                max_version: 1,
                features: AGENT_FEATURE_SNAPSHOT,
                enabled: true,
            })),
            CapabilityNegotiation::NoCommonReadOnlyFeature
        );
        let remote = pb::AgentMonitorCapabilities {
            min_version: 1,
            max_version: 2,
            features: M1_READ_ONLY_FEATURES | AGENT_FEATURE_DIRECT_ONLY,
            enabled: true,
        };
        assert_eq!(
            negotiate_capabilities(enabled, Some(&remote)),
            CapabilityNegotiation::Agreed(NegotiatedCapabilities {
                version: 1,
                features: M1_READ_ONLY_FEATURES,
            })
        );
    }

    #[test]
    fn host_ack_only_advertises_agreed_read_only_capabilities() {
        let local = LocalAgentCapabilities::read_only(true);
        let offer = LocalAgentCapabilities::read_only(true).advertisement().unwrap();
        let ack = host_acknowledgement(local, Some(&offer)).unwrap();
        assert_eq!(ack.min_version, 1);
        assert_eq!(ack.max_version, 1);
        assert_eq!(ack.features, M1_READ_ONLY_FEATURES);
        assert_eq!(
            confirm_host_acknowledgement(local, Some(&ack)),
            CapabilityNegotiation::Agreed(NegotiatedCapabilities {
                version: 1,
                features: M1_READ_ONLY_FEATURES,
            })
        );
        assert_eq!(host_acknowledgement(local, None), None);
        assert_eq!(
            host_acknowledgement(LocalAgentCapabilities::read_only(false), Some(&offer)),
            None
        );
    }

    #[test]
    fn envelope_roundtrip_and_outer_wrapper_are_stable() {
        let envelope = snapshot_envelope(12);
        let bytes = encode_agent_envelope(&envelope).unwrap();
        let decoded = decode_agent_envelope(&bytes).unwrap();
        assert_eq!(decoded, envelope);

        let framed = encode_agent_control(&envelope).unwrap();
        assert_eq!(&framed[..4], &(framed.len() as u32 - 4).to_be_bytes());
        let control = decode_control_payload(&framed[4..]).unwrap();
        assert_eq!(control.seq, 12);
        assert_eq!(decode_agent_control_payload(&framed[4..]).unwrap(), envelope);
        assert_eq!(validate_agent_in_control_envelope(&control).unwrap(), &envelope);
    }

    #[test]
    fn rejects_invalid_versions_frames_and_sequences() {
        let mut envelope = hello_envelope(1);
        envelope.protocol_version = 2;
        assert!(matches!(
            encode_agent_envelope(&envelope),
            Err(OpenUUError::Protocol(_))
        ));

        let mut envelope = hello_envelope(1);
        envelope.frame = None;
        assert!(encode_agent_envelope(&envelope).is_err());

        let mut envelope = hello_envelope(1);
        envelope.sequence = 0;
        assert!(encode_agent_envelope(&envelope).is_err());

        let mut envelope = hello_envelope(1);
        envelope.frame_id.clear();
        assert!(encode_agent_envelope(&envelope).is_err());

        let envelope = hello_envelope(1);
        let wrapped = wrap_agent_envelope(&envelope).unwrap();
        let mut mismatched = wrapped.clone();
        mismatched.seq = 99;
        assert!(validate_agent_in_control_envelope(&mismatched).is_err());
        assert!(encode_control(&wrapped).unwrap().len() < MAX_AGENT_CONTROL_WRAPPER_LEN);
    }

    #[test]
    fn subscription_charset_and_feature_gates_are_shared() {
        assert!(subscription_id_is_valid("sub-1:A_b.c"));
        assert!(!subscription_id_is_valid(""));
        assert!(!subscription_id_is_valid("sub@1"));
        assert!(!subscription_id_is_valid("sub#1"));
        assert!(!subscription_id_is_valid("sub|1"));
        assert!(!subscription_id_is_valid(&"x".repeat(MAX_AGENT_SUBSCRIPTION_ID_LEN + 1)));

        let mut envelope = hello_envelope(1);
        envelope.subscription_id = "sub@1".into();
        assert!(validate_agent_envelope(&envelope).is_err());

        let snapshot = pb::agent_monitor_envelope::Frame::Snapshot(pb::AgentSnapshot {
            stream_id: "stream-1".into(),
            watermark: 1,
            earliest_replayable: 0,
            generated_at_ms: 2_000,
            sources: Vec::new(),
            records: Vec::new(),
        });
        assert!(validate_frame_features(&snapshot, M1_READ_ONLY_FEATURES).is_ok());
        assert!(
            validate_frame_features(&snapshot, AGENT_FEATURE_READ_ONLY_PROJECTION).is_err()
        );
        let delta = pb::agent_monitor_envelope::Frame::Delta(pb::AgentDelta {
            stream_id: "stream-1".into(),
            range_id: 2,
            watermark: 2,
            observed_at_ms: 2_001,
            sources: Vec::new(),
            upserted: Vec::new(),
            resolved_task_ids: Vec::new(),
            notifications: Vec::new(),
        });
        assert!(validate_frame_features(&delta, AGENT_FEATURE_DELTA_ACK).is_ok());
        assert!(validate_frame_features(&delta, AGENT_FEATURE_SNAPSHOT).is_err());
    }

    #[test]
    fn rejects_truncated_invalid_and_oversize_frames() {
        let envelope = snapshot_envelope(12);
        let bytes = encode_agent_envelope(&envelope).unwrap();
        assert!(decode_agent_envelope(&bytes[..bytes.len() - 1]).is_err());
        assert!(decode_agent_envelope(&[0xff]).is_err());
        assert!(decode_agent_envelope(&[]).is_err());
        assert!(decode_agent_envelope(&vec![0u8; MAX_AGENT_FRAME_LEN + 1]).is_err());

        let mut large = snapshot_envelope(13);
        if let Some(pb::agent_monitor_envelope::Frame::Snapshot(snapshot)) = large.frame.as_mut() {
            snapshot.records.clear();
            for index in 0..MAX_AGENT_RECORDS {
                snapshot.records.push(projection(
                    &format!("task-{index:04}-{}", "x".repeat(40)),
                    pb::AgentPhase::Running,
                    pb::AgentWaitReason::AgentWaitUnspecified,
                ));
            }
        }
        assert!(large.encoded_len() > MAX_AGENT_FRAME_LEN);
        assert!(encode_agent_envelope(&large).is_err());
        assert!(encode_agent_control(&large).is_err());
    }

    #[test]
    fn rejects_unsafe_projection_labels_and_bad_wait_semantics() {
        let mut envelope = snapshot_envelope(13);
        if let Some(pb::agent_monitor_envelope::Frame::Snapshot(snapshot)) = envelope.frame.as_mut() {
            snapshot.records[0].project_alias = "/Users/private/project".into();
        }
        assert!(encode_agent_envelope(&envelope).is_err());

        let mut envelope = snapshot_envelope(13);
        if let Some(pb::agent_monitor_envelope::Frame::Snapshot(snapshot)) = envelope.frame.as_mut() {
            snapshot.records[0].wait_reason =
                pb::AgentWaitReason::AgentWaitUserInput as i32;
        }
        assert!(encode_agent_envelope(&envelope).is_err());

        let mut envelope = snapshot_envelope(13);
        if let Some(pb::agent_monitor_envelope::Frame::Snapshot(snapshot)) = envelope.frame.as_mut() {
            snapshot.records[0].phase = pb::AgentPhase::Completed as i32;
            snapshot.records[0].wait_reason =
                pb::AgentWaitReason::AgentWaitUnspecified as i32;
        }
        assert!(encode_agent_envelope(&envelope).is_err());
    }

    #[test]
    fn subscription_grant_revoke_ack_and_control_validate() {
        let request = pb::AgentMonitorEnvelope {
            protocol_version: AGENT_PROTOCOL_VERSION,
            frame_id: "req-1".into(),
            sequence: 1,
            subscription_id: "sub-1".into(),
            frame: Some(pb::agent_monitor_envelope::Frame::SubscribeRequest(
                pb::AgentSubscriptionRequest {
                    device_id: "observer-1".into(),
                    direction: pb::AgentDirection::HostToObserver as i32,
                    purpose: pb::AgentPurpose::StatusProjection as i32,
                    expected_revision: 0,
                    expires_at_ms: 50_000,
                    scopes: vec!["codex".into(), "orca".into()],
                    nonce: vec![7u8; 16],
                },
            )),
        };
        assert!(encode_agent_envelope(&request).is_ok());

        let grant = pb::AgentMonitorEnvelope {
            protocol_version: AGENT_PROTOCOL_VERSION,
            frame_id: "grant-1".into(),
            sequence: 2,
            subscription_id: "sub-1".into(),
            frame: Some(pb::agent_monitor_envelope::Frame::SubscriptionGrant(
                pb::AgentSubscriptionGrant {
                    accepted: true,
                    reason_code: String::new(),
                    grant_id: "grant-1".into(),
                    subject_device_id: "observer-1".into(),
                    issuer_device_id: "host-1".into(),
                    direction: pb::AgentDirection::HostToObserver as i32,
                    purpose: pb::AgentPurpose::StatusProjection as i32,
                    revision: 1,
                    issued_at_ms: 1_000,
                    expires_at_ms: 50_000,
                    scopes: vec!["codex".into()],
                },
            )),
        };
        assert!(encode_agent_envelope(&grant).is_ok());

        let revoke = pb::AgentMonitorEnvelope {
            protocol_version: AGENT_PROTOCOL_VERSION,
            frame_id: "revoke-1".into(),
            sequence: 3,
            subscription_id: "sub-1".into(),
            frame: Some(pb::agent_monitor_envelope::Frame::SubscriptionRevoke(
                pb::AgentSubscriptionRevoke {
                    grant_id: "grant-1".into(),
                    revision: 2,
                    reason_code: "user_revoked".into(),
                },
            )),
        };
        assert!(encode_agent_envelope(&revoke).is_ok());

        let mut delta = pb::AgentMonitorEnvelope {
            protocol_version: AGENT_PROTOCOL_VERSION,
            frame_id: "delta-1".into(),
            sequence: 4,
            subscription_id: "sub-1".into(),
            frame: Some(pb::agent_monitor_envelope::Frame::Delta(pb::AgentDelta {
                stream_id: "stream-1".into(),
                range_id: 11,
                watermark: 11,
                observed_at_ms: 3_000,
                sources: Vec::new(),
                upserted: vec![projection(
                    "task-2",
                    pb::AgentPhase::Completed,
                    pb::AgentWaitReason::AgentWaitUnspecified,
                )],
                resolved_task_ids: vec!["task-1".into()],
                notifications: vec![pb::AgentNotification {
                    dedupe_key: "host-1|session-1|turn-1|completed".into(),
                    kind: pb::AgentNotificationKind::AgentNotificationCompleted as i32,
                    task_id: "task-2".into(),
                    created_at_ms: 3_000,
                    actionable: false,
                }],
            })),
        };
        assert!(encode_agent_envelope(&delta).is_ok());
        if let Some(pb::agent_monitor_envelope::Frame::Delta(value)) = delta.frame.as_mut() {
            value.range_id = 12;
            value.watermark = 11;
        }
        assert!(encode_agent_envelope(&delta).is_err());

        let ack = pb::AgentMonitorEnvelope {
            protocol_version: AGENT_PROTOCOL_VERSION,
            frame_id: "ack-1".into(),
            sequence: 5,
            subscription_id: "sub-1".into(),
            frame: Some(pb::agent_monitor_envelope::Frame::Ack(pb::AgentAck {
                stream_id: "stream-1".into(),
                range_id: 11,
                watermark: 11,
                persisted: true,
            })),
        };
        assert!(encode_agent_envelope(&ack).is_ok());

        let control = pb::AgentMonitorEnvelope {
            protocol_version: AGENT_PROTOCOL_VERSION,
            frame_id: "control-1".into(),
            sequence: 6,
            subscription_id: "sub-1".into(),
            frame: Some(pb::agent_monitor_envelope::Frame::Control(
                pb::AgentControl {
                    code: pb::agent_control::Code::AgentControlDirectOnlyPaused as i32,
                    detail_code: "relay_only".into(),
                    watermark: 11,
                    revision: 1,
                },
            )),
        };
        assert!(encode_agent_envelope(&control).is_ok());
    }
}
