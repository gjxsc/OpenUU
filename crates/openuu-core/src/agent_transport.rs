//! Agent Monitor logical session state machine.
//!
//! This layer enforces the wire and session-binding contract: negotiated
//! version and feature bits, per-role frame direction, non-empty bound
//! subscription ids, authenticated peer identity and host-generation
//! agreement, handshake ordering, and strictly increasing inbound sequence
//! numbers. Every data frame is additionally checked against the real
//! `agent-monitor` `GrantEngine` for the local role (issuer for Host,
//! subject for Observer).

use std::collections::{BTreeMap, BTreeSet};

use agent_monitor::auth::{
    AuthContext, AuthError, Direction, GrantEngine, GrantRecord, GrantStatus,
    NegotiatedCapabilities as AuthNegotiatedCapabilities, Purpose, STATUS_READ_SCOPE,
};
use agent_monitor::model::SourceKind;

use crate::agent_wire::{
    subscription_id_is_valid, validate_agent_envelope, validate_frame_features,
    wrap_agent_envelope, NegotiatedCapabilities, AGENT_FEATURE_APPROVAL_BRIDGE,
    AGENT_PROTOCOL_VERSION, APPROVAL_DECIDE_SCOPE, APPROVAL_READ_SCOPE, METADATA_READ_SCOPE,
};
use crate::error::{OpenUUError, Result};
use crate::protocol::pb;
use crate::transport::PeerSession;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum AgentRole {
    Host,
    Observer,
}

impl AgentRole {
    fn allows_outbound(self, frame: &pb::agent_monitor_envelope::Frame) -> bool {
        use pb::agent_monitor_envelope::Frame;
        match self {
            AgentRole::Host => matches!(
                frame,
                Frame::HelloAck(_)
                    | Frame::SubscriptionGrant(_)
                    | Frame::SubscriptionRevoke(_)
                    | Frame::Snapshot(_)
                    | Frame::Delta(_)
                    | Frame::Heartbeat(_)
                    | Frame::HeartbeatAck(_)
                    | Frame::Control(_)
                    | Frame::ApprovalRequest(_)
                    | Frame::ApprovalResult(_)
                    | Frame::ApprovalWithdraw(_)
            ),
            AgentRole::Observer => matches!(
                frame,
                Frame::Hello(_)
                    | Frame::SubscribeRequest(_)
                    | Frame::SubscriptionRevoke(_)
                    | Frame::Ack(_)
                    | Frame::Heartbeat(_)
                    | Frame::HeartbeatAck(_)
                    | Frame::Control(_)
                    | Frame::ApprovalDecision(_)
            ),
        }
    }

    fn allows_inbound(self, frame: &pb::agent_monitor_envelope::Frame) -> bool {
        match self {
            AgentRole::Host => AgentRole::Observer.allows_outbound(frame),
            AgentRole::Observer => AgentRole::Host.allows_outbound(frame),
        }
    }
}

pub struct AgentLogicalSession {
    role: AgentRole,
    subscription_id: String,
    local_device_id: String,
    peer_device_id: String,
    host_generation: u32,
    negotiated: NegotiatedCapabilities,
    hello_received: bool,
    hello_ack_accepted: bool,
    hello_ack_sent: bool,
    hello_ack_received: bool,
    hello_ack_reason_code: String,
    hello_ack_supported_sources: Vec<i32>,
    pending_subscription: Option<pb::AgentSubscriptionRequest>,
    pending_approval_subscription: Option<pb::AgentSubscriptionRequest>,
    active_grant: Option<ActiveAgentGrant>,
    active_approval_grant: Option<ActiveAgentGrant>,
    next_sequence: u64,
    last_inbound_sequence: u64,
    closed: bool,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ActiveAgentGrant {
    pub grant_id: String,
    pub revision: u32,
}

impl AgentLogicalSession {
    pub fn attach(
        session: &PeerSession,
        role: AgentRole,
        local_device_id: impl Into<String>,
        subscription_id: impl Into<String>,
        host_generation: u32,
    ) -> Result<Self> {
        let negotiated = session.agent_monitor_capabilities().ok_or_else(|| {
            OpenUUError::Protocol("Agent Monitor capabilities were not negotiated".into())
        })?;
        if !negotiated.supports_read_only_projection() {
            return Err(OpenUUError::Protocol(
                "Agent Monitor read-only projection is unavailable".into(),
            ));
        }
        if host_generation == 0 {
            return Err(OpenUUError::Protocol(
                "Agent Monitor host generation is zero".into(),
            ));
        }
        let local_device_id = local_device_id.into();
        let subscription_id = subscription_id.into();
        if local_device_id.is_empty() || local_device_id.len() > 128 {
            return Err(OpenUUError::Protocol(
                "Agent Monitor local device id is invalid".into(),
            ));
        }
        if session.peer_device_id.is_empty() || session.peer_device_id.len() > 128 {
            return Err(OpenUUError::Protocol(
                "Agent Monitor peer device id is invalid".into(),
            ));
        }
        let subscription_id_invalid = match role {
            AgentRole::Host => {
                !subscription_id.is_empty() && !subscription_id_is_valid(&subscription_id)
            }
            AgentRole::Observer => !subscription_id_is_valid(&subscription_id),
        };
        if subscription_id_invalid {
            return Err(OpenUUError::Protocol(
                "Agent Monitor subscription id is invalid".into(),
            ));
        }
        Ok(Self {
            role,
            subscription_id,
            local_device_id,
            peer_device_id: session.peer_device_id.clone(),
            host_generation,
            negotiated,
            hello_received: false,
            hello_ack_accepted: false,
            hello_ack_sent: false,
            hello_ack_received: false,
            hello_ack_reason_code: String::new(),
            hello_ack_supported_sources: Vec::new(),
            pending_subscription: None,
            pending_approval_subscription: None,
            active_grant: None,
            active_approval_grant: None,
            next_sequence: 1,
            last_inbound_sequence: 0,
            closed: false,
        })
    }

    pub fn role(&self) -> AgentRole {
        self.role
    }

    pub fn is_open(&self) -> bool {
        !self.closed
    }

    pub fn subscription_id(&self) -> &str {
        &self.subscription_id
    }

    pub fn local_device_id(&self) -> &str {
        &self.local_device_id
    }

    pub fn peer_device_id(&self) -> &str {
        &self.peer_device_id
    }

    pub fn host_generation(&self) -> u32 {
        self.host_generation
    }

    pub fn hello_received(&self) -> bool {
        self.hello_received
    }

    pub fn hello_ack_accepted(&self) -> bool {
        self.hello_ack_accepted
    }

    pub fn hello_ack_sent(&self) -> bool {
        self.hello_ack_sent
    }

    #[cfg(test)]
    pub(crate) fn test_host_session() -> Self {
        Self {
            role: AgentRole::Host,
            subscription_id: "sub-test".into(),
            local_device_id: "host-test".into(),
            peer_device_id: "observer-test".into(),
            host_generation: 1,
            negotiated: NegotiatedCapabilities {
                version: AGENT_PROTOCOL_VERSION,
                features: crate::agent_wire::M1_READ_ONLY_FEATURES,
            },
            hello_received: true,
            hello_ack_accepted: false,
            hello_ack_sent: false,
            hello_ack_received: false,
            hello_ack_reason_code: String::new(),
            hello_ack_supported_sources: Vec::new(),
            pending_subscription: None,
            pending_approval_subscription: None,
            active_grant: None,
            active_approval_grant: None,
            next_sequence: 1,
            last_inbound_sequence: 0,
            closed: false,
        }
    }

    #[cfg(test)]
    pub(crate) fn next_sequence_for_test(&self) -> u64 {
        self.next_sequence
    }

    pub fn hello_ack_payload_matches(&self, ack: &pb::AgentMonitorHelloAck) -> bool {
        self.hello_ack_accepted == ack.accepted
            && self.hello_ack_reason_code == ack.reason_code
            && self.hello_ack_supported_sources == ack.supported_sources
    }

    pub fn pending_subscription(&self) -> Option<&pb::AgentSubscriptionRequest> {
        self.pending_subscription.as_ref()
    }

    pub fn pending_approval_subscription(&self) -> Option<&pb::AgentSubscriptionRequest> {
        self.pending_approval_subscription.as_ref()
    }

    pub fn active_grant(&self) -> Option<&ActiveAgentGrant> {
        self.active_grant.as_ref()
    }

    pub fn active_approval_grant(&self) -> Option<&ActiveAgentGrant> {
        self.active_approval_grant.as_ref()
    }

    pub fn active_grant_for(&self, purpose: Purpose) -> Option<&ActiveAgentGrant> {
        match purpose {
            Purpose::StatusProjection => self.active_grant.as_ref(),
            Purpose::NativeAction => self.active_approval_grant.as_ref(),
        }
    }

    pub fn negotiated(&self) -> NegotiatedCapabilities {
        self.negotiated
    }

    pub fn auth_context(&self) -> AuthContext {
        AuthContext {
            local_device_id: self.local_device_id.clone(),
            peer_device_id: self.peer_device_id.clone(),
            peer_paired: true,
            host_generation: self.host_generation,
            negotiated: Some(AuthNegotiatedCapabilities {
                version: self.negotiated.version,
                features: self.negotiated.features,
            }),
        }
    }

    pub fn install_grant(&mut self, record: &GrantRecord) -> Result<()> {
        if self.closed {
            return Err(OpenUUError::Protocol(
                "Agent Monitor logical session is closed".into(),
            ));
        }
        let direction_matches = match record.purpose {
            Purpose::StatusProjection => record.direction == Direction::HostToObserver,
            Purpose::NativeAction => {
                record.direction == Direction::ObserverToHost
                    && (self.negotiated.features & AGENT_FEATURE_APPROVAL_BRIDGE) != 0
            }
        };
        if !direction_matches
            || record.host_generation != self.host_generation
            || record.status != GrantStatus::Active
        {
            return Err(OpenUUError::Protocol(
                "Agent Monitor grant does not match the logical session".into(),
            ));
        }
        let identities_match = match self.role {
            AgentRole::Host => {
                record.issuer_device_id == self.local_device_id
                    && record.subject_device_id == self.peer_device_id
            }
            AgentRole::Observer => {
                record.subject_device_id == self.local_device_id
                    && record.issuer_device_id == self.peer_device_id
            }
        };
        if !identities_match {
            return Err(OpenUUError::Protocol(
                "Agent Monitor grant identities do not match the logical session".into(),
            ));
        }
        let active = ActiveAgentGrant {
            grant_id: record.grant_id.clone(),
            revision: record.revision,
        };
        match record.purpose {
            Purpose::StatusProjection => self.active_grant = Some(active),
            Purpose::NativeAction => self.active_approval_grant = Some(active),
        }
        Ok(())
    }

    pub fn clear_pending_subscription(&mut self) {
        self.pending_subscription = None;
    }

    pub fn clear_pending_approval_subscription(&mut self) {
        self.pending_approval_subscription = None;
    }

    pub fn clear_grant(&mut self, purpose: Purpose) {
        match purpose {
            Purpose::StatusProjection => self.active_grant = None,
            Purpose::NativeAction => self.active_approval_grant = None,
        }
    }

    pub fn requires_grant(frame: &pb::agent_monitor_envelope::Frame) -> bool {
        use pb::agent_monitor_envelope::Frame;
        matches!(
            frame,
            Frame::Snapshot(_)
                | Frame::Delta(_)
                | Frame::Ack(_)
                | Frame::Heartbeat(_)
                | Frame::HeartbeatAck(_)
                | Frame::Control(_)
                | Frame::ApprovalRequest(_)
                | Frame::ApprovalDecision(_)
                | Frame::ApprovalResult(_)
                | Frame::ApprovalWithdraw(_)
        )
    }

    fn frame_purpose(frame: &pb::agent_monitor_envelope::Frame) -> Purpose {
        use pb::agent_monitor_envelope::Frame;
        match frame {
            Frame::ApprovalRequest(_)
            | Frame::ApprovalDecision(_)
            | Frame::ApprovalResult(_)
            | Frame::ApprovalWithdraw(_) => Purpose::NativeAction,
            _ => Purpose::StatusProjection,
        }
    }

    pub fn authorize_frame(
        &self,
        engine: &GrantEngine,
        frame: &pb::agent_monitor_envelope::Frame,
        now_ms: u64,
    ) -> std::result::Result<GrantRecord, AuthError> {
        if !Self::requires_grant(frame) {
            return Err(AuthError::Unauthorized);
        }
        let purpose = Self::frame_purpose(frame);
        let active = self
            .active_grant_for(purpose)
            .ok_or(AuthError::Unauthorized)?;
        let record = engine
            .get(&active.grant_id)
            .ok_or(AuthError::Unauthorized)?;
        if record.purpose != purpose {
            return Err(AuthError::UnauthorizedPurpose);
        }
        let first_scope = record.scopes.first().ok_or(AuthError::InvalidScope)?;
        let context = self.auth_context();
        self.authorize_scope(engine, &context, &active.grant_id, active.revision, first_scope, now_ms)?;
        for scope in Self::frame_required_scopes(frame) {
            self.authorize_scope(
                engine,
                &context,
                &active.grant_id,
                active.revision,
                scope,
                now_ms,
            )?;
        }
        let authorized = match self.role {
            AgentRole::Host => engine.authorize(
                &active.grant_id,
                active.revision,
                &context,
                first_scope,
                now_ms,
            )?,
            AgentRole::Observer => engine.authorize_subject(
                &active.grant_id,
                active.revision,
                &context,
                first_scope,
                now_ms,
            )?,
        };
        Ok(authorized.clone())
    }

    fn authorize_scope(
        &self,
        engine: &GrantEngine,
        context: &AuthContext,
        grant_id: &str,
        revision: u32,
        scope: &str,
        now_ms: u64,
    ) -> std::result::Result<(), AuthError> {
        match self.role {
            AgentRole::Host => {
                engine.authorize(grant_id, revision, context, scope, now_ms)?;
            }
            AgentRole::Observer => {
                engine.authorize_subject(grant_id, revision, context, scope, now_ms)?;
            }
        }
        Ok(())
    }

    fn frame_required_scopes(frame: &pb::agent_monitor_envelope::Frame) -> Vec<&'static str> {
        use pb::agent_monitor_envelope::Frame;
        match frame {
            Frame::ApprovalRequest(_)
            | Frame::ApprovalResult(_)
            | Frame::ApprovalWithdraw(_) => return vec![APPROVAL_READ_SCOPE],
            Frame::ApprovalDecision(_) => return vec![APPROVAL_DECIDE_SCOPE],
            _ => {}
        }
        let mut sources = BTreeSet::new();
        let mut requires_status_read = false;
        let mut requires_metadata_read = false;
        let mut push_source = |source: i32| {
            if let Ok(kind) = pb::AgentSourceKind::try_from(source) {
                let mapped = match kind {
                    pb::AgentSourceKind::AgentSourceCodex => Some(SourceKind::Codex),
                    pb::AgentSourceKind::AgentSourceOrca => Some(SourceKind::Orca),
                    pb::AgentSourceKind::AgentSourceClaude => Some(SourceKind::Claude),
                    pb::AgentSourceKind::AgentSourceAntigravity => Some(SourceKind::Antigravity),
                    pb::AgentSourceKind::AgentSourceZcode => Some(SourceKind::Zcode),
                    pb::AgentSourceKind::AgentSourceMinimaxCode => Some(SourceKind::MinimaxCode),
                    pb::AgentSourceKind::AgentSourceKimiCode => Some(SourceKind::KimiCode),
                    pb::AgentSourceKind::AgentSourceCursor => Some(SourceKind::Cursor),
                    pb::AgentSourceKind::AgentSourceDeepseekHarness => {
                        Some(SourceKind::DeepseekHarness)
                    }
                    pb::AgentSourceKind::AgentSourceWorkbuddy => Some(SourceKind::Workbuddy),
                    pb::AgentSourceKind::AgentSourceCodebuddy => Some(SourceKind::Codebuddy),
                    pb::AgentSourceKind::AgentSourceTrae => Some(SourceKind::Trae),
                    pb::AgentSourceKind::AgentSourceT3Code => Some(SourceKind::T3Code),
                    pb::AgentSourceKind::AgentSourceGemini => Some(SourceKind::Gemini),
                    pb::AgentSourceKind::AgentSourceUnspecified => None,
                };
                if let Some(mapped) = mapped {
                    sources.insert(mapped);
                }
            }
        };
        match frame {
            Frame::Snapshot(snapshot) => {
                for source in &snapshot.sources {
                    push_source(source.source);
                }
                for record in &snapshot.records {
                    push_source(record.source);
                    if !record.project_label.is_empty() || !record.task_label.is_empty() {
                        requires_metadata_read = true;
                    }
                }
            }
            Frame::Delta(delta) => {
                for source in &delta.sources {
                    push_source(source.source);
                }
                for record in &delta.upserted {
                    push_source(record.source);
                    if !record.project_label.is_empty() || !record.task_label.is_empty() {
                        requires_metadata_read = true;
                    }
                }
                requires_status_read =
                    !delta.resolved_task_ids.is_empty() || !delta.notifications.is_empty();
            }
            _ => {}
        }
        let mut required: Vec<&'static str> =
            sources.into_iter().map(SourceKind::scope).collect();
        if requires_status_read {
            required.push(STATUS_READ_SCOPE);
        }
        if requires_metadata_read {
            required.push(METADATA_READ_SCOPE);
        }
        required
    }

    pub fn close(&mut self) {
        self.closed = true;
    }

    pub fn build_hello_envelope(
        &mut self,
        supported_sources: Vec<pb::AgentSourceKind>,
    ) -> Result<pb::AgentMonitorEnvelope> {
        self.build_envelope(pb::agent_monitor_envelope::Frame::Hello(
            pb::AgentMonitorHello {
                device_id: self.local_device_id.clone(),
                host_generation: self.host_generation,
                supported_sources: supported_sources
                    .into_iter()
                    .map(|source| source as i32)
                    .collect(),
                read_only: true,
            },
        ))
    }

    pub fn bind_subscription_id(&mut self, subscription_id: impl Into<String>) -> Result<()> {
        if self.closed {
            return Err(OpenUUError::Protocol(
                "Agent Monitor logical session is closed".into(),
            ));
        }
        let subscription_id = subscription_id.into();
        if !subscription_id_is_valid(&subscription_id) {
            return Err(OpenUUError::Protocol(
                "Agent Monitor subscription id is invalid".into(),
            ));
        }
        if self.subscription_id.is_empty() {
            self.subscription_id = subscription_id;
            return Ok(());
        }
        if self.subscription_id != subscription_id {
            return Err(OpenUUError::Protocol(
                "Agent Monitor inbound subscription does not match logical session".into(),
            ));
        }
        Ok(())
    }

    pub(crate) fn prepare_envelope(
        &mut self,
        frame: pb::agent_monitor_envelope::Frame,
    ) -> Result<pb::AgentMonitorEnvelope> {
        if self.closed {
            return Err(OpenUUError::Protocol(
                "Agent Monitor logical session is closed".into(),
            ));
        }
        if !self.role.allows_outbound(&frame) {
            return Err(OpenUUError::Protocol(
                "Agent Monitor frame is not allowed in this direction".into(),
            ));
        }
        validate_frame_features(&frame, self.negotiated.features)?;
        self.validate_outbound_frame(&frame)?;
        if self.subscription_id.is_empty() {
            return Err(OpenUUError::Protocol(
                "Agent Monitor subscription id is not bound".into(),
            ));
        }
        let sequence = self.next_sequence;
        let envelope = pb::AgentMonitorEnvelope {
            protocol_version: self.negotiated.version,
            frame_id: format!("agent-{sequence}"),
            sequence,
            subscription_id: self.subscription_id.clone(),
            frame: Some(frame),
        };
        validate_agent_envelope(&envelope)?;
        Ok(envelope)
    }

    pub(crate) fn commit_outbound_envelope(&mut self, envelope: &pb::AgentMonitorEnvelope) {
        if let Some(pb::agent_monitor_envelope::Frame::HelloAck(ack)) = &envelope.frame {
            self.hello_ack_accepted = ack.accepted;
            self.hello_ack_sent = true;
            self.hello_ack_reason_code = ack.reason_code.clone();
            self.hello_ack_supported_sources = ack.supported_sources.clone();
        }
        self.next_sequence = envelope.sequence.saturating_add(1);
    }

    pub fn build_envelope(
        &mut self,
        frame: pb::agent_monitor_envelope::Frame,
    ) -> Result<pb::AgentMonitorEnvelope> {
        let envelope = self.prepare_envelope(frame)?;
        self.commit_outbound_envelope(&envelope);
        Ok(envelope)
    }

    pub fn validate_outbound_frame(
        &self,
        frame: &pb::agent_monitor_envelope::Frame,
    ) -> Result<()> {
        use pb::agent_monitor_envelope::Frame;
        match frame {
            Frame::Hello(hello) => {
                if self.role != AgentRole::Observer
                    || hello.device_id != self.local_device_id
                    || hello.host_generation != self.host_generation
                {
                    return Err(OpenUUError::Protocol(
                        "Agent Monitor hello identity does not match local session".into(),
                    ));
                }
            }
            Frame::HelloAck(ack) => {
                if self.role != AgentRole::Host || !self.hello_received {
                    return Err(OpenUUError::Protocol(
                        "Agent Monitor hello ack requires an accepted hello".into(),
                    ));
                }
                if ack.accepted
                    && (ack.device_id != self.local_device_id
                        || ack.host_generation != self.host_generation)
                {
                    return Err(OpenUUError::Protocol(
                        "Agent Monitor hello ack identity does not match local host".into(),
                    ));
                }
            }
            Frame::SubscribeRequest(request) => {
                if self.role != AgentRole::Observer
                    || !self.hello_ack_accepted
                    || request.device_id != self.local_device_id
                {
                    return Err(OpenUUError::Protocol(
                        "Agent Monitor subscribe request is not bound to the local observer".into(),
                    ));
                }
            }
            Frame::SubscriptionGrant(grant) => {
                if self.role != AgentRole::Host || !self.hello_received {
                    return Err(OpenUUError::Protocol(
                        "Agent Monitor subscription grant requires a host hello".into(),
                    ));
                }
                let pending = match pb::AgentPurpose::try_from(grant.purpose) {
                    Ok(pb::AgentPurpose::StatusProjection) => {
                        self.pending_subscription.as_ref()
                    }
                    Ok(pb::AgentPurpose::NativeAction) => {
                        self.pending_approval_subscription.as_ref()
                    }
                    _ => None,
                };
                let Some(pending) = pending else {
                    return Err(OpenUUError::Protocol(
                        "Agent Monitor subscription grant requires a pending request".into(),
                    ));
                };
                if pending.device_id != self.peer_device_id
                    || pending.direction != grant.direction
                    || pending.purpose != grant.purpose
                {
                    return Err(OpenUUError::Protocol(
                        "Agent Monitor subscription grant does not match the pending request"
                            .into(),
                    ));
                }
                if grant.accepted
                    && (grant.subject_device_id != self.peer_device_id
                        || grant.issuer_device_id != self.local_device_id)
                {
                    return Err(OpenUUError::Protocol(
                        "Agent Monitor subscription grant identities do not match host session"
                            .into(),
                    ));
                }
            }
            Frame::SubscriptionRevoke(_) => {
                if !self.hello_ack_accepted
                    || (self.role == AgentRole::Host && !self.hello_received)
                {
                    return Err(OpenUUError::Protocol(
                        "Agent Monitor revoke requires an accepted hello handshake".into(),
                    ));
                }
            }
            _ if Self::requires_grant(frame) => {
                if self.active_grant_for(Self::frame_purpose(frame)).is_none() {
                    return Err(OpenUUError::Protocol(
                        "Agent Monitor frame requires an authorized grant".into(),
                    ));
                }
            }
            _ => {}
        }
        Ok(())
    }

    pub async fn send_hello(
        &mut self,
        session: &PeerSession,
        supported_sources: Vec<pb::AgentSourceKind>,
    ) -> Result<pb::AgentMonitorEnvelope> {
        let envelope = self.build_hello_envelope(supported_sources)?;
        Self::send_built_envelope(session, &envelope).await?;
        Ok(envelope)
    }

    pub async fn send_subscription_request(
        &mut self,
        session: &PeerSession,
        device_id: impl Into<String>,
        expected_revision: u32,
        expires_at_ms: u64,
        scopes: Vec<String>,
        nonce: Vec<u8>,
    ) -> Result<pb::AgentMonitorEnvelope> {
        self.send_frame(
            session,
            pb::agent_monitor_envelope::Frame::SubscribeRequest(pb::AgentSubscriptionRequest {
                device_id: device_id.into(),
                direction: pb::AgentDirection::HostToObserver as i32,
                purpose: pb::AgentPurpose::StatusProjection as i32,
                expected_revision,
                expires_at_ms,
                scopes,
                nonce,
            }),
        )
        .await
    }

    pub async fn send_subscription_grant(
        &mut self,
        session: &PeerSession,
        grant: pb::AgentSubscriptionGrant,
    ) -> Result<pb::AgentMonitorEnvelope> {
        self.send_frame(
            session,
            pb::agent_monitor_envelope::Frame::SubscriptionGrant(grant),
        )
        .await
    }

    pub async fn send_snapshot(
        &mut self,
        session: &PeerSession,
        snapshot: pb::AgentSnapshot,
    ) -> Result<pb::AgentMonitorEnvelope> {
        self.send_frame(session, pb::agent_monitor_envelope::Frame::Snapshot(snapshot))
            .await
    }

    pub async fn send_delta(
        &mut self,
        session: &PeerSession,
        delta: pb::AgentDelta,
    ) -> Result<pb::AgentMonitorEnvelope> {
        self.send_frame(session, pb::agent_monitor_envelope::Frame::Delta(delta))
            .await
    }

    pub async fn send_approval_request(
        &mut self,
        session: &PeerSession,
        request: pb::AgentApprovalRequest,
    ) -> Result<pb::AgentMonitorEnvelope> {
        self.send_frame(
            session,
            pb::agent_monitor_envelope::Frame::ApprovalRequest(request),
        )
        .await
    }

    pub async fn send_approval_decision(
        &mut self,
        session: &PeerSession,
        decision: pb::AgentApprovalDecision,
    ) -> Result<pb::AgentMonitorEnvelope> {
        self.send_frame(
            session,
            pb::agent_monitor_envelope::Frame::ApprovalDecision(decision),
        )
        .await
    }

    pub async fn send_approval_result(
        &mut self,
        session: &PeerSession,
        result: pb::AgentApprovalResult,
    ) -> Result<pb::AgentMonitorEnvelope> {
        self.send_frame(
            session,
            pb::agent_monitor_envelope::Frame::ApprovalResult(result),
        )
        .await
    }

    pub async fn send_approval_withdraw(
        &mut self,
        session: &PeerSession,
        withdraw: pb::AgentApprovalWithdraw,
    ) -> Result<pb::AgentMonitorEnvelope> {
        self.send_frame(
            session,
            pb::agent_monitor_envelope::Frame::ApprovalWithdraw(withdraw),
        )
        .await
    }

    pub async fn send_ack(
        &mut self,
        session: &PeerSession,
        ack: pb::AgentAck,
    ) -> Result<pb::AgentMonitorEnvelope> {
        self.send_frame(session, pb::agent_monitor_envelope::Frame::Ack(ack))
            .await
    }

    pub async fn send_heartbeat(
        &mut self,
        session: &PeerSession,
        sent_at_ms: u64,
    ) -> Result<pb::AgentMonitorEnvelope> {
        self.send_frame(
            session,
            pb::agent_monitor_envelope::Frame::Heartbeat(pb::AgentHeartbeat { sent_at_ms }),
        )
        .await
    }

    pub async fn send_revoke(
        &mut self,
        session: &PeerSession,
        revoke: pb::AgentSubscriptionRevoke,
    ) -> Result<pb::AgentMonitorEnvelope> {
        self.send_frame(
            session,
            pb::agent_monitor_envelope::Frame::SubscriptionRevoke(revoke),
        )
        .await
    }

    pub async fn send_frame(
        &mut self,
        session: &PeerSession,
        frame: pb::agent_monitor_envelope::Frame,
    ) -> Result<pb::AgentMonitorEnvelope> {
        let envelope = self.prepare_envelope(frame)?;
        Self::send_built_envelope(session, &envelope).await?;
        self.commit_outbound_envelope(&envelope);
        Ok(envelope)
    }

    pub async fn send_built_envelope(
        session: &PeerSession,
        envelope: &pb::AgentMonitorEnvelope,
    ) -> Result<()> {
        let control = wrap_agent_envelope(envelope)?;
        session.send_control(&control).await
    }

    pub fn validate_inbound(
        &mut self,
        session: &PeerSession,
        envelope: &pb::AgentMonitorEnvelope,
    ) -> Result<()> {
        self.validate_inbound_precheck(session, envelope)?;
        self.commit_validated_inbound(envelope)
    }

    pub(crate) fn validate_inbound_precheck(
        &self,
        session: &PeerSession,
        envelope: &pb::AgentMonitorEnvelope,
    ) -> Result<()> {
        if self.closed {
            return Err(OpenUUError::Protocol(
                "Agent Monitor logical session is closed".into(),
            ));
        }
        let negotiated = session.agent_monitor_capabilities().ok_or_else(|| {
            OpenUUError::Protocol("Agent Monitor capabilities were not negotiated".into())
        })?;
        if negotiated.version != AGENT_PROTOCOL_VERSION
            || negotiated.version != self.negotiated.version
        {
            return Err(OpenUUError::Protocol(
                "Agent Monitor inbound version is not negotiated".into(),
            ));
        }
        validate_agent_envelope(envelope)?;
        let Some(frame) = envelope.frame.as_ref() else {
            return Err(OpenUUError::Protocol(
                "Agent Monitor frame is absent".into(),
            ));
        };
        if !self.role.allows_inbound(frame) {
            return Err(OpenUUError::Protocol(
                "Agent Monitor inbound frame is not allowed for this session role".into(),
            ));
        }
        let effective_features = negotiated.features & self.negotiated.features;
        validate_frame_features(frame, effective_features)?;
        if self.subscription_id.is_empty() {
            return Err(OpenUUError::Protocol(
                "Agent Monitor inbound subscription is not bound".into(),
            ));
        }
        if envelope.subscription_id != self.subscription_id {
            return Err(OpenUUError::Protocol(
                "Agent Monitor inbound subscription does not match logical session".into(),
            ));
        }
        if envelope.sequence <= self.last_inbound_sequence {
            return Err(OpenUUError::Protocol(
                "Agent Monitor inbound sequence is out of order or replayed".into(),
            ));
        }
        use pb::agent_monitor_envelope::Frame;
        match frame {
            Frame::Hello(hello) => {
                if self.role != AgentRole::Host
                    || hello.device_id != self.peer_device_id
                    || hello.host_generation != self.host_generation
                {
                    return Err(OpenUUError::Protocol(
                        "Agent Monitor hello identity does not match authenticated peer".into(),
                    ));
                }
            }
            Frame::HelloAck(ack) => {
                if self.role != AgentRole::Observer {
                    return Err(OpenUUError::Protocol(
                        "Agent Monitor hello ack is not allowed for this role".into(),
                    ));
                }
                if self.hello_ack_received {
                    return Err(OpenUUError::Protocol(
                        "Agent Monitor hello ack was already received".into(),
                    ));
                }
                if ack.accepted
                    && (ack.device_id != self.peer_device_id
                        || ack.host_generation != self.host_generation)
                {
                    return Err(OpenUUError::Protocol(
                        "Agent Monitor hello ack identity does not match authenticated host"
                            .into(),
                    ));
                }
            }
            Frame::SubscribeRequest(request) => {
                if self.role != AgentRole::Host
                    || !self.hello_received
                    || !self.hello_ack_accepted
                    || request.device_id != self.peer_device_id
                {
                    return Err(OpenUUError::Protocol(
                        "Agent Monitor subscribe request is not bound to the authenticated observer"
                            .into(),
                    ));
                }
            }
            Frame::SubscriptionGrant(grant) => {
                if self.role != AgentRole::Observer || !self.hello_ack_accepted {
                    return Err(OpenUUError::Protocol(
                        "Agent Monitor subscription grant requires an accepted observer hello"
                            .into(),
                    ));
                }
                if grant.accepted
                    && (grant.subject_device_id != self.local_device_id
                        || grant.issuer_device_id != self.peer_device_id)
                {
                    return Err(OpenUUError::Protocol(
                        "Agent Monitor subscription grant identities do not match observer session"
                            .into(),
                    ));
                }
            }
            Frame::SubscriptionRevoke(_) => {
                if !self.hello_ack_accepted
                    || (self.role == AgentRole::Host && !self.hello_received)
                {
                    return Err(OpenUUError::Protocol(
                        "Agent Monitor revoke requires an accepted hello handshake".into(),
                    ));
                }
            }
            _ if Self::requires_grant(frame) => {
                if self.active_grant_for(Self::frame_purpose(frame)).is_none() {
                    return Err(OpenUUError::Protocol(
                        "Agent Monitor inbound frame requires an authorized grant".into(),
                    ));
                }
            }
            _ => {}
        }
        Ok(())
    }

    pub(crate) fn commit_validated_inbound(
        &mut self,
        envelope: &pb::AgentMonitorEnvelope,
    ) -> Result<()> {
        if self.closed {
            return Err(OpenUUError::Protocol(
                "Agent Monitor logical session is closed".into(),
            ));
        }
        let Some(frame) = envelope.frame.as_ref() else {
            return Err(OpenUUError::Protocol(
                "Agent Monitor frame is absent".into(),
            ));
        };
        use pb::agent_monitor_envelope::Frame;
        match frame {
            Frame::Hello(_) => {
                self.hello_received = true;
            }
            Frame::HelloAck(ack) => {
                self.hello_ack_accepted = ack.accepted;
                self.hello_ack_received = true;
                self.hello_ack_reason_code = ack.reason_code.clone();
                self.hello_ack_supported_sources = ack.supported_sources.clone();
            }
            Frame::SubscribeRequest(request) => {
                match pb::AgentPurpose::try_from(request.purpose) {
                    Ok(pb::AgentPurpose::StatusProjection) => {
                        self.pending_subscription = Some(request.clone());
                    }
                    Ok(pb::AgentPurpose::NativeAction) => {
                        self.pending_approval_subscription = Some(request.clone());
                    }
                    _ => {}
                }
            }
            _ => {}
        }
        self.last_inbound_sequence = envelope.sequence;
        Ok(())
    }
}

pub const MAX_PENDING_APPROVALS: usize = 256;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ApprovalPhase {
    Pending,
    DecisionQueued,
    Applied,
    Withdrawn,
    RejectedUnauthorized,
    RejectedExpired,
    RejectedStale,
    RejectedDuplicate,
    RejectedConflict,
    RejectedUnavailable,
    DeliveryFailed,
}

impl ApprovalPhase {
    pub fn as_str(self) -> &'static str {
        match self {
            Self::Pending => "pending",
            Self::DecisionQueued => "decision_queued",
            Self::Applied => "applied",
            Self::Withdrawn => "withdrawn",
            Self::RejectedUnauthorized => "rejected_unauthorized",
            Self::RejectedExpired => "rejected_expired",
            Self::RejectedStale => "rejected_stale",
            Self::RejectedDuplicate => "rejected_duplicate",
            Self::RejectedConflict => "rejected_conflict",
            Self::RejectedUnavailable => "rejected_unavailable",
            Self::DeliveryFailed => "delivery_failed",
        }
    }

    pub fn from_result_status(status: pb::AgentApprovalResultStatus) -> Self {
        match status {
            pb::AgentApprovalResultStatus::AgentApprovalResultApplied => Self::Applied,
            pb::AgentApprovalResultStatus::AgentApprovalResultRejectedUnauthorized => {
                Self::RejectedUnauthorized
            }
            pb::AgentApprovalResultStatus::AgentApprovalResultRejectedExpired => {
                Self::RejectedExpired
            }
            pb::AgentApprovalResultStatus::AgentApprovalResultRejectedStale => {
                Self::RejectedStale
            }
            pb::AgentApprovalResultStatus::AgentApprovalResultRejectedDuplicate => {
                Self::RejectedDuplicate
            }
            pb::AgentApprovalResultStatus::AgentApprovalResultRejectedConflict => {
                Self::RejectedConflict
            }
            pb::AgentApprovalResultStatus::AgentApprovalResultRejectedUnavailable => {
                Self::RejectedUnavailable
            }
            pb::AgentApprovalResultStatus::AgentApprovalResultWithdrawn => Self::Withdrawn,
            pb::AgentApprovalResultStatus::AgentApprovalResultDeliveryFailed => {
                Self::DeliveryFailed
            }
            pb::AgentApprovalResultStatus::AgentApprovalResultUnspecified => Self::DeliveryFailed,
        }
    }

    pub fn is_terminal(self) -> bool {
        !matches!(self, Self::Pending | Self::DecisionQueued)
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ApprovalError {
    Duplicate,
    Conflict,
    Expired,
    Stale,
    Unavailable,
    Limit,
    Invalid,
}

#[derive(Debug, Clone)]
pub struct AgentApprovalEntry {
    pub request: pb::AgentApprovalRequest,
    pub peer_device_id: String,
    pub host_generation: u32,
    pub phase: ApprovalPhase,
    pub decision: Option<pb::AgentApprovalDecision>,
    pub result: Option<pb::AgentApprovalResult>,
}

#[derive(Debug, Clone, PartialEq)]
pub enum ApprovalDecisionOutcome {
    Accepted {
        request: pb::AgentApprovalRequest,
        decision: pb::AgentApprovalDecision,
        result: pb::AgentApprovalResult,
    },
    Rejected {
        result: pb::AgentApprovalResult,
    },
    Unknown,
}

#[derive(Debug, Default)]
pub struct AgentApprovalStore {
    entries: BTreeMap<String, AgentApprovalEntry>,
}

impl AgentApprovalStore {
    pub fn new() -> Self {
        Self::default()
    }

    pub fn reset(&mut self) {
        self.entries.clear();
    }

    pub fn get(&self, approval_id: &str) -> Option<&AgentApprovalEntry> {
        self.entries.get(approval_id)
    }

    pub fn entries(&self) -> impl Iterator<Item = &AgentApprovalEntry> {
        self.entries.values()
    }

    pub fn len(&self) -> usize {
        self.entries.len()
    }

    fn prune_for_capacity(&mut self) -> std::result::Result<(), ApprovalError> {
        while self.entries.len() >= MAX_PENDING_APPROVALS {
            let victim = self
                .entries
                .iter()
                .filter(|(_, entry)| entry.phase.is_terminal())
                .min_by_key(|(id, entry)| (entry.request.created_at_ms, (*id).clone()))
                .map(|(id, _)| id.clone());
            let Some(victim) = victim else {
                return Err(ApprovalError::Limit);
            };
            self.entries.remove(&victim);
        }
        Ok(())
    }

    pub fn record_host_request(
        &mut self,
        request: pb::AgentApprovalRequest,
        peer_device_id: impl Into<String>,
        host_generation: u32,
    ) -> std::result::Result<(), ApprovalError> {
        if self.entries.contains_key(&request.approval_id) {
            return Err(ApprovalError::Conflict);
        }
        self.prune_for_capacity()?;
        let approval_id = request.approval_id.clone();
        self.entries.insert(
            approval_id,
            AgentApprovalEntry {
                request,
                peer_device_id: peer_device_id.into(),
                host_generation,
                phase: ApprovalPhase::Pending,
                decision: None,
                result: None,
            },
        );
        Ok(())
    }

    pub fn record_observer_request(
        &mut self,
        request: pb::AgentApprovalRequest,
        peer_device_id: impl Into<String>,
        host_generation: u32,
        now_ms: u64,
    ) -> std::result::Result<bool, ApprovalError> {
        if request.expires_at_ms <= now_ms {
            return Err(ApprovalError::Expired);
        }
        let peer_device_id = peer_device_id.into();
        if let Some(existing) = self.entries.get(&request.approval_id) {
            if existing.request == request
                && existing.peer_device_id == peer_device_id
                && existing.host_generation == host_generation
            {
                return Ok(false);
            }
            return Err(ApprovalError::Conflict);
        }
        self.prune_for_capacity()?;
        let approval_id = request.approval_id.clone();
        self.entries.insert(
            approval_id,
            AgentApprovalEntry {
                request,
                peer_device_id,
                host_generation,
                phase: ApprovalPhase::Pending,
                decision: None,
                result: None,
            },
        );
        Ok(true)
    }

    pub fn remove_pending_request(&mut self, approval_id: &str) {
        if self
            .entries
            .get(approval_id)
            .is_some_and(|entry| entry.phase == ApprovalPhase::Pending && entry.decision.is_none())
        {
            self.entries.remove(approval_id);
        }
    }

    pub fn validate_observer_decision(
        &self,
        approval_id: &str,
        expected_revision: u64,
        choice: i32,
        idempotency_key: &str,
        now_ms: u64,
    ) -> std::result::Result<(), ApprovalError> {
        if !valid_idempotency_key(idempotency_key)
            || !matches!(
                pb::AgentApprovalChoice::try_from(choice),
                Ok(pb::AgentApprovalChoice::Approve | pb::AgentApprovalChoice::Deny)
            )
        {
            return Err(ApprovalError::Invalid);
        }
        let entry = self.entries.get(approval_id).ok_or(ApprovalError::Stale)?;
        match entry.phase {
            ApprovalPhase::Pending => {
                if now_ms >= entry.request.expires_at_ms {
                    return Err(ApprovalError::Expired);
                }
                if expected_revision != entry.request.revision {
                    return Err(ApprovalError::Stale);
                }
                Ok(())
            }
            ApprovalPhase::DecisionQueued | ApprovalPhase::Applied => {
                if entry
                    .decision
                    .as_ref()
                    .is_some_and(|decision| decision.idempotency_key == idempotency_key)
                {
                    Err(ApprovalError::Duplicate)
                } else {
                    Err(ApprovalError::Conflict)
                }
            }
            ApprovalPhase::RejectedExpired => Err(ApprovalError::Expired),
            ApprovalPhase::RejectedUnavailable | ApprovalPhase::DeliveryFailed => {
                Err(ApprovalError::Unavailable)
            }
            _ => Err(ApprovalError::Stale),
        }
    }

    pub fn queue_decision(
        &mut self,
        approval_id: &str,
        expected_revision: u64,
        choice: i32,
        idempotency_key: &str,
        decided_at_ms: u64,
        now_ms: u64,
    ) -> std::result::Result<pb::AgentApprovalDecision, ApprovalError> {
        self.validate_observer_decision(
            approval_id,
            expected_revision,
            choice,
            idempotency_key,
            now_ms,
        )?;
        let entry = self.entries.get_mut(approval_id).ok_or(ApprovalError::Stale)?;
        let decision = pb::AgentApprovalDecision {
            approval_id: approval_id.to_string(),
            expected_revision,
            choice,
            idempotency_key: idempotency_key.to_string(),
            decided_at_ms,
        };
        entry.decision = Some(decision.clone());
        entry.phase = ApprovalPhase::DecisionQueued;
        Ok(decision)
    }

    pub fn cancel_queued_decision(&mut self, approval_id: &str, idempotency_key: &str) {
        if let Some(entry) = self.entries.get_mut(approval_id) {
            if entry.phase == ApprovalPhase::DecisionQueued
                && entry
                    .decision
                    .as_ref()
                    .is_some_and(|decision| decision.idempotency_key == idempotency_key)
            {
                entry.decision = None;
                entry.phase = ApprovalPhase::Pending;
            }
        }
    }

    pub fn mark_withdrawn(&mut self, approval_id: &str, now_ms: u64) -> std::result::Result<(), ApprovalError> {
        let entry = self.entries.get_mut(approval_id).ok_or(ApprovalError::Stale)?;
        match entry.phase {
            ApprovalPhase::Pending if now_ms < entry.request.expires_at_ms => {
                entry.phase = ApprovalPhase::Withdrawn;
                Ok(())
            }
            ApprovalPhase::Pending => {
                entry.phase = ApprovalPhase::RejectedExpired;
                Err(ApprovalError::Expired)
            }
            ApprovalPhase::DecisionQueued | ApprovalPhase::Applied => Err(ApprovalError::Stale),
            ApprovalPhase::RejectedExpired => Err(ApprovalError::Expired),
            _ => Err(ApprovalError::Stale),
        }
    }

    pub fn restore_pending(&mut self, approval_id: &str) {
        if let Some(entry) = self.entries.get_mut(approval_id) {
            if entry.phase == ApprovalPhase::Withdrawn && entry.result.is_none() {
                entry.phase = ApprovalPhase::Pending;
            }
        }
    }

    fn result_for(
        approval_id: &str,
        revision: u64,
        choice: i32,
        status: pb::AgentApprovalResultStatus,
        resolved_at_ms: u64,
    ) -> pb::AgentApprovalResult {
        pb::AgentApprovalResult {
            approval_id: approval_id.to_string(),
            revision,
            choice,
            status: status as i32,
            resolved_at_ms,
        }
    }

    pub fn evaluate_incoming_decision(
        &mut self,
        decision: &pb::AgentApprovalDecision,
        peer_device_id: &str,
        host_generation: u32,
        now_ms: u64,
    ) -> ApprovalDecisionOutcome {
        if !valid_idempotency_key(&decision.idempotency_key) {
            return ApprovalDecisionOutcome::Unknown;
        }
        let Some(entry) = self.entries.get_mut(&decision.approval_id) else {
            return ApprovalDecisionOutcome::Unknown;
        };
        if entry.peer_device_id != peer_device_id || entry.host_generation != host_generation {
            let result = Self::result_for(
                &decision.approval_id,
                entry.request.revision,
                decision.choice,
                pb::AgentApprovalResultStatus::AgentApprovalResultRejectedUnauthorized,
                now_ms,
            );
            return ApprovalDecisionOutcome::Rejected { result };
        }
        match entry.phase {
            ApprovalPhase::Pending => {
                if now_ms >= entry.request.expires_at_ms {
                    entry.phase = ApprovalPhase::RejectedExpired;
                    let result = Self::result_for(
                        &decision.approval_id,
                        entry.request.revision,
                        decision.choice,
                        pb::AgentApprovalResultStatus::AgentApprovalResultRejectedExpired,
                        now_ms,
                    );
                    entry.result = Some(result.clone());
                    return ApprovalDecisionOutcome::Rejected { result };
                }
                if decision.expected_revision != entry.request.revision {
                    let result = Self::result_for(
                        &decision.approval_id,
                        entry.request.revision,
                        decision.choice,
                        pb::AgentApprovalResultStatus::AgentApprovalResultRejectedStale,
                        now_ms,
                    );
                    return ApprovalDecisionOutcome::Rejected { result };
                }
                let result = Self::result_for(
                    &decision.approval_id,
                    entry.request.revision,
                    decision.choice,
                    pb::AgentApprovalResultStatus::AgentApprovalResultApplied,
                    now_ms,
                );
                ApprovalDecisionOutcome::Accepted {
                    request: entry.request.clone(),
                    decision: decision.clone(),
                    result,
                }
            }
            ApprovalPhase::Withdrawn => ApprovalDecisionOutcome::Rejected {
                result: Self::result_for(
                    &decision.approval_id,
                    entry.request.revision,
                    decision.choice,
                    pb::AgentApprovalResultStatus::AgentApprovalResultRejectedStale,
                    now_ms,
                ),
            },
            ApprovalPhase::RejectedExpired => ApprovalDecisionOutcome::Rejected {
                result: Self::result_for(
                    &decision.approval_id,
                    entry.request.revision,
                    decision.choice,
                    pb::AgentApprovalResultStatus::AgentApprovalResultRejectedExpired,
                    now_ms,
                ),
            },
            ApprovalPhase::RejectedUnavailable | ApprovalPhase::DeliveryFailed => {
                ApprovalDecisionOutcome::Rejected {
                    result: Self::result_for(
                        &decision.approval_id,
                        entry.request.revision,
                        decision.choice,
                        pb::AgentApprovalResultStatus::AgentApprovalResultRejectedUnavailable,
                        now_ms,
                    ),
                }
            }
            _ => {
                let duplicate = entry.decision.as_ref().is_some_and(|existing| {
                    existing.idempotency_key == decision.idempotency_key
                        && existing.choice == decision.choice
                });
                let status = if duplicate {
                    pb::AgentApprovalResultStatus::AgentApprovalResultRejectedDuplicate
                } else {
                    pb::AgentApprovalResultStatus::AgentApprovalResultRejectedConflict
                };
                ApprovalDecisionOutcome::Rejected {
                    result: Self::result_for(
                        &decision.approval_id,
                        entry.request.revision,
                        decision.choice,
                        status,
                        now_ms,
                    ),
                }
            }
        }
    }

    pub fn commit_applied_decision(
        &mut self,
        decision: &pb::AgentApprovalDecision,
        now_ms: u64,
    ) -> Option<pb::AgentApprovalResult> {
        if !valid_idempotency_key(&decision.idempotency_key) {
            return None;
        }
        let entry = self.entries.get_mut(&decision.approval_id)?;
        if entry.phase != ApprovalPhase::Pending
            || now_ms >= entry.request.expires_at_ms
            || decision.expected_revision != entry.request.revision
        {
            return None;
        }
        let result = Self::result_for(
            &decision.approval_id,
            entry.request.revision,
            decision.choice,
            pb::AgentApprovalResultStatus::AgentApprovalResultApplied,
            now_ms,
        );
        entry.decision = Some(decision.clone());
        entry.result = Some(result.clone());
        entry.phase = ApprovalPhase::Applied;
        Some(result)
    }

    pub fn apply_incoming_decision(
        &mut self,
        decision: &pb::AgentApprovalDecision,
        peer_device_id: &str,
        host_generation: u32,
        now_ms: u64,
    ) -> ApprovalDecisionOutcome {
        match self.evaluate_incoming_decision(
            decision,
            peer_device_id,
            host_generation,
            now_ms,
        ) {
            ApprovalDecisionOutcome::Accepted {
                request,
                decision: accepted,
                result,
            } => {
                self.commit_applied_decision(&accepted, now_ms);
                ApprovalDecisionOutcome::Accepted {
                    request,
                    decision: accepted,
                    result,
                }
            }
            other => other,
        }
    }

    pub fn apply_incoming_result(&mut self, result: &pb::AgentApprovalResult) -> bool {
        let Ok(status) = pb::AgentApprovalResultStatus::try_from(result.status) else {
            return false;
        };
        if status == pb::AgentApprovalResultStatus::AgentApprovalResultUnspecified {
            return false;
        }
        let Some(entry) = self.entries.get_mut(&result.approval_id) else {
            return false;
        };
        if entry
            .result
            .as_ref()
            .is_some_and(|existing| {
                existing.status == pb::AgentApprovalResultStatus::AgentApprovalResultApplied as i32
                    && status != pb::AgentApprovalResultStatus::AgentApprovalResultApplied
            })
        {
            return false;
        }
        entry.phase = ApprovalPhase::from_result_status(status);
        entry.result = Some(result.clone());
        true
    }

    pub fn apply_incoming_withdraw(
        &mut self,
        withdraw: &pb::AgentApprovalWithdraw,
        now_ms: u64,
    ) -> bool {
        let Some(entry) = self.entries.get_mut(&withdraw.approval_id) else {
            return false;
        };
        match entry.phase {
            ApprovalPhase::Pending | ApprovalPhase::DecisionQueued => {
                entry.phase = ApprovalPhase::Withdrawn;
                if let Some(decision) = entry.decision.as_ref() {
                    entry.result = Some(Self::result_for(
                        &withdraw.approval_id,
                        entry.request.revision,
                        decision.choice,
                        pb::AgentApprovalResultStatus::AgentApprovalResultWithdrawn,
                        now_ms,
                    ));
                }
                true
            }
            _ => true,
        }
    }
}

fn valid_idempotency_key(value: &str) -> bool {
    (16..=80).contains(&value.len())
        && value.bytes().all(|byte| {
            byte.is_ascii_alphanumeric() || matches!(byte, b'-' | b'_' | b'.' | b':' | b'@' | b'#' | b'|')
        })
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::agent_wire::{M1_READ_ONLY_FEATURES, R8_READ_ONLY_FEATURES};
    use agent_monitor::auth::GrantRequest;

    fn observer_session() -> AgentLogicalSession {
        AgentLogicalSession {
            role: AgentRole::Observer,
            subscription_id: "sub-sequence-test".into(),
            local_device_id: "observer-test".into(),
            peer_device_id: "host-test".into(),
            host_generation: 1,
            negotiated: NegotiatedCapabilities {
                version: AGENT_PROTOCOL_VERSION,
                features: M1_READ_ONLY_FEATURES,
            },
            hello_received: false,
            hello_ack_accepted: false,
            hello_ack_sent: false,
            hello_ack_received: false,
            hello_ack_reason_code: String::new(),
            hello_ack_supported_sources: Vec::new(),
            pending_subscription: None,
            pending_approval_subscription: None,
            active_grant: None,
            active_approval_grant: None,
            next_sequence: 1,
            last_inbound_sequence: 0,
            closed: false,
        }
    }

    fn host_session() -> AgentLogicalSession {
        AgentLogicalSession {
            role: AgentRole::Host,
            subscription_id: "sub-sequence-test".into(),
            local_device_id: "host-test".into(),
            peer_device_id: "observer-test".into(),
            host_generation: 1,
            negotiated: NegotiatedCapabilities {
                version: AGENT_PROTOCOL_VERSION,
                features: M1_READ_ONLY_FEATURES,
            },
            hello_received: false,
            hello_ack_accepted: false,
            hello_ack_sent: false,
            hello_ack_received: false,
            hello_ack_reason_code: String::new(),
            hello_ack_supported_sources: Vec::new(),
            pending_subscription: None,
            pending_approval_subscription: None,
            active_grant: None,
            active_approval_grant: None,
            next_sequence: 1,
            last_inbound_sequence: 0,
            closed: false,
        }
    }

    fn subscription_request() -> pb::AgentSubscriptionRequest {
        pb::AgentSubscriptionRequest {
            device_id: "observer-test".into(),
            direction: pb::AgentDirection::HostToObserver as i32,
            purpose: pb::AgentPurpose::StatusProjection as i32,
            expected_revision: 0,
            expires_at_ms: 61_000,
            scopes: vec!["codex".into()],
            nonce: vec![1, 2, 3, 4],
        }
    }

    fn subscription_grant() -> pb::AgentSubscriptionGrant {
        pb::AgentSubscriptionGrant {
            accepted: true,
            reason_code: String::new(),
            grant_id: "grant-test".into(),
            subject_device_id: "observer-test".into(),
            issuer_device_id: "host-test".into(),
            direction: pb::AgentDirection::HostToObserver as i32,
            purpose: pb::AgentPurpose::StatusProjection as i32,
            revision: 1,
            issued_at_ms: 1_000,
            expires_at_ms: 61_000,
            scopes: vec!["codex".into()],
        }
    }

    fn issued_grant(scope: &str) -> (GrantEngine, GrantRecord) {
        let context = AuthContext {
            local_device_id: "host-test".into(),
            peer_device_id: "observer-test".into(),
            peer_paired: true,
            host_generation: 1,
            negotiated: Some(AuthNegotiatedCapabilities::m1()),
        };
        let request = GrantRequest {
            device_id: "observer-test".into(),
            direction: Direction::HostToObserver,
            purpose: Purpose::StatusProjection,
            expected_revision: 0,
            expires_at_ms: 61_000,
            scopes: vec![scope.into()],
            nonce: vec![7, 8, 9],
        };
        let mut engine = GrantEngine::new();
        let record = engine.approve(&context, &request, 1_000).unwrap();
        (engine, record)
    }

    fn snapshot_with_source(source: pb::AgentSourceKind) -> pb::AgentSnapshot {
        pb::AgentSnapshot {
            stream_id: "stream-test".into(),
            watermark: 1,
            earliest_replayable: 0,
            generated_at_ms: 2_000,
            sources: Vec::new(),
            records: vec![pb::AgentTaskProjection {
                source: source as i32,
                ..Default::default()
            }],
        }
    }

    #[test]
    fn frame_required_scopes_maps_all_thirteen_protobuf_sources() {
        use pb::agent_monitor_envelope::Frame;

        const SOURCES: [(pb::AgentSourceKind, &str); 14] = [
            (pb::AgentSourceKind::AgentSourceCodex, "codex"),
            (pb::AgentSourceKind::AgentSourceOrca, "orca"),
            (pb::AgentSourceKind::AgentSourceClaude, "claude"),
            (
                pb::AgentSourceKind::AgentSourceAntigravity,
                "antigravity",
            ),
            (pb::AgentSourceKind::AgentSourceZcode, "zcode"),
            (
                pb::AgentSourceKind::AgentSourceMinimaxCode,
                "minimax_code",
            ),
            (
                pb::AgentSourceKind::AgentSourceKimiCode,
                "kimi_code",
            ),
            (pb::AgentSourceKind::AgentSourceCursor, "cursor"),
            (
                pb::AgentSourceKind::AgentSourceDeepseekHarness,
                "deepseek_harness",
            ),
            (
                pb::AgentSourceKind::AgentSourceWorkbuddy,
                "workbuddy",
            ),
            (
                pb::AgentSourceKind::AgentSourceCodebuddy,
                "codebuddy",
            ),
            (pb::AgentSourceKind::AgentSourceTrae, "trae"),
            (pb::AgentSourceKind::AgentSourceT3Code, "t3_code"),
            (pb::AgentSourceKind::AgentSourceGemini, "gemini"),
        ];

        for &(source, wire) in &SOURCES {
            let record_frame =
                Frame::Snapshot(snapshot_with_source(source));
            assert_eq!(
                AgentLogicalSession::frame_required_scopes(&record_frame),
                vec![wire]
            );

            let health_frame = Frame::Snapshot(pb::AgentSnapshot {
                sources: vec![pb::AgentSourceHealth {
                    source: source as i32,
                    ..Default::default()
                }],
                ..Default::default()
            });
            assert_eq!(
                AgentLogicalSession::frame_required_scopes(&health_frame),
                vec![wire]
            );
        }

        let all_frame = Frame::Snapshot(pb::AgentSnapshot {
            records: SOURCES
                .iter()
                .map(|(source, _)| pb::AgentTaskProjection {
                    source: *source as i32,
                    ..Default::default()
                })
                .collect(),
            ..Default::default()
        });
        let expected: Vec<&str> = SOURCES.iter().map(|(_, wire)| *wire).collect();
        assert_eq!(
            AgentLogicalSession::frame_required_scopes(&all_frame),
            expected
        );

        let ignored = Frame::Snapshot(pb::AgentSnapshot {
            sources: vec![
                pb::AgentSourceHealth {
                    source: pb::AgentSourceKind::AgentSourceUnspecified as i32,
                    ..Default::default()
                },
                pb::AgentSourceHealth {
                    source: 99,
                    ..Default::default()
                },
            ],
            records: vec![
                pb::AgentTaskProjection {
                    source: pb::AgentSourceKind::AgentSourceUnspecified as i32,
                    ..Default::default()
                },
                pb::AgentTaskProjection {
                    source: 99,
                    ..Default::default()
                },
            ],
            ..Default::default()
        });
        assert!(AgentLogicalSession::frame_required_scopes(&ignored).is_empty());
    }

    #[test]
    fn failed_envelope_validation_does_not_consume_sequence() {
        let mut logical = observer_session();
        let invalid = logical
            .build_envelope(pb::agent_monitor_envelope::Frame::Hello(
                pb::AgentMonitorHello {
                    device_id: "observer-test".into(),
                    host_generation: 0,
                    supported_sources: vec![pb::AgentSourceKind::AgentSourceCodex as i32],
                    read_only: true,
                },
            ))
            .expect_err("zero host generation must fail validation");
        assert!(matches!(invalid, OpenUUError::Protocol(_)));

        let envelope = logical
            .build_envelope(pb::agent_monitor_envelope::Frame::Hello(
                pb::AgentMonitorHello {
                    device_id: "observer-test".into(),
                    host_generation: 1,
                    supported_sources: vec![pb::AgentSourceKind::AgentSourceCodex as i32],
                    read_only: true,
                },
            ))
            .expect("valid hello should reuse the unconsumed sequence");
        assert_eq!(envelope.sequence, 1);
        assert_eq!(envelope.frame_id, "agent-1");
        assert_eq!(logical.next_sequence, 2);
    }

    #[test]
    fn hello_ack_state_commits_only_after_outbound_send_succeeds() {
        let mut host = host_session();
        host.hello_received = true;
        let ack = pb::AgentMonitorHelloAck {
            accepted: true,
            reason_code: String::new(),
            device_id: "host-test".into(),
            host_generation: 1,
            supported_sources: vec![pb::AgentSourceKind::AgentSourceCodex as i32],
        };

        let prepared = host
            .prepare_envelope(pb::agent_monitor_envelope::Frame::HelloAck(ack))
            .expect("prepared hello ack should validate");
        assert_eq!(prepared.sequence, 1);
        assert_eq!(host.next_sequence, 1);
        assert!(!host.hello_ack_sent());
        assert!(!host.hello_ack_accepted());

        host.commit_outbound_envelope(&prepared);
        assert_eq!(host.next_sequence, 2);
        assert!(host.hello_ack_sent());
        assert!(host.hello_ack_accepted());
    }

    #[test]
    fn hello_ack_and_subscribe_request_enforce_order_and_identity() {
        let ack = pb::AgentMonitorHelloAck {
            accepted: true,
            reason_code: String::new(),
            device_id: "host-test".into(),
            host_generation: 1,
            supported_sources: vec![pb::AgentSourceKind::AgentSourceCodex as i32],
        };
        let mut host = host_session();
        assert!(
            host.build_envelope(pb::agent_monitor_envelope::Frame::HelloAck(ack.clone()))
                .is_err(),
            "host must not acknowledge before receiving hello"
        );
        host.hello_received = true;
        host.build_envelope(pb::agent_monitor_envelope::Frame::HelloAck(ack.clone()))
            .expect("accepted hello ack should succeed after hello");
        assert!(host.hello_ack_accepted());

        let mut wrong_device = ack.clone();
        wrong_device.device_id = "another-host".into();
        assert!(host
            .validate_outbound_frame(&pb::agent_monitor_envelope::Frame::HelloAck(
                wrong_device
            ))
            .is_err());
        let mut wrong_generation = ack;
        wrong_generation.host_generation = 2;
        assert!(host
            .validate_outbound_frame(&pb::agent_monitor_envelope::Frame::HelloAck(
                wrong_generation
            ))
            .is_err());

        let mut observer = observer_session();
        let request = subscription_request();
        assert!(observer
            .build_envelope(pb::agent_monitor_envelope::Frame::SubscribeRequest(
                request.clone()
            ))
            .is_err(),
            "observer must not subscribe before accepting hello ack");
        observer
            .commit_validated_inbound(&pb::AgentMonitorEnvelope {
                protocol_version: AGENT_PROTOCOL_VERSION,
                frame_id: "agent-ack-1".into(),
                sequence: 1,
                subscription_id: "sub-sequence-test".into(),
                frame: Some(pb::agent_monitor_envelope::Frame::HelloAck(
                    pb::AgentMonitorHelloAck {
                        accepted: true,
                        reason_code: String::new(),
                        device_id: "host-test".into(),
                        host_generation: 1,
                        supported_sources: vec![pb::AgentSourceKind::AgentSourceCodex as i32],
                    },
                )),
            })
            .unwrap();
        let envelope = observer
            .build_envelope(pb::agent_monitor_envelope::Frame::SubscribeRequest(
                request.clone(),
            ))
            .expect("observer may subscribe after accepted hello ack");
        assert_eq!(envelope.sequence, 1);
        let mut wrong_request = request;
        wrong_request.device_id = "host-test".into();
        assert!(observer
            .validate_outbound_frame(&pb::agent_monitor_envelope::Frame::SubscribeRequest(
                wrong_request
            ))
            .is_err());
    }

    #[test]
    fn subscription_grant_requires_pending_request_and_bound_identities() {
        let mut host = host_session();
        host.hello_received = true;
        host.hello_ack_accepted = true;
        let grant = subscription_grant();
        assert!(
            host.build_envelope(pb::agent_monitor_envelope::Frame::SubscriptionGrant(
                grant.clone()
            ))
            .is_err(),
            "host must not issue a grant without a pending request"
        );
        host.pending_subscription = Some(subscription_request());
        host.build_envelope(pb::agent_monitor_envelope::Frame::SubscriptionGrant(
            grant.clone(),
        ))
        .expect("host may issue a grant for the pending request");

        let mut wrong_subject = grant.clone();
        wrong_subject.subject_device_id = "someone-else".into();
        assert!(host
            .validate_outbound_frame(&pb::agent_monitor_envelope::Frame::SubscriptionGrant(
                wrong_subject
            ))
            .is_err());
        let mut wrong_issuer = grant;
        wrong_issuer.issuer_device_id = "another-host".into();
        assert!(host
            .validate_outbound_frame(&pb::agent_monitor_envelope::Frame::SubscriptionGrant(
                wrong_issuer
            ))
            .is_err());

        let (_, record) = issued_grant("codex");
        let mut observer = observer_session();
        observer.install_grant(&record).unwrap();
        let mut wrong_generation = record.clone();
        wrong_generation.host_generation = 2;
        assert!(observer_session().install_grant(&wrong_generation).is_err());
        let mut wrong_identity = record;
        wrong_identity.issuer_device_id = "other-host".into();
        assert!(observer_session().install_grant(&wrong_identity).is_err());
    }

    #[test]
    fn grant_authorization_enforces_scope_expiry_and_revocation() {
        let (mut engine, record) = issued_grant("codex");
        let mut observer = observer_session();
        observer.install_grant(&record).unwrap();
        let mut host = host_session();
        host.install_grant(&record).unwrap();

        let codex_snapshot = snapshot_with_source(pb::AgentSourceKind::AgentSourceCodex);
        let orca_snapshot = snapshot_with_source(pb::AgentSourceKind::AgentSourceOrca);
        assert!(observer
            .authorize_frame(
                &engine,
                &pb::agent_monitor_envelope::Frame::Snapshot(codex_snapshot.clone()),
                2_000
            )
            .is_ok());
        assert!(host
            .authorize_frame(
                &engine,
                &pb::agent_monitor_envelope::Frame::Snapshot(codex_snapshot.clone()),
                2_000
            )
            .is_ok());
        assert_eq!(
            observer
                .authorize_frame(
                    &engine,
                    &pb::agent_monitor_envelope::Frame::Snapshot(orca_snapshot.clone()),
                    2_000
                )
                .unwrap_err(),
            AuthError::Unauthorized
        );
        assert_eq!(
            observer
                .authorize_frame(
                    &engine,
                    &pb::agent_monitor_envelope::Frame::Snapshot(codex_snapshot.clone()),
                    61_000
                )
                .unwrap_err(),
            AuthError::Expired
        );

        engine
            .revoke(&record.grant_id, record.revision, 3_000, "test_revoke")
            .unwrap();
        assert_eq!(
            observer
                .authorize_frame(
                    &engine,
                    &pb::agent_monitor_envelope::Frame::Snapshot(codex_snapshot),
                    4_000
                )
                .unwrap_err(),
            AuthError::Revoked
        );
        assert!(observer
            .authorize_frame(
                &engine,
                &pb::agent_monitor_envelope::Frame::Snapshot(orca_snapshot),
                4_000
            )
            .is_err());

        use crate::agent_auth::{AgentGrantStore, QueuedFrameAuth};
        let mut queued_host = host_session();
        let mut store = AgentGrantStore::new(None);
        let broad_request = GrantRequest {
            device_id: "observer-test".into(),
            direction: Direction::HostToObserver,
            purpose: Purpose::StatusProjection,
            expected_revision: 0,
            expires_at_ms: 61_000,
            scopes: vec!["status.read".into()],
            nonce: vec![9; 16],
        };
        let broad = store
            .approve(&queued_host.auth_context(), &broad_request, 1_000)
            .unwrap();
        queued_host.install_grant(&broad).unwrap();
        let orca_frame =
            pb::agent_monitor_envelope::Frame::Snapshot(snapshot_with_source(
                pb::AgentSourceKind::AgentSourceOrca,
            ));
        assert_eq!(
            store
                .queued_frame_auth(&queued_host, &orca_frame, 2_000)
                .unwrap(),
            QueuedFrameAuth::Send
        );
        let mut narrow_request = broad_request;
        narrow_request.expected_revision = 1;
        narrow_request.scopes = vec!["codex".into()];
        let narrow = store
            .approve(&queued_host.auth_context(), &narrow_request, 2_500)
            .unwrap();
        queued_host.install_grant(&narrow).unwrap();
        assert_eq!(
            store
                .queued_frame_auth(&queued_host, &orca_frame, 3_000)
                .unwrap(),
            QueuedFrameAuth::Skip
        );
        let codex_frame =
            pb::agent_monitor_envelope::Frame::Snapshot(snapshot_with_source(
                pb::AgentSourceKind::AgentSourceCodex,
            ));
        assert_eq!(
            store
                .queued_frame_auth(&queued_host, &codex_frame, 3_000)
                .unwrap(),
            QueuedFrameAuth::Send
        );
        store
            .revoke(&narrow.grant_id, narrow.revision, 4_000, "test_revoke")
            .unwrap();
        assert_eq!(
            store
                .queued_frame_auth(&queued_host, &codex_frame, 4_500)
                .unwrap(),
            QueuedFrameAuth::StopSession
        );
    }

    fn native_request_projection() -> pb::AgentApprovalRequest {
        pb::AgentApprovalRequest {
            approval_id: "approval-1".into(),
            task_id: "task-1".into(),
            turn_id: "turn-1".into(),
            item_id: "item-1".into(),
            kind: pb::AgentApprovalKind::Command as i32,
            title: "Run tests".into(),
            detail: "cargo test --lib".into(),
            revision: 1,
            created_at_ms: 1_000,
            expires_at_ms: 61_000,
        }
    }

    fn native_decision(
        approval_id: &str,
        key: &str,
        choice: pb::AgentApprovalChoice,
    ) -> pb::AgentApprovalDecision {
        pb::AgentApprovalDecision {
            approval_id: approval_id.into(),
            expected_revision: 1,
            choice: choice as i32,
            idempotency_key: key.into(),
            decided_at_ms: 2_000,
        }
    }

    #[test]
    fn approval_store_enforces_single_applied_decision_and_expiry() {
        let mut store = AgentApprovalStore::new();
        store
            .record_host_request(native_request_projection(), "observer-test", 1)
            .unwrap();

        let decision = native_decision(
            "approval-1",
            "idem-key-0000000001",
            pb::AgentApprovalChoice::Approve,
        );
        let accepted = store.apply_incoming_decision(&decision, "observer-test", 1, 2_000);
        match accepted {
            ApprovalDecisionOutcome::Accepted {
                request,
                decision,
                result,
            } => {
                assert_eq!(request.approval_id, "approval-1");
                assert_eq!(decision.choice, pb::AgentApprovalChoice::Approve as i32);
                assert_eq!(
                    result.status,
                    pb::AgentApprovalResultStatus::AgentApprovalResultApplied as i32
                );
            }
            other => panic!("expected applied decision, got {other:?}"),
        }
        assert_eq!(store.get("approval-1").unwrap().phase, ApprovalPhase::Applied);

        let duplicate = store.apply_incoming_decision(&decision, "observer-test", 1, 2_100);
        match duplicate {
            ApprovalDecisionOutcome::Rejected { result } => assert_eq!(
                result.status,
                pb::AgentApprovalResultStatus::AgentApprovalResultRejectedDuplicate as i32
            ),
            other => panic!("expected duplicate rejection, got {other:?}"),
        }
        let conflicting = native_decision(
            "approval-1",
            "idem-key-0000000002",
            pb::AgentApprovalChoice::Deny,
        );
        match store.apply_incoming_decision(&conflicting, "observer-test", 1, 2_200) {
            ApprovalDecisionOutcome::Rejected { result } => assert_eq!(
                result.status,
                pb::AgentApprovalResultStatus::AgentApprovalResultRejectedConflict as i32
            ),
            other => panic!("expected conflict rejection, got {other:?}"),
        }
        assert_eq!(store.get("approval-1").unwrap().phase, ApprovalPhase::Applied);

        let wrong_peer = native_decision(
            "approval-1",
            "idem-key-0000000003",
            pb::AgentApprovalChoice::Approve,
        );
        match store.apply_incoming_decision(&wrong_peer, "other-observer", 1, 2_300) {
            ApprovalDecisionOutcome::Rejected { result } => assert_eq!(
                result.status,
                pb::AgentApprovalResultStatus::AgentApprovalResultRejectedUnauthorized as i32
            ),
            other => panic!("expected unauthorized rejection, got {other:?}"),
        }

        let mut expired_request = native_request_projection();
        expired_request.approval_id = "approval-expired".into();
        store
            .record_host_request(expired_request, "observer-test", 1)
            .unwrap();
        let expired_decision = native_decision(
            "approval-expired",
            "idem-key-0000000004",
            pb::AgentApprovalChoice::Approve,
        );
        match store.apply_incoming_decision(&expired_decision, "observer-test", 1, 61_000) {
            ApprovalDecisionOutcome::Rejected { result } => assert_eq!(
                result.status,
                pb::AgentApprovalResultStatus::AgentApprovalResultRejectedExpired as i32
            ),
            other => panic!("expected expiry rejection, got {other:?}"),
        }

        let mut withdrawn_request = native_request_projection();
        withdrawn_request.approval_id = "approval-withdrawn".into();
        store
            .record_host_request(withdrawn_request, "observer-test", 1)
            .unwrap();
        store.mark_withdrawn("approval-withdrawn", 1_100).unwrap();
        let withdrawn_decision = native_decision(
            "approval-withdrawn",
            "idem-key-0000000005",
            pb::AgentApprovalChoice::Approve,
        );
        match store.apply_incoming_decision(&withdrawn_decision, "observer-test", 1, 1_200) {
            ApprovalDecisionOutcome::Rejected { result } => assert_eq!(
                result.status,
                pb::AgentApprovalResultStatus::AgentApprovalResultRejectedStale as i32
            ),
            other => panic!("expected stale rejection, got {other:?}"),
        }
        assert_eq!(
            store.get("approval-withdrawn").unwrap().phase,
            ApprovalPhase::Withdrawn
        );

        store.reset();
        assert_eq!(store.len(), 0);
        assert!(matches!(
            store.apply_incoming_decision(&decision, "observer-test", 1, 2_400),
            ApprovalDecisionOutcome::Unknown
        ));
    }

    #[test]
    fn approval_store_stages_host_resolution_until_commit() {
        let mut store = AgentApprovalStore::new();
        store
            .record_host_request(native_request_projection(), "observer-test", 1)
            .unwrap();
        let decision = native_decision(
            "approval-1",
            "idem-key-0000000001",
            pb::AgentApprovalChoice::Approve,
        );
        assert!(matches!(
            store.evaluate_incoming_decision(&decision, "observer-test", 1, 2_000),
            ApprovalDecisionOutcome::Accepted { .. }
        ));
        assert_eq!(store.get("approval-1").unwrap().phase, ApprovalPhase::Pending);
        assert!(store.get("approval-1").unwrap().result.is_none());

        let applied = store
            .commit_applied_decision(&decision, 2_000)
            .expect("pending decision must commit");
        assert_eq!(
            applied.status,
            pb::AgentApprovalResultStatus::AgentApprovalResultApplied as i32
        );
        assert_eq!(store.get("approval-1").unwrap().phase, ApprovalPhase::Applied);
        assert!(store.commit_applied_decision(&decision, 2_100).is_none());

        let mut expiring = native_request_projection();
        expiring.approval_id = "approval-expiring".into();
        store
            .record_host_request(expiring, "observer-test", 1)
            .unwrap();
        let expiring_decision = native_decision(
            "approval-expiring",
            "idem-key-0000000002",
            pb::AgentApprovalChoice::Approve,
        );
        assert!(matches!(
            store.evaluate_incoming_decision(
                &expiring_decision,
                "observer-test",
                1,
                2_000
            ),
            ApprovalDecisionOutcome::Accepted { .. }
        ));
        assert!(
            store
                .commit_applied_decision(&expiring_decision, 61_000)
                .is_none(),
            "a decision cannot commit after the request expiry"
        );
        assert_eq!(
            store.get("approval-expiring").unwrap().phase,
            ApprovalPhase::Pending
        );
    }

    #[test]
    fn observer_decision_is_single_use_and_validated_against_request() {
        let mut store = AgentApprovalStore::new();
        assert!(store
            .record_observer_request(native_request_projection(), "host-test", 1, 1_100)
            .unwrap());
        assert!(!store
            .record_observer_request(native_request_projection(), "host-test", 1, 1_200)
            .unwrap());
        assert_eq!(
            store.validate_observer_decision(
                "approval-1",
                1,
                pb::AgentApprovalChoice::Approve as i32,
                "idem-key-0000000001",
                2_000
            ),
            Ok(())
        );
        assert_eq!(
            store.validate_observer_decision(
                "approval-1",
                2,
                pb::AgentApprovalChoice::Approve as i32,
                "idem-key-0000000001",
                2_000
            ),
            Err(ApprovalError::Stale)
        );
        assert_eq!(
            store.queue_decision(
                "approval-1",
                1,
                pb::AgentApprovalChoice::Approve as i32,
                "short",
                2_000,
                2_000
            ),
            Err(ApprovalError::Invalid)
        );
        let decision = store
            .queue_decision(
                "approval-1",
                1,
                pb::AgentApprovalChoice::Approve as i32,
                "idem-key-0000000001",
                2_000,
                2_000,
            )
            .unwrap();
        assert_eq!(decision.expected_revision, 1);
        assert_eq!(
            store.validate_observer_decision(
                "approval-1",
                1,
                pb::AgentApprovalChoice::Approve as i32,
                "idem-key-0000000001",
                2_100
            ),
            Err(ApprovalError::Duplicate)
        );
        store.cancel_queued_decision("approval-1", "idem-key-0000000001");
        assert_eq!(store.get("approval-1").unwrap().phase, ApprovalPhase::Pending);
        store
            .queue_decision(
                "approval-1",
                1,
                pb::AgentApprovalChoice::Deny as i32,
                "idem-key-0000000002",
                3_000,
                3_000,
            )
            .unwrap();
        assert_eq!(store.get("approval-1").unwrap().phase, ApprovalPhase::DecisionQueued);

        let mut expired_request = native_request_projection();
        expired_request.approval_id = "approval-expired".into();
        store
            .record_observer_request(expired_request, "host-test", 1, 1_100)
            .unwrap();
        assert_eq!(
            store.queue_decision(
                "approval-expired",
                1,
                pb::AgentApprovalChoice::Approve as i32,
                "idem-key-0000000003",
                61_000,
                61_000
            ),
            Err(ApprovalError::Expired)
        );

        let withdraw = pb::AgentApprovalWithdraw {
            approval_id: "approval-1".into(),
            revision: 1,
            reason_code: "user_withdrawn".into(),
        };
        assert!(store.apply_incoming_withdraw(&withdraw, 4_000));
        assert_eq!(store.get("approval-1").unwrap().phase, ApprovalPhase::Withdrawn);
    }

    #[test]
    fn withdrawn_host_request_can_restore_pending_after_enqueue_failure() {
        let mut store = AgentApprovalStore::new();
        store
            .record_host_request(native_request_projection(), "observer-test", 1)
            .unwrap();
        store.mark_withdrawn("approval-1", 2_000).unwrap();
        assert_eq!(store.get("approval-1").unwrap().phase, ApprovalPhase::Withdrawn);
        store.restore_pending("approval-1");
        assert_eq!(store.get("approval-1").unwrap().phase, ApprovalPhase::Pending);

        let decision = native_decision(
            "approval-1",
            "idem-key-0000000010",
            pb::AgentApprovalChoice::Approve,
        );
        assert!(matches!(
            store.evaluate_incoming_decision(&decision, "observer-test", 1, 2_100),
            ApprovalDecisionOutcome::Accepted { .. }
        ));
        let applied = store.commit_applied_decision(&decision, 2_100).unwrap();
        assert_eq!(applied.revision, 1);
        store.restore_pending("approval-1");
        assert_eq!(store.get("approval-1").unwrap().phase, ApprovalPhase::Applied);
    }

    #[test]
    fn host_and_observer_hold_separate_projection_and_approval_grants() {
        let features = R8_READ_ONLY_FEATURES;
        let context = AuthContext {
            local_device_id: "host-test".into(),
            peer_device_id: "observer-test".into(),
            peer_paired: true,
            host_generation: 1,
            negotiated: Some(AuthNegotiatedCapabilities {
                version: AGENT_PROTOCOL_VERSION,
                features,
            }),
        };
        let mut engine = GrantEngine::new();
        let status_request = GrantRequest {
            device_id: "observer-test".into(),
            direction: Direction::HostToObserver,
            purpose: Purpose::StatusProjection,
            expected_revision: 0,
            expires_at_ms: 61_000,
            scopes: vec!["codex".into(), METADATA_READ_SCOPE.into()],
            nonce: vec![1; 16],
        };
        let status_grant = engine.approve(&context, &status_request, 1_000).unwrap();
        let native_request = GrantRequest {
            device_id: "observer-test".into(),
            direction: Direction::ObserverToHost,
            purpose: Purpose::NativeAction,
            expected_revision: 0,
            expires_at_ms: 61_000,
            scopes: vec![APPROVAL_DECIDE_SCOPE.into(), APPROVAL_READ_SCOPE.into()],
            nonce: vec![2; 16],
        };
        let native_grant = engine.approve(&context, &native_request, 1_000).unwrap();

        let mut host = host_session();
        host.negotiated.features = features;
        host.install_grant(&status_grant).unwrap();
        host.install_grant(&native_grant).unwrap();
        assert_eq!(
            host.active_grant().map(|grant| grant.grant_id.as_str()),
            Some(status_grant.grant_id.as_str())
        );
        assert_eq!(
            host.active_approval_grant()
                .map(|grant| grant.grant_id.as_str()),
            Some(native_grant.grant_id.as_str())
        );

        let mut observer = observer_session();
        observer.negotiated.features = features;
        observer.install_grant(&status_grant).unwrap();
        observer.install_grant(&native_grant).unwrap();

        let snapshot = pb::agent_monitor_envelope::Frame::Snapshot(pb::AgentSnapshot {
            stream_id: "stream-1".into(),
            watermark: 1,
            earliest_replayable: 0,
            generated_at_ms: 2_000,
            sources: Vec::new(),
            records: vec![pb::AgentTaskProjection {
                task_id: "task-1".into(),
                canonical_session_id: "session-1".into(),
                turn_id: "turn-1".into(),
                source: pb::AgentSourceKind::AgentSourceCodex as i32,
                host_alias: "host".into(),
                project_alias: "project".into(),
                session_alias: "session".into(),
                phase: pb::AgentPhase::Running as i32,
                wait_reason: pb::AgentWaitReason::AgentWaitUnspecified as i32,
                confidence: pb::AgentConfidence::Confirmed as i32,
                coverage: "live".into(),
                observed_at_ms: 2_000,
                updated_at_ms: 2_000,
                last_progress_at_ms: 2_000,
                actionable: false,
                stale: false,
                project_label: "OpenUU".into(),
                task_label: "Approval tests".into(),
            }],
        });
        assert!(observer.authorize_frame(&engine, &snapshot, 2_000).is_ok());
        assert!(host.authorize_frame(&engine, &snapshot, 2_000).is_ok());

        let decision_frame =
            pb::agent_monitor_envelope::Frame::ApprovalDecision(native_decision(
                "approval-1",
                "idem-key-0000000001",
                pb::AgentApprovalChoice::Approve,
            ));
        assert!(observer
            .authorize_frame(&engine, &decision_frame, 2_000)
            .is_ok());
        assert!(host
            .authorize_frame(&engine, &decision_frame, 2_000)
            .is_ok());

        let mut missing_metadata = engine.clone();
        let renewed = missing_metadata
            .approve(
                &context,
                &GrantRequest {
                    expected_revision: 1,
                    scopes: vec!["codex".into()],
                    nonce: vec![3; 16],
                    ..status_request.clone()
                },
                1_100,
            )
            .unwrap();
        observer.install_grant(&renewed).unwrap();
        assert_eq!(
            observer.authorize_frame(&missing_metadata, &snapshot, 2_000),
            Err(AuthError::Unauthorized)
        );

        let mut old_host = host_session();
        assert!(old_host.install_grant(&native_grant).is_err());
    }
}
