use std::path::PathBuf;

use agent_monitor::auth::{
    AuthContext, AuthError, Direction, GrantEngine, GrantRecord, GrantRequest, GrantStatus,
    Purpose, MAX_GRANT_TTL_MS,
};
use agent_monitor::store::{Store, StoreError};
use thiserror::Error;

use crate::agent_transport::{AgentLogicalSession, AgentRole};
use crate::protocol::pb;

#[derive(Debug, Error)]
pub enum AgentAuthError {
    #[error(transparent)]
    Store(#[from] StoreError),
    #[error(transparent)]
    Auth(#[from] AuthError),
}

impl AgentAuthError {
    pub fn auth_error(&self) -> Option<&AuthError> {
        match self {
            Self::Auth(error) => Some(error),
            Self::Store(StoreError::Auth(error)) => Some(error),
            _ => None,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum QueuedFrameAuth {
    Send,
    Skip,
    StopSession,
}

pub struct AgentGrantStore {
    db_path: Option<PathBuf>,
    store: Option<Store>,
    engine: GrantEngine,
    loaded: bool,
}

impl AgentGrantStore {
    pub fn new(db_path: Option<PathBuf>) -> Self {
        Self {
            db_path,
            store: None,
            engine: GrantEngine::new(),
            loaded: false,
        }
    }

    fn ensure_loaded(&mut self) -> Result<(), AgentAuthError> {
        if self.loaded {
            return Ok(());
        }
        if let Some(path) = self.db_path.as_ref() {
            if let Some(parent) = path.parent() {
                let _ = std::fs::create_dir_all(parent);
            }
            let store = Store::open(path)?;
            self.engine = store.load_grants()?;
            self.store = Some(store);
        }
        self.loaded = true;
        Ok(())
    }

    pub fn authorize_frame(
        &mut self,
        logical: &AgentLogicalSession,
        frame: &pb::agent_monitor_envelope::Frame,
        now_ms: u64,
    ) -> Result<GrantRecord, AgentAuthError> {
        self.ensure_loaded()?;
        Ok(logical.authorize_frame(&self.engine, frame, now_ms)?)
    }

    pub fn queued_frame_auth(
        &mut self,
        logical: &AgentLogicalSession,
        frame: &pb::agent_monitor_envelope::Frame,
        now_ms: u64,
    ) -> Result<QueuedFrameAuth, AgentAuthError> {
        self.ensure_loaded()?;
        if logical.authorize_frame(&self.engine, frame, now_ms).is_ok() {
            return Ok(QueuedFrameAuth::Send);
        }
        match self.active_grant_status(logical, now_ms) {
            Ok((true, _)) => Ok(QueuedFrameAuth::Skip),
            Ok((false, _)) => Ok(QueuedFrameAuth::StopSession),
            Err(error) => Err(error),
        }
    }

    pub fn approve(
        &mut self,
        context: &AuthContext,
        request: &GrantRequest,
        now_ms: u64,
    ) -> Result<GrantRecord, AgentAuthError> {
        self.ensure_loaded()?;
        validate_grant_lifetime(request.purpose, now_ms, request.expires_at_ms)?;
        if let Some(store) = self.store.as_mut() {
            let record = store.approve_and_save_grant(context, request, now_ms)?;
            self.engine = store.load_grants()?;
            Ok(record)
        } else {
            Ok(self.engine.approve(context, request, now_ms)?)
        }
    }

    pub fn accept_peer_grant(
        &mut self,
        grant: &pb::AgentSubscriptionGrant,
        logical: &AgentLogicalSession,
        now_ms: u64,
    ) -> Result<GrantRecord, AgentAuthError> {
        self.ensure_loaded()?;
        if !grant.accepted || logical.role() != AgentRole::Observer {
            return Err(AuthError::Unauthorized.into());
        }
        let record = grant_record_from_wire(grant, logical.host_generation())?;
        validate_grant_lifetime(record.purpose, record.issued_at_ms, record.expires_at_ms)?;
        let context = logical.auth_context();
        GrantEngine::validate_received_grant(&record, &context, now_ms)?;
        if let Some(existing) = self.engine.get(&record.grant_id) {
            if existing.status == GrantStatus::Revoked {
                return Err(AuthError::Revoked.into());
            }
            if record.revision < existing.revision {
                return Err(AuthError::RevisionRollback.into());
            }
            if record.revision == existing.revision {
                if record != *existing {
                    return Err(AuthError::RevisionConflict.into());
                }
                let first_scope = record.scopes.first().ok_or(AuthError::InvalidScope)?;
                self.engine.authorize_subject(
                    &record.grant_id,
                    record.revision,
                    &context,
                    first_scope,
                    now_ms,
                )?;
                return Ok(existing.clone());
            }
            if record.revision != existing.revision.saturating_add(1) {
                return Err(AuthError::RevisionConflict.into());
            }
        } else if record.revision != 1 {
            return Err(AuthError::RevisionConflict.into());
        }

        let mut records: Vec<GrantRecord> = self.engine.records().cloned().collect();
        records.retain(|existing| existing.grant_id != record.grant_id);
        records.push(record.clone());
        let candidate = GrantEngine::from_records(records)?;
        let first_scope = record.scopes.first().ok_or(AuthError::InvalidScope)?;
        candidate.authorize_subject(
            &record.grant_id,
            record.revision,
            &context,
            first_scope,
            now_ms,
        )?;
        if let Some(store) = self.store.as_mut() {
            store.save_grant(&record)?;
            self.engine = store.load_grants()?;
        } else {
            self.engine = candidate;
        }
        Ok(record)
    }

    pub fn revoke(
        &mut self,
        grant_id: &str,
        expected_revision: u32,
        now_ms: u64,
        reason: &str,
    ) -> Result<GrantRecord, AgentAuthError> {
        self.ensure_loaded()?;
        if let Some(store) = self.store.as_mut() {
            let record = store.revoke_and_save_grant(grant_id, expected_revision, now_ms, reason)?;
            self.engine = store.load_grants()?;
            Ok(record)
        } else {
            Ok(self.engine.revoke(grant_id, expected_revision, now_ms, reason)?)
        }
    }

    pub fn apply_peer_revoke(
        &mut self,
        revoke: &pb::AgentSubscriptionRevoke,
        logical: &AgentLogicalSession,
        now_ms: u64,
    ) -> Result<GrantRecord, AgentAuthError> {
        self.ensure_loaded()?;
        let context = logical.auth_context();
        let existing = self
            .engine
            .get(&revoke.grant_id)
            .cloned()
            .ok_or(AuthError::Unauthorized)?;
        let identity_matches = match logical.role() {
            AgentRole::Host => {
                existing.issuer_device_id == context.local_device_id
                    && existing.subject_device_id == context.peer_device_id
            }
            AgentRole::Observer => {
                existing.subject_device_id == context.local_device_id
                    && existing.issuer_device_id == context.peer_device_id
            }
        };
        if !identity_matches || existing.host_generation != context.host_generation {
            return Err(AuthError::Unauthorized.into());
        }
        let reason = validate_reason_code(&revoke.reason_code, "peer_revoked")?;
        if existing.status == GrantStatus::Revoked {
            if revoke.revision <= existing.revision {
                return Ok(existing);
            }
            return Err(AuthError::RevisionConflict.into());
        }
        if existing.is_expired(now_ms) {
            return Err(AuthError::Expired.into());
        }
        let expected_revision = existing.revision;
        if revoke.revision < expected_revision.saturating_add(1) {
            return Err(AuthError::RevisionRollback.into());
        }
        if revoke.revision > expected_revision.saturating_add(1) {
            return Err(AuthError::RevisionConflict.into());
        }
        let revoked = self.revoke(
            &revoke.grant_id,
            expected_revision,
            now_ms,
            &reason,
        )?;
        if revoked.revision != revoke.revision {
            return Err(AuthError::RevisionConflict.into());
        }
        Ok(revoked)
    }

    pub fn active_grant_status(
        &mut self,
        logical: &AgentLogicalSession,
        now_ms: u64,
    ) -> Result<(bool, Option<GrantRecord>), AgentAuthError> {
        self.active_grant_status_for(logical, Purpose::StatusProjection, now_ms)
    }

    pub fn active_grant_status_for(
        &mut self,
        logical: &AgentLogicalSession,
        purpose: Purpose,
        now_ms: u64,
    ) -> Result<(bool, Option<GrantRecord>), AgentAuthError> {
        self.ensure_loaded()?;
        let Some(active) = logical.active_grant_for(purpose) else {
            return Ok((false, None));
        };
        let Some(record) = self.engine.get(&active.grant_id).cloned() else {
            return Ok((false, None));
        };
        if record.purpose != purpose {
            return Ok((false, Some(record)));
        }
        let context = logical.auth_context();
        let authorized = record.is_active(now_ms)
            && record.scopes.first().is_some_and(|scope| match logical.role() {
                AgentRole::Host => self
                    .engine
                    .authorize(&record.grant_id, active.revision, &context, scope, now_ms)
                    .is_ok(),
                AgentRole::Observer => self
                    .engine
                    .authorize_subject(
                        &record.grant_id,
                        active.revision,
                        &context,
                        scope,
                        now_ms,
                    )
                    .is_ok(),
            });
        Ok((authorized, Some(record)))
    }

    pub fn revoked_revocations(
        &mut self,
        logical: &AgentLogicalSession,
    ) -> Result<Vec<pb::AgentSubscriptionRevoke>, AgentAuthError> {
        self.ensure_loaded()?;
        let context = logical.auth_context();
        let mut revokes = Vec::new();
        for record in self.engine.records() {
            if record.status != GrantStatus::Revoked
                || record.host_generation != context.host_generation
            {
                continue;
            }
            let direction_matches = matches!(
                (record.purpose, record.direction),
                (Purpose::StatusProjection, Direction::HostToObserver)
                    | (Purpose::NativeAction, Direction::ObserverToHost)
            );
            if !direction_matches {
                continue;
            }
            let identity_matches = match logical.role() {
                AgentRole::Host => {
                    record.issuer_device_id == context.local_device_id
                        && record.subject_device_id == context.peer_device_id
                }
                AgentRole::Observer => {
                    record.subject_device_id == context.local_device_id
                        && record.issuer_device_id == context.peer_device_id
                }
            };
            if !identity_matches {
                continue;
            }
            let Some(reason) = record.revoke_reason.as_deref() else {
                continue;
            };
            let reason_code = validate_reason_code(reason, "user_revoked")?;
            revokes.push(pb::AgentSubscriptionRevoke {
                grant_id: record.grant_id.clone(),
                revision: record.revision,
                reason_code,
            });
        }
        Ok(revokes)
    }

    pub fn records(&mut self) -> Result<Vec<GrantRecord>, AgentAuthError> {
        self.ensure_loaded()?;
        Ok(self.engine.records().cloned().collect())
    }
}

pub fn grant_request_from_wire(
    request: &pb::AgentSubscriptionRequest,
) -> Result<GrantRequest, AuthError> {
    let direction = match pb::AgentDirection::try_from(request.direction) {
        Ok(pb::AgentDirection::HostToObserver) => Direction::HostToObserver,
        Ok(pb::AgentDirection::ObserverToHost) => Direction::ObserverToHost,
        _ => return Err(AuthError::UnauthorizedDirection),
    };
    let purpose = match pb::AgentPurpose::try_from(request.purpose) {
        Ok(pb::AgentPurpose::StatusProjection) => Purpose::StatusProjection,
        Ok(pb::AgentPurpose::NativeAction) => Purpose::NativeAction,
        _ => return Err(AuthError::UnauthorizedPurpose),
    };
    Ok(GrantRequest {
        device_id: request.device_id.clone(),
        direction,
        purpose,
        expected_revision: request.expected_revision,
        expires_at_ms: request.expires_at_ms,
        scopes: request.scopes.clone(),
        nonce: request.nonce.clone(),
    })
}

pub fn grant_record_from_wire(
    grant: &pb::AgentSubscriptionGrant,
    host_generation: u32,
) -> Result<GrantRecord, AuthError> {
    let direction = match pb::AgentDirection::try_from(grant.direction) {
        Ok(pb::AgentDirection::HostToObserver) => Direction::HostToObserver,
        Ok(pb::AgentDirection::ObserverToHost) => Direction::ObserverToHost,
        _ => return Err(AuthError::UnauthorizedDirection),
    };
    let purpose = match pb::AgentPurpose::try_from(grant.purpose) {
        Ok(pb::AgentPurpose::StatusProjection) => Purpose::StatusProjection,
        Ok(pb::AgentPurpose::NativeAction) => Purpose::NativeAction,
        _ => return Err(AuthError::UnauthorizedPurpose),
    };
    Ok(GrantRecord {
        grant_id: grant.grant_id.clone(),
        subject_device_id: grant.subject_device_id.clone(),
        issuer_device_id: grant.issuer_device_id.clone(),
        direction,
        purpose,
        revision: grant.revision,
        issued_at_ms: grant.issued_at_ms,
        expires_at_ms: grant.expires_at_ms,
        scopes: grant.scopes.clone(),
        status: GrantStatus::Active,
        revoked_at_ms: None,
        revoke_reason: None,
        host_generation,
    })
}

pub fn pb_grant_from_record(record: &GrantRecord) -> pb::AgentSubscriptionGrant {
    let direction = match record.direction {
        Direction::HostToObserver => pb::AgentDirection::HostToObserver,
        Direction::ObserverToHost => pb::AgentDirection::ObserverToHost,
    };
    let purpose = match record.purpose {
        Purpose::StatusProjection => pb::AgentPurpose::StatusProjection,
        Purpose::NativeAction => pb::AgentPurpose::NativeAction,
    };
    pb::AgentSubscriptionGrant {
        accepted: true,
        reason_code: String::new(),
        grant_id: record.grant_id.clone(),
        subject_device_id: record.subject_device_id.clone(),
        issuer_device_id: record.issuer_device_id.clone(),
        direction: direction as i32,
        purpose: purpose as i32,
        revision: record.revision,
        issued_at_ms: record.issued_at_ms,
        expires_at_ms: record.expires_at_ms,
        scopes: record.scopes.clone(),
    }
}

pub fn pb_rejected_grant(reason_code: &str) -> pb::AgentSubscriptionGrant {
    pb_rejected_grant_for(reason_code, Purpose::StatusProjection)
}

pub fn pb_rejected_grant_for(
    reason_code: &str,
    purpose: Purpose,
) -> pb::AgentSubscriptionGrant {
    let direction = match purpose {
        Purpose::StatusProjection => pb::AgentDirection::HostToObserver,
        Purpose::NativeAction => pb::AgentDirection::ObserverToHost,
    };
    pb::AgentSubscriptionGrant {
        accepted: false,
        reason_code: reason_code.to_string(),
        grant_id: String::new(),
        subject_device_id: String::new(),
        issuer_device_id: String::new(),
        direction: direction as i32,
        purpose: match purpose {
            Purpose::StatusProjection => pb::AgentPurpose::StatusProjection as i32,
            Purpose::NativeAction => pb::AgentPurpose::NativeAction as i32,
        },
        revision: 0,
        issued_at_ms: 0,
        expires_at_ms: 0,
        scopes: Vec::new(),
    }
}

fn validate_grant_lifetime(
    purpose: Purpose,
    issued_at_ms: u64,
    expires_at_ms: u64,
) -> Result<(), AuthError> {
    if issued_at_ms == 0 || expires_at_ms <= issued_at_ms {
        return Err(AuthError::InvalidLifetime);
    }
    let max_ttl = match purpose {
        Purpose::StatusProjection | Purpose::NativeAction => MAX_GRANT_TTL_MS,
    };
    if expires_at_ms - issued_at_ms > max_ttl {
        return Err(AuthError::InvalidLifetime);
    }
    Ok(())
}

pub fn validate_reason_code(raw: &str, default: &str) -> Result<String, AuthError> {
    let value = raw.trim();
    let value = if value.is_empty() { default } else { value };
    if value.is_empty()
        || value.len() > 64
        || !value.bytes().all(|byte| {
            byte.is_ascii_alphanumeric() || matches!(byte, b'_' | b'-' | b'.' | b':')
        })
    {
        return Err(AuthError::InvalidIdentity);
    }
    Ok(value.to_string())
}

pub fn auth_error_code(error: &AuthError) -> &'static str {
    match error {
        AuthError::Unpaired => "unpaired",
        AuthError::OldPeer => "old_peer",
        AuthError::UnsupportedVersion => "unsupported_version",
        AuthError::UnauthorizedPurpose => "unauthorized_purpose",
        AuthError::UnauthorizedDirection => "unauthorized_direction",
        AuthError::Unauthorized => "unauthorized",
        AuthError::RevisionConflict => "revision_conflict",
        AuthError::RevisionRollback => "revision_rollback",
        AuthError::Revoked => "revoked",
        AuthError::Expired => "expired",
        AuthError::HostGenerationChanged => "host_generation_changed",
        AuthError::InvalidScope => "invalid_scope",
        AuthError::InvalidLifetime => "invalid_lifetime",
        AuthError::InvalidIdentity => "invalid_identity",
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use agent_monitor::auth::NegotiatedCapabilities;

    #[test]
    fn reason_codes_and_wire_conversion_are_bounded() {
        assert_eq!(validate_reason_code("", "user_denied").unwrap(), "user_denied");
        assert_eq!(
            validate_reason_code("user_revoked", "unused").unwrap(),
            "user_revoked"
        );
        assert!(validate_reason_code("bad reason", "unused").is_err());
        assert!(validate_reason_code(&"x".repeat(65), "unused").is_err());

        let request = pb::AgentSubscriptionRequest {
            device_id: "observer-1".into(),
            direction: pb::AgentDirection::HostToObserver as i32,
            purpose: pb::AgentPurpose::StatusProjection as i32,
            expected_revision: 2,
            expires_at_ms: 50_000,
            scopes: vec!["status.read".into()],
            nonce: vec![1, 2, 3],
        };
        let converted = grant_request_from_wire(&request).unwrap();
        assert_eq!(converted.expected_revision, 2);
        assert_eq!(converted.direction, Direction::HostToObserver);
    }

    #[test]
    fn persistent_grant_store_keeps_revocation_across_reopen() {
        let root = std::env::temp_dir().join(format!(
            "openuu-agent-auth-{}",
            uuid::Uuid::new_v4()
        ));
        let path = root.join("agent-monitor.sqlite3");
        let context = AuthContext {
            local_device_id: "host-1".into(),
            peer_device_id: "observer-1".into(),
            peer_paired: true,
            host_generation: 3,
            negotiated: Some(NegotiatedCapabilities::m1()),
        };
        let request = GrantRequest {
            device_id: "observer-1".into(),
            direction: Direction::HostToObserver,
            purpose: Purpose::StatusProjection,
            expected_revision: 0,
            expires_at_ms: 50_000,
            scopes: vec!["status.read".into()],
            nonce: vec![9; 16],
        };

        let mut store = AgentGrantStore::new(Some(path.clone()));
        let granted = store.approve(&context, &request, 1_000).unwrap();
        assert_eq!(granted.revision, 1);
        assert_eq!(store.records().unwrap().len(), 1);
        drop(store);

        let mut reopened = AgentGrantStore::new(Some(path.clone()));
        let records = reopened.records().unwrap();
        assert_eq!(records.len(), 1);
        assert_eq!(records[0].grant_id, granted.grant_id);
        assert_eq!(records[0].status, GrantStatus::Active);
        let revoked = reopened
            .revoke(&granted.grant_id, 1, 2_000, "user_revoked")
            .unwrap();
        assert_eq!(revoked.revision, 2);
        assert_eq!(revoked.status, GrantStatus::Revoked);
        drop(reopened);

        let mut restarted = AgentGrantStore::new(Some(path));
        let records = restarted.records().unwrap();
        assert_eq!(records.len(), 1);
        assert_eq!(records[0].revision, 2);
        assert_eq!(records[0].status, GrantStatus::Revoked);
        assert_eq!(
            restarted
                .approve(&context, &request, 3_000)
                .unwrap_err()
                .auth_error(),
            Some(&AuthError::Revoked)
        );
        let mut revised_request = request.clone();
        revised_request.expected_revision = 2;
        assert_eq!(
            restarted
                .approve(&context, &revised_request, 3_000)
                .unwrap_err()
                .auth_error(),
            Some(&AuthError::Revoked)
        );
        drop(restarted);
        let _ = std::fs::remove_dir_all(root);
    }

    #[test]
    fn native_action_grant_is_separate_bounded_and_replayed_on_revoke() {
        let context = AuthContext {
            local_device_id: "host-test".into(),
            peer_device_id: "observer-test".into(),
            peer_paired: true,
            host_generation: 1,
            negotiated: Some(NegotiatedCapabilities {
                version: 1,
                features: agent_monitor::auth::M1_READ_ONLY_FEATURES
                    | agent_monitor::auth::FEATURE_APPROVAL_BRIDGE,
            }),
        };
        let mut store = AgentGrantStore::new(None);
        let status = store
            .approve(
                &context,
                &GrantRequest {
                    device_id: "observer-test".into(),
                    direction: Direction::HostToObserver,
                    purpose: Purpose::StatusProjection,
                    expected_revision: 0,
                    expires_at_ms: 61_000,
                    scopes: vec!["codex".into()],
                    nonce: vec![1; 16],
                },
                1_000,
            )
            .unwrap();
        let native = store
            .approve(
                &context,
                &GrantRequest {
                    device_id: "observer-test".into(),
                    direction: Direction::ObserverToHost,
                    purpose: Purpose::NativeAction,
                    expected_revision: 0,
                    expires_at_ms: 61_000,
                    scopes: vec!["approval.decide".into(), "approval.read".into()],
                    nonce: vec![2; 16],
                },
                1_000,
            )
            .unwrap();
        assert_ne!(status.grant_id, native.grant_id);
        assert_eq!(native.purpose, Purpose::NativeAction);
        assert_eq!(native.direction, Direction::ObserverToHost);
        assert_eq!(
            native.scopes,
            vec!["approval.decide".to_string(), "approval.read".to_string()]
        );

        assert_eq!(
            store
                .approve(
                    &context,
                    &GrantRequest {
                        device_id: "observer-test".into(),
                        direction: Direction::ObserverToHost,
                        purpose: Purpose::NativeAction,
                        expected_revision: 0,
                        expires_at_ms: 1_000 + MAX_GRANT_TTL_MS + 1,
                        scopes: vec!["approval.decide".into(), "approval.read".into()],
                        nonce: vec![3; 16],
                    },
                    1_000,
                )
                .unwrap_err()
                .auth_error(),
            Some(&AuthError::InvalidLifetime)
        );
        assert_eq!(
            validate_grant_lifetime(Purpose::NativeAction, 1_000, 1_000 + MAX_GRANT_TTL_MS),
            Ok(())
        );
        assert_eq!(
            validate_grant_lifetime(Purpose::NativeAction, 1_000, 1_000 + MAX_GRANT_TTL_MS + 1),
            Err(AuthError::InvalidLifetime)
        );

        let revoked = store
            .revoke(&native.grant_id, 1, 2_000, "user_revoked")
            .unwrap();
        assert_eq!(revoked.purpose, Purpose::NativeAction);
        let logical = AgentLogicalSession::test_host_session();
        let revocations = store.revoked_revocations(&logical).unwrap();
        assert!(revocations
            .iter()
            .any(|revoke| revoke.grant_id == native.grant_id));
        assert!(revocations
            .iter()
            .all(|revoke| revoke.grant_id != status.grant_id));
    }
}
