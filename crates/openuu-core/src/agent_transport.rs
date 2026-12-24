//! Agent Monitor logical session state machine.
//!
//! This layer enforces the wire and session-binding contract: negotiated
//! version and feature bits, per-role frame direction, non-empty bound
//! subscription ids, authenticated peer identity and host-generation
//! agreement, handshake ordering, and strictly increasing inbound sequence
//! numbers. Every data frame is additionally checked against the real
//! `agent-monitor` `GrantEngine` for the local role (issuer for Host,
//! subject for Observer).

use std::collections::BTreeSet;

use agent_monitor::auth::{
    AuthContext, AuthError, Direction, GrantEngine, GrantRecord, GrantStatus,
    NegotiatedCapabilities as AuthNegotiatedCapabilities, Purpose, STATUS_READ_SCOPE,
};
use agent_monitor::model::SourceKind;

use crate::agent_wire::{
    subscription_id_is_valid, validate_agent_envelope, validate_frame_features,
    wrap_agent_envelope, NegotiatedCapabilities, AGENT_PROTOCOL_VERSION,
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
    active_grant: Option<ActiveAgentGrant>,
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
            active_grant: None,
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
            active_grant: None,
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

    pub fn active_grant(&self) -> Option<&ActiveAgentGrant> {
        self.active_grant.as_ref()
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
        if record.direction != Direction::HostToObserver
            || record.purpose != Purpose::StatusProjection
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
        self.active_grant = Some(ActiveAgentGrant {
            grant_id: record.grant_id.clone(),
            revision: record.revision,
        });
        Ok(())
    }

    pub fn clear_pending_subscription(&mut self) {
        self.pending_subscription = None;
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
        )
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
        let active = self.active_grant.as_ref().ok_or(AuthError::Unauthorized)?;
        let record = engine
            .get(&active.grant_id)
            .ok_or(AuthError::Unauthorized)?;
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
        let mut sources = BTreeSet::new();
        let mut requires_status_read = false;
        let mut push_source = |source: i32| {
            if let Ok(kind) = pb::AgentSourceKind::try_from(source) {
                let mapped = match kind {
                    pb::AgentSourceKind::AgentSourceCodex => Some(SourceKind::Codex),
                    pb::AgentSourceKind::AgentSourceOrca => Some(SourceKind::Orca),
                    pb::AgentSourceKind::AgentSourceClaude => Some(SourceKind::Claude),
                    pb::AgentSourceKind::AgentSourceAntigravity => Some(SourceKind::Antigravity),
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
                }
            }
            Frame::Delta(delta) => {
                for source in &delta.sources {
                    push_source(source.source);
                }
                for record in &delta.upserted {
                    push_source(record.source);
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
                if self.pending_subscription.is_none() {
                    return Err(OpenUUError::Protocol(
                        "Agent Monitor subscription grant requires a pending request".into(),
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
                if self.active_grant.is_none() {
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
                if self.active_grant.is_none() {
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
                self.pending_subscription = Some(request.clone());
            }
            _ => {}
        }
        self.last_inbound_sequence = envelope.sequence;
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::agent_wire::M1_READ_ONLY_FEATURES;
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
            active_grant: None,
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
            active_grant: None,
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
}
