use std::collections::BTreeMap;

use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use thiserror::Error;

use crate::model::{SourceKind, MAX_ID_LEN, MAX_SCOPES};

pub const AGENT_PROTOCOL_VERSION: u32 = 1;
pub const FEATURE_READ_ONLY_PROJECTION: u32 = 1 << 0;
pub const FEATURE_SNAPSHOT: u32 = 1 << 1;
pub const FEATURE_DELTA_ACK: u32 = 1 << 2;
pub const FEATURE_REVOKE: u32 = 1 << 3;
pub const FEATURE_SAFE_METADATA: u32 = 1 << 6;
pub const FEATURE_APPROVAL_BRIDGE: u32 = 1 << 7;
pub const M1_READ_ONLY_FEATURES: u32 = FEATURE_READ_ONLY_PROJECTION
    | FEATURE_SNAPSHOT
    | FEATURE_DELTA_ACK
    | FEATURE_REVOKE;
pub const STATUS_READ_SCOPE: &str = "status.read";
pub const METADATA_READ_SCOPE: &str = "metadata.read";
pub const APPROVAL_READ_SCOPE: &str = "approval.read";
pub const APPROVAL_DECIDE_SCOPE: &str = "approval.decide";
pub const MAX_GRANT_TTL_MS: u64 = 24 * 60 * 60 * 1_000;
pub const MAX_APPROVAL_TTL_MS: u64 = 5 * 60 * 1_000;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum Direction {
    HostToObserver,
    ObserverToHost,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum Purpose {
    StatusProjection,
    NativeAction,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct NegotiatedCapabilities {
    pub version: u32,
    pub features: u32,
}

impl NegotiatedCapabilities {
    pub fn m1() -> Self {
        Self {
            version: AGENT_PROTOCOL_VERSION,
            features: M1_READ_ONLY_FEATURES,
        }
    }

    pub fn supports_read_only_projection(self) -> bool {
        self.version == AGENT_PROTOCOL_VERSION
            && (self.features & FEATURE_READ_ONLY_PROJECTION) != 0
            && (self.features & FEATURE_SNAPSHOT) != 0
            && (self.features & FEATURE_DELTA_ACK) != 0
    }

    pub fn supports_approval_bridge(self) -> bool {
        self.supports_read_only_projection()
            && (self.features & FEATURE_APPROVAL_BRIDGE) != 0
    }

    pub fn supports_safe_metadata(self) -> bool {
        self.supports_read_only_projection()
            && (self.features & FEATURE_SAFE_METADATA) != 0
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct AuthContext {
    pub local_device_id: String,
    pub peer_device_id: String,
    pub peer_paired: bool,
    pub host_generation: u32,
    pub negotiated: Option<NegotiatedCapabilities>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct GrantRequest {
    pub device_id: String,
    pub direction: Direction,
    pub purpose: Purpose,
    pub expected_revision: u32,
    pub expires_at_ms: u64,
    pub scopes: Vec<String>,
    pub nonce: Vec<u8>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum GrantStatus {
    Active,
    Revoked,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct GrantRecord {
    pub grant_id: String,
    pub subject_device_id: String,
    pub issuer_device_id: String,
    pub direction: Direction,
    pub purpose: Purpose,
    pub revision: u32,
    pub issued_at_ms: u64,
    pub expires_at_ms: u64,
    pub scopes: Vec<String>,
    pub status: GrantStatus,
    pub revoked_at_ms: Option<u64>,
    pub revoke_reason: Option<String>,
    pub host_generation: u32,
}

impl GrantRecord {
    pub fn is_expired(&self, now_ms: u64) -> bool {
        now_ms >= self.expires_at_ms
    }

    pub fn is_active(&self, now_ms: u64) -> bool {
        self.status == GrantStatus::Active && !self.is_expired(now_ms)
    }
}

#[derive(Debug, Clone, Error, PartialEq, Eq)]
pub enum AuthError {
    #[error("peer is not paired")]
    Unpaired,
    #[error("peer does not support Agent Monitor v1")]
    OldPeer,
    #[error("unsupported Agent Monitor protocol version")]
    UnsupportedVersion,
    #[error("monitor purpose is not allowed")]
    UnauthorizedPurpose,
    #[error("monitor direction is not allowed")]
    UnauthorizedDirection,
    #[error("subscription is not authorized")]
    Unauthorized,
    #[error("grant revision conflicts with current state")]
    RevisionConflict,
    #[error("grant revision rolled back")]
    RevisionRollback,
    #[error("grant has been revoked")]
    Revoked,
    #[error("grant has expired")]
    Expired,
    #[error("grant was issued for another host generation")]
    HostGenerationChanged,
    #[error("subscription scopes are invalid")]
    InvalidScope,
    #[error("subscription lifetime is invalid")]
    InvalidLifetime,
    #[error("request identity is invalid")]
    InvalidIdentity,
}

#[derive(Debug, Clone, Default)]
pub struct GrantEngine {
    grants: BTreeMap<String, GrantRecord>,
}

impl GrantEngine {
    pub fn new() -> Self {
        Self::default()
    }

    pub fn from_records(records: impl IntoIterator<Item = GrantRecord>) -> Result<Self, AuthError> {
        let mut grants = BTreeMap::new();
        for record in records {
            validate_record(&record)?;
            if grants.insert(record.grant_id.clone(), record).is_some() {
                return Err(AuthError::InvalidIdentity);
            }
        }
        Ok(Self { grants })
    }

    pub fn records(&self) -> impl Iterator<Item = &GrantRecord> {
        self.grants.values()
    }

    pub fn get(&self, grant_id: &str) -> Option<&GrantRecord> {
        self.grants.get(grant_id)
    }

    pub fn grant_for_subject(
        &self,
        issuer_device_id: &str,
        subject_device_id: &str,
        purpose: Purpose,
    ) -> Option<&GrantRecord> {
        self.grants.values().find(|record| {
            record.issuer_device_id == issuer_device_id
                && record.subject_device_id == subject_device_id
                && record.purpose == purpose
        })
    }

    pub fn approve(
        &mut self,
        context: &AuthContext,
        request: &GrantRequest,
        issued_at_ms: u64,
    ) -> Result<GrantRecord, AuthError> {
        self.validate_context_for_purpose(context, request.purpose)?;
        if request.device_id != context.peer_device_id {
            return Err(AuthError::Unauthorized);
        }
        match request.purpose {
            Purpose::StatusProjection => {
                if request.direction != Direction::HostToObserver {
                    return Err(AuthError::UnauthorizedDirection);
                }
            }
            Purpose::NativeAction => {
                if request.direction != Direction::ObserverToHost {
                    return Err(AuthError::UnauthorizedDirection);
                }
            }
        }
        if request.nonce.is_empty() || request.nonce.len() > 64 {
            return Err(AuthError::InvalidIdentity);
        }
        if request.expires_at_ms <= issued_at_ms
            || request.expires_at_ms - issued_at_ms > MAX_GRANT_TTL_MS
        {
            return Err(AuthError::InvalidLifetime);
        }
        let scopes = normalize_scopes(&request.scopes, request.purpose)?;
        if request.purpose == Purpose::StatusProjection
            && scopes.iter().any(|scope| scope == METADATA_READ_SCOPE)
            && !context
                .negotiated
                .is_some_and(NegotiatedCapabilities::supports_safe_metadata)
        {
            return Err(AuthError::UnauthorizedPurpose);
        }
        let grant_id = grant_id_for(
            &context.local_device_id,
            &context.peer_device_id,
            request.purpose,
        );
        let existing = self.grants.get(&grant_id);
        if let Some(record) = existing {
            if record.status == GrantStatus::Revoked {
                return Err(AuthError::Revoked);
            }
            if request.expected_revision != record.revision {
                return Err(if request.expected_revision < record.revision {
                    AuthError::RevisionRollback
                } else {
                    AuthError::RevisionConflict
                });
            }
            if record.host_generation != context.host_generation {
                return Err(AuthError::HostGenerationChanged);
            }
        } else if request.expected_revision != 0 {
            return Err(AuthError::RevisionConflict);
        }
        let revision = existing.map_or(1, |record| record.revision.saturating_add(1));
        if revision == 0 {
            return Err(AuthError::RevisionConflict);
        }
        let record = GrantRecord {
            grant_id: grant_id.clone(),
            subject_device_id: context.peer_device_id.clone(),
            issuer_device_id: context.local_device_id.clone(),
            direction: request.direction,
            purpose: request.purpose,
            revision,
            issued_at_ms,
            expires_at_ms: request.expires_at_ms,
            scopes,
            status: GrantStatus::Active,
            revoked_at_ms: None,
            revoke_reason: None,
            host_generation: context.host_generation,
        };
        validate_record(&record)?;
        self.grants.insert(grant_id, record.clone());
        Ok(record)
    }

    pub fn revoke(
        &mut self,
        grant_id: &str,
        expected_revision: u32,
        now_ms: u64,
        reason: &str,
    ) -> Result<GrantRecord, AuthError> {
        if reason.is_empty() || reason.len() > 64 || !reason.bytes().all(|byte| {
            byte.is_ascii_alphanumeric() || matches!(byte, b'_' | b'-' | b'.' | b':')
        }) {
            return Err(AuthError::InvalidIdentity);
        }
        let record = self
            .grants
            .get_mut(grant_id)
            .ok_or(AuthError::Unauthorized)?;
        if record.status == GrantStatus::Revoked {
            return Err(AuthError::Revoked);
        }
        if expected_revision != record.revision {
            return Err(if expected_revision < record.revision {
                AuthError::RevisionRollback
            } else {
                AuthError::RevisionConflict
            });
        }
        if now_ms >= record.expires_at_ms {
            return Err(AuthError::Expired);
        }
        record.revision = record.revision.saturating_add(1);
        record.status = GrantStatus::Revoked;
        record.revoked_at_ms = Some(now_ms);
        record.revoke_reason = Some(reason.to_string());
        Ok(record.clone())
    }

    pub fn authorize(
        &self,
        grant_id: &str,
        presented_revision: u32,
        context: &AuthContext,
        required_scope: &str,
        now_ms: u64,
    ) -> Result<&GrantRecord, AuthError> {
        self.authorize_with_perspective(
            grant_id,
            presented_revision,
            context,
            required_scope,
            now_ms,
            AuthorizationPerspective::Issuer,
        )
    }

    pub fn authorize_subject(
        &self,
        grant_id: &str,
        presented_revision: u32,
        context: &AuthContext,
        required_scope: &str,
        now_ms: u64,
    ) -> Result<&GrantRecord, AuthError> {
        self.authorize_with_perspective(
            grant_id,
            presented_revision,
            context,
            required_scope,
            now_ms,
            AuthorizationPerspective::Subject,
        )
    }

    pub fn validate_received_grant(
        record: &GrantRecord,
        context: &AuthContext,
        now_ms: u64,
    ) -> Result<(), AuthError> {
        validate_record(record)?;
        if record.expires_at_ms.saturating_sub(record.issued_at_ms) > MAX_GRANT_TTL_MS {
            return Err(AuthError::InvalidLifetime);
        }
        validate_authorization_context_for_purpose(context, record.purpose)?;
        if record.subject_device_id != context.local_device_id
            || record.issuer_device_id != context.peer_device_id
        {
            return Err(AuthError::Unauthorized);
        }
        validate_record_access(record, context, now_ms)?;
        let expected_grant_id =
            grant_id_for(&record.issuer_device_id, &record.subject_device_id, record.purpose);
        if record.grant_id != expected_grant_id {
            return Err(AuthError::InvalidIdentity);
        }
        Ok(())
    }

    fn authorize_with_perspective(
        &self,
        grant_id: &str,
        presented_revision: u32,
        context: &AuthContext,
        required_scope: &str,
        now_ms: u64,
        perspective: AuthorizationPerspective,
    ) -> Result<&GrantRecord, AuthError> {
        validate_authorization_context(context)?;
        let record = self
            .grants
            .get(grant_id)
            .ok_or(AuthError::Unauthorized)?;
        let identity_matches = match perspective {
            AuthorizationPerspective::Issuer => {
                record.subject_device_id == context.peer_device_id
                    && record.issuer_device_id == context.local_device_id
            }
            AuthorizationPerspective::Subject => {
                record.subject_device_id == context.local_device_id
                    && record.issuer_device_id == context.peer_device_id
            }
        };
        if !identity_matches {
            return Err(AuthError::Unauthorized);
        }
        validate_record_access(record, context, now_ms)?;
        if presented_revision < record.revision {
            return Err(AuthError::RevisionRollback);
        }
        if presented_revision > record.revision {
            return Err(AuthError::RevisionConflict);
        }
        if !scope_allows(record, required_scope) {
            return Err(AuthError::Unauthorized);
        }
        Ok(record)
    }

    pub fn scope_allows_source(record: &GrantRecord, source: SourceKind) -> bool {
        scope_allows(record, source.scope())
    }

    fn validate_context_for_purpose(
        &self,
        context: &AuthContext,
        purpose: Purpose,
    ) -> Result<(), AuthError> {
        validate_identity(&context.local_device_id)?;
        validate_identity(&context.peer_device_id)?;
        if !context.peer_paired {
            return Err(AuthError::Unpaired);
        }
        if context.host_generation == 0 {
            return Err(AuthError::InvalidIdentity);
        }
        let negotiated = context.negotiated.ok_or(AuthError::OldPeer)?;
        if negotiated.version != AGENT_PROTOCOL_VERSION {
            return Err(AuthError::UnsupportedVersion);
        }
        if !negotiated.supports_read_only_projection() {
            return Err(AuthError::OldPeer);
        }
        if purpose == Purpose::NativeAction && !negotiated.supports_approval_bridge() {
            return Err(AuthError::UnauthorizedPurpose);
        }
        Ok(())
    }
}

fn validate_identity(value: &str) -> Result<(), AuthError> {
    if value.is_empty()
        || value.len() > MAX_ID_LEN
        || !value.bytes().all(|byte| {
            byte.is_ascii_alphanumeric() || matches!(byte, b'-' | b'_' | b'.' | b':' | b'@')
        })
    {
        return Err(AuthError::InvalidIdentity);
    }
    Ok(())
}

#[derive(Clone, Copy)]
enum AuthorizationPerspective {
    Issuer,
    Subject,
}

fn validate_authorization_context(context: &AuthContext) -> Result<(), AuthError> {
    validate_authorization_context_for_purpose(context, Purpose::StatusProjection)
}

fn validate_authorization_context_for_purpose(
    context: &AuthContext,
    purpose: Purpose,
) -> Result<(), AuthError> {
    if !context.peer_paired {
        return Err(AuthError::Unpaired);
    }
    let negotiated = context.negotiated.ok_or(AuthError::OldPeer)?;
    if negotiated.version != AGENT_PROTOCOL_VERSION {
        return Err(AuthError::UnsupportedVersion);
    }
    if !negotiated.supports_read_only_projection() {
        return Err(AuthError::OldPeer);
    }
    if purpose == Purpose::NativeAction && !negotiated.supports_approval_bridge() {
        return Err(AuthError::UnauthorizedPurpose);
    }
    Ok(())
}

fn validate_record_access(
    record: &GrantRecord,
    context: &AuthContext,
    now_ms: u64,
) -> Result<(), AuthError> {
    validate_authorization_context_for_purpose(context, record.purpose)?;
    match record.purpose {
        Purpose::StatusProjection => {
            if record.direction != Direction::HostToObserver {
                return Err(AuthError::UnauthorizedDirection);
            }
            if record.scopes.iter().any(|scope| scope == METADATA_READ_SCOPE)
                && !context
                    .negotiated
                    .is_some_and(NegotiatedCapabilities::supports_safe_metadata)
            {
                return Err(AuthError::UnauthorizedPurpose);
            }
        }
        Purpose::NativeAction => {
            if record.direction != Direction::ObserverToHost {
                return Err(AuthError::UnauthorizedDirection);
            }
        }
    }
    if record.status == GrantStatus::Revoked {
        return Err(AuthError::Revoked);
    }
    if record.is_expired(now_ms) {
        return Err(AuthError::Expired);
    }
    if record.host_generation != context.host_generation {
        return Err(AuthError::HostGenerationChanged);
    }
    Ok(())
}

fn normalize_scopes(scopes: &[String], purpose: Purpose) -> Result<Vec<String>, AuthError> {
    if scopes.is_empty() || scopes.len() > MAX_SCOPES {
        return Err(AuthError::InvalidScope);
    }
    let mut normalized = Vec::new();
    for scope in scopes {
        let valid = match purpose {
            Purpose::StatusProjection => {
                scope == STATUS_READ_SCOPE
                    || scope == METADATA_READ_SCOPE
                    || SourceKind::parse(scope).is_some_and(|source| scope == source.scope())
            }
            Purpose::NativeAction => {
                scope == APPROVAL_READ_SCOPE || scope == APPROVAL_DECIDE_SCOPE
            }
        };
        if !valid {
            return Err(AuthError::InvalidScope);
        }
        if !normalized.iter().any(|existing| existing == scope) {
            normalized.push(scope.clone());
        }
    }
    normalized.sort();
    if purpose == Purpose::NativeAction
        && normalized
            != vec![
                APPROVAL_DECIDE_SCOPE.to_string(),
                APPROVAL_READ_SCOPE.to_string(),
            ]
    {
        return Err(AuthError::InvalidScope);
    }
    Ok(normalized)
}

fn scope_allows(record: &GrantRecord, required: &str) -> bool {
    record.scopes.iter().any(|scope| scope == required)
        || (SourceKind::parse(required).is_some()
            && record
                .scopes
                .iter()
                .any(|scope| scope == STATUS_READ_SCOPE))
}

fn grant_id_for(issuer: &str, subject: &str, purpose: Purpose) -> String {
    let purpose = match purpose {
        Purpose::StatusProjection => "status_projection",
        Purpose::NativeAction => "native_action",
    };
    let digest = Sha256::digest(format!("{issuer}|{subject}|{purpose}").as_bytes());
    format!("grant-{}", &hex::encode(digest)[..24])
}

fn validate_record(record: &GrantRecord) -> Result<(), AuthError> {
    validate_identity(&record.grant_id)?;
    validate_identity(&record.subject_device_id)?;
    validate_identity(&record.issuer_device_id)?;
    if record.revision == 0 || record.host_generation == 0 {
        return Err(AuthError::InvalidIdentity);
    }
    if record.issued_at_ms == 0 || record.expires_at_ms <= record.issued_at_ms {
        return Err(AuthError::InvalidLifetime);
    }
    let scopes = normalize_scopes(&record.scopes, record.purpose)?;
    if scopes != record.scopes {
        return Err(AuthError::InvalidScope);
    }
    if record.status == GrantStatus::Revoked && record.revoked_at_ms.is_none() {
        return Err(AuthError::InvalidIdentity);
    }
    if record.status == GrantStatus::Active && record.revoked_at_ms.is_some() {
        return Err(AuthError::InvalidIdentity);
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    fn context() -> AuthContext {
        AuthContext {
            local_device_id: "host-1".into(),
            peer_device_id: "observer-1".into(),
            peer_paired: true,
            host_generation: 3,
            negotiated: Some(NegotiatedCapabilities::m1()),
        }
    }

    fn grant_request(expected_revision: u32) -> GrantRequest {
        GrantRequest {
            device_id: "observer-1".into(),
            direction: Direction::HostToObserver,
            purpose: Purpose::StatusProjection,
            expected_revision,
            expires_at_ms: 50_000,
            scopes: vec!["codex".into()],
            nonce: vec![7; 16],
        }
    }

    fn subject_context() -> AuthContext {
        AuthContext {
            local_device_id: "observer-1".into(),
            peer_device_id: "host-1".into(),
            peer_paired: true,
            host_generation: 3,
            negotiated: Some(NegotiatedCapabilities::m1()),
        }
    }

    fn r8_negotiated() -> NegotiatedCapabilities {
        NegotiatedCapabilities {
            version: AGENT_PROTOCOL_VERSION,
            features: M1_READ_ONLY_FEATURES
                | FEATURE_SAFE_METADATA
                | FEATURE_APPROVAL_BRIDGE,
        }
    }

    fn r8_host_context() -> AuthContext {
        AuthContext {
            negotiated: Some(r8_negotiated()),
            ..context()
        }
    }

    fn r8_subject_context() -> AuthContext {
        AuthContext {
            negotiated: Some(r8_negotiated()),
            ..subject_context()
        }
    }

    fn native_action_request(expected_revision: u32) -> GrantRequest {
        GrantRequest {
            device_id: "observer-1".into(),
            direction: Direction::ObserverToHost,
            purpose: Purpose::NativeAction,
            expected_revision,
            expires_at_ms: 50_000,
            scopes: vec![
                APPROVAL_READ_SCOPE.into(),
                APPROVAL_DECIDE_SCOPE.into(),
            ],
            nonce: vec![9; 16],
        }
    }

    #[test]
    fn rejects_unpaired_old_peer_wrong_direction_and_purpose() {
        let mut engine = GrantEngine::new();
        let mut ctx = context();
        ctx.peer_paired = false;
        assert_eq!(engine.approve(&ctx, &grant_request(0), 1_000), Err(AuthError::Unpaired));

        let mut ctx = context();
        ctx.negotiated = None;
        assert_eq!(engine.approve(&ctx, &grant_request(0), 1_000), Err(AuthError::OldPeer));

        let mut request = grant_request(0);
        request.direction = Direction::ObserverToHost;
        assert_eq!(
            engine.approve(&context(), &request, 1_000),
            Err(AuthError::UnauthorizedDirection)
        );

        let mut request = grant_request(0);
        request.purpose = Purpose::NativeAction;
        request.direction = Direction::ObserverToHost;
        request.scopes = vec![
            APPROVAL_READ_SCOPE.into(),
            APPROVAL_DECIDE_SCOPE.into(),
        ];
        assert_eq!(
            engine.approve(&context(), &request, 1_000),
            Err(AuthError::UnauthorizedPurpose)
        );
    }

    #[test]
    fn grant_revision_and_scope_enforcement_are_monotonic() {
        let mut engine = GrantEngine::new();
        let granted = engine.approve(&context(), &grant_request(0), 1_000).unwrap();
        assert_eq!(granted.revision, 1);
        assert_eq!(granted.scopes, vec!["codex"]);
        let authorized = engine
            .authorize(&granted.grant_id, 1, &context(), "codex", 2_000)
            .unwrap();
        assert_eq!(authorized.subject_device_id, "observer-1");
        assert_eq!(
            engine.authorize(&granted.grant_id, 1, &context(), "orca", 2_000),
            Err(AuthError::Unauthorized)
        );
        assert_eq!(
            engine.authorize(&granted.grant_id, 0, &context(), "codex", 2_000),
            Err(AuthError::RevisionRollback)
        );
        assert_eq!(
            engine.authorize(&granted.grant_id, 2, &context(), "codex", 2_000),
            Err(AuthError::RevisionConflict)
        );

        let renewed = engine
            .approve(&context(), &grant_request(1), 3_000)
            .unwrap();
        assert_eq!(renewed.revision, 2);
        assert_eq!(
            engine.approve(&context(), &grant_request(1), 4_000),
            Err(AuthError::RevisionRollback)
        );
        assert_eq!(
            engine.authorize(&granted.grant_id, 1, &context(), "codex", 4_000),
            Err(AuthError::RevisionRollback)
        );
    }

    #[test]
    fn revocation_and_expiry_are_terminal_until_new_identity_review() {
        let mut engine = GrantEngine::new();
        let granted = engine.approve(&context(), &grant_request(0), 1_000).unwrap();
        let revoked = engine
            .revoke(&granted.grant_id, 1, 2_000, "user_revoked")
            .unwrap();
        assert_eq!(revoked.revision, 2);
        assert_eq!(revoked.status, GrantStatus::Revoked);
        assert_eq!(
            engine.authorize(&granted.grant_id, 2, &context(), "codex", 3_000),
            Err(AuthError::Revoked)
        );
        assert_eq!(
            engine.approve(&context(), &grant_request(2), 3_000),
            Err(AuthError::Revoked)
        );

        let mut fresh = GrantEngine::new();
        let grant = fresh.approve(&context(), &grant_request(0), 1_000).unwrap();
        assert_eq!(
            fresh.authorize(&grant.grant_id, 1, &context(), "codex", 50_000),
            Err(AuthError::Expired)
        );
        assert_eq!(
            fresh.revoke(&grant.grant_id, 1, 50_000, "user_revoked"),
            Err(AuthError::Expired)
        );
        assert_eq!(fresh.get(&grant.grant_id).unwrap().status, GrantStatus::Active);
        assert_eq!(fresh.get(&grant.grant_id).unwrap().revision, 1);
        let mut changed_host = context();
        changed_host.host_generation = 4;
        assert_eq!(
            fresh.authorize(&grant.grant_id, 1, &changed_host, "codex", 2_000),
            Err(AuthError::HostGenerationChanged)
        );
        let mut renewed_request = grant_request(1);
        renewed_request.expires_at_ms = 60_000;
        assert_eq!(
            fresh.approve(&context(), &renewed_request, 50_000).unwrap().revision,
            2
        );
    }

    #[test]
    fn records_roundtrip_and_reject_malformed_revisions() {
        let mut engine = GrantEngine::new();
        let granted = engine.approve(&context(), &grant_request(0), 1_000).unwrap();
        let restored = GrantEngine::from_records([granted.clone()]).unwrap();
        assert_eq!(restored.get(&granted.grant_id), Some(&granted));

        let mut broken = granted;
        broken.revision = 0;
        assert!(matches!(
            GrantEngine::from_records([broken]),
            Err(AuthError::InvalidIdentity)
        ));
    }

    #[test]
    fn subject_authorization_enforces_identity_revision_scope_and_expiry() {
        let mut engine = GrantEngine::new();
        let granted = engine.approve(&context(), &grant_request(0), 1_000).unwrap();
        let subject = subject_context();
        let authorized = engine
            .authorize_subject(&granted.grant_id, 1, &subject, "codex", 2_000)
            .unwrap();
        assert_eq!(authorized, &granted);
        assert_eq!(
            engine.authorize(&granted.grant_id, 1, &subject, "codex", 2_000),
            Err(AuthError::Unauthorized)
        );
        assert_eq!(
            engine.authorize_subject(&granted.grant_id, 1, &context(), "codex", 2_000),
            Err(AuthError::Unauthorized)
        );
        assert_eq!(
            engine.authorize_subject(&granted.grant_id, 1, &subject, "orca", 2_000),
            Err(AuthError::Unauthorized)
        );
        assert_eq!(
            engine.authorize_subject(&granted.grant_id, 0, &subject, "codex", 2_000),
            Err(AuthError::RevisionRollback)
        );
        assert_eq!(
            engine.authorize_subject(&granted.grant_id, 2, &subject, "codex", 2_000),
            Err(AuthError::RevisionConflict)
        );
        assert_eq!(
            engine.authorize_subject(&granted.grant_id, 1, &subject, "codex", 50_000),
            Err(AuthError::Expired)
        );
        let mut changed_host = subject_context();
        changed_host.host_generation = 4;
        assert_eq!(
            engine.authorize_subject(&granted.grant_id, 1, &changed_host, "codex", 2_000),
            Err(AuthError::HostGenerationChanged)
        );
        let mut unpaired = subject_context();
        unpaired.peer_paired = false;
        assert_eq!(
            engine.authorize_subject(&granted.grant_id, 1, &unpaired, "codex", 2_000),
            Err(AuthError::Unpaired)
        );
        let mut old_peer = subject_context();
        old_peer.negotiated = None;
        assert_eq!(
            engine.authorize_subject(&granted.grant_id, 1, &old_peer, "codex", 2_000),
            Err(AuthError::OldPeer)
        );
    }

    #[test]
    fn received_grant_validation_rejects_forgery_roles_revocation_and_generation_change() {
        let mut engine = GrantEngine::new();
        let granted = engine.approve(&context(), &grant_request(0), 1_000).unwrap();
        let subject = subject_context();
        GrantEngine::validate_received_grant(&granted, &subject, 2_000).unwrap();
        assert_eq!(
            GrantEngine::validate_received_grant(&granted, &context(), 2_000),
            Err(AuthError::Unauthorized)
        );

        let mut forged = granted.clone();
        forged.grant_id = "grant-forged".into();
        assert_eq!(
            GrantEngine::validate_received_grant(&forged, &subject, 2_000),
            Err(AuthError::InvalidIdentity)
        );

        let mut wrong_direction = granted.clone();
        wrong_direction.direction = Direction::ObserverToHost;
        assert_eq!(
            GrantEngine::validate_received_grant(&wrong_direction, &subject, 2_000),
            Err(AuthError::UnauthorizedDirection)
        );

        let mut wrong_purpose = granted.clone();
        wrong_purpose.purpose = Purpose::NativeAction;
        wrong_purpose.direction = Direction::ObserverToHost;
        wrong_purpose.scopes = vec![
            APPROVAL_DECIDE_SCOPE.into(),
            APPROVAL_READ_SCOPE.into(),
        ];
        assert_eq!(
            GrantEngine::validate_received_grant(&wrong_purpose, &subject, 2_000),
            Err(AuthError::UnauthorizedPurpose)
        );

        let mut revoked = granted.clone();
        revoked.status = GrantStatus::Revoked;
        revoked.revoked_at_ms = Some(2_000);
        revoked.revoke_reason = Some("user_revoked".into());
        assert_eq!(
            GrantEngine::validate_received_grant(&revoked, &subject, 2_000),
            Err(AuthError::Revoked)
        );
        assert_eq!(
            GrantEngine::validate_received_grant(&granted, &subject, 50_000),
            Err(AuthError::Expired)
        );
        let mut long_lifetime = granted.clone();
        long_lifetime.expires_at_ms =
            long_lifetime.issued_at_ms + MAX_GRANT_TTL_MS + 1;
        assert_eq!(
            GrantEngine::validate_received_grant(&long_lifetime, &subject, 2_000),
            Err(AuthError::InvalidLifetime)
        );

        let mut changed_host = subject_context();
        changed_host.host_generation = 4;
        assert_eq!(
            GrantEngine::validate_received_grant(&granted, &changed_host, 2_000),
            Err(AuthError::HostGenerationChanged)
        );
        let mut old_peer = subject_context();
        old_peer.negotiated = Some(NegotiatedCapabilities {
            version: AGENT_PROTOCOL_VERSION,
            features: 0,
        });
        assert_eq!(
            GrantEngine::validate_received_grant(&granted, &old_peer, 2_000),
            Err(AuthError::OldPeer)
        );
    }

    #[test]
    fn native_action_grant_requires_r8_bridge_and_exact_scopes() {
        let mut engine = GrantEngine::new();
        assert_eq!(
            engine.approve(&context(), &native_action_request(0), 1_000),
            Err(AuthError::UnauthorizedPurpose)
        );

        let mut wrong_direction = native_action_request(0);
        wrong_direction.direction = Direction::HostToObserver;
        assert_eq!(
            engine.approve(&r8_host_context(), &wrong_direction, 1_000),
            Err(AuthError::UnauthorizedDirection)
        );

        let mut missing_decide = native_action_request(0);
        missing_decide.scopes = vec![APPROVAL_READ_SCOPE.into()];
        assert_eq!(
            engine.approve(&r8_host_context(), &missing_decide, 1_000),
            Err(AuthError::InvalidScope)
        );

        let mut wrong_scope = native_action_request(0);
        wrong_scope.scopes = vec![STATUS_READ_SCOPE.into()];
        assert_eq!(
            engine.approve(&r8_host_context(), &wrong_scope, 1_000),
            Err(AuthError::InvalidScope)
        );

        let granted = engine
            .approve(&r8_host_context(), &native_action_request(0), 1_000)
            .unwrap();
        assert_eq!(granted.purpose, Purpose::NativeAction);
        assert_eq!(granted.direction, Direction::ObserverToHost);
        assert_eq!(
            granted.scopes,
            vec![
                APPROVAL_DECIDE_SCOPE.to_string(),
                APPROVAL_READ_SCOPE.to_string(),
            ]
        );
        assert_eq!(granted.issuer_device_id, "host-1");
        assert_eq!(granted.subject_device_id, "observer-1");

        let subject = r8_subject_context();
        GrantEngine::validate_received_grant(&granted, &subject, 2_000).unwrap();
        assert!(engine
            .authorize(
                &granted.grant_id,
                1,
                &r8_host_context(),
                APPROVAL_DECIDE_SCOPE,
                2_000
            )
            .is_ok());
        assert!(engine
            .authorize_subject(
                &granted.grant_id,
                1,
                &subject,
                APPROVAL_READ_SCOPE,
                2_000
            )
            .is_ok());
        assert_eq!(
            engine.authorize(
                &granted.grant_id,
                1,
                &r8_host_context(),
                STATUS_READ_SCOPE,
                2_000
            ),
            Err(AuthError::Unauthorized)
        );

        let mut old_peer = r8_subject_context();
        old_peer.negotiated = Some(NegotiatedCapabilities::m1());
        assert_eq!(
            GrantEngine::validate_received_grant(&granted, &old_peer, 2_000),
            Err(AuthError::UnauthorizedPurpose)
        );
        assert_eq!(
            engine.authorize_subject(
                &granted.grant_id,
                1,
                &old_peer,
                APPROVAL_READ_SCOPE,
                2_000
            ),
            Err(AuthError::UnauthorizedPurpose)
        );
    }

    #[test]
    fn metadata_scope_is_explicit_and_requires_r8_feature() {
        let mut request = grant_request(0);
        request.scopes = vec![METADATA_READ_SCOPE.into()];
        let mut engine = GrantEngine::new();
        assert_eq!(
            engine.approve(&context(), &request, 1_000),
            Err(AuthError::UnauthorizedPurpose)
        );

        let granted = engine
            .approve(&r8_host_context(), &request, 1_000)
            .unwrap();
        assert_eq!(granted.scopes, vec![METADATA_READ_SCOPE.to_string()]);
        assert!(engine
            .authorize(
                &granted.grant_id,
                1,
                &r8_host_context(),
                METADATA_READ_SCOPE,
                2_000
            )
            .is_ok());
        assert_eq!(
            engine.authorize(
                &granted.grant_id,
                1,
                &r8_host_context(),
                "codex",
                2_000
            ),
            Err(AuthError::Unauthorized)
        );
        assert_eq!(
            engine.authorize(
                &granted.grant_id,
                1,
                &r8_host_context(),
                STATUS_READ_SCOPE,
                2_000
            ),
            Err(AuthError::Unauthorized)
        );

        let mut old_peer = r8_host_context();
        old_peer.negotiated = Some(NegotiatedCapabilities::m1());
        assert_eq!(
            engine.authorize(
                &granted.grant_id,
                1,
                &old_peer,
                METADATA_READ_SCOPE,
                2_000
            ),
            Err(AuthError::UnauthorizedPurpose)
        );

        let mut status_only = grant_request(0);
        status_only.scopes = vec![STATUS_READ_SCOPE.into()];
        let mut status_engine = GrantEngine::new();
        let status_grant = status_engine
            .approve(&r8_host_context(), &status_only, 1_000)
            .unwrap();
        assert!(status_engine
            .authorize(
                &status_grant.grant_id,
                1,
                &r8_host_context(),
                "codex",
                2_000
            )
            .is_ok());
        assert_eq!(
            status_engine.authorize(
                &status_grant.grant_id,
                1,
                &r8_host_context(),
                METADATA_READ_SCOPE,
                2_000
            ),
            Err(AuthError::Unauthorized)
        );
        assert_eq!(
            status_engine.authorize(
                &status_grant.grant_id,
                1,
                &r8_host_context(),
                APPROVAL_DECIDE_SCOPE,
                2_000
            ),
            Err(AuthError::Unauthorized)
        );
    }
}
