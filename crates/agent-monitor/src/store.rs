use std::collections::{BTreeMap, HashSet};
use std::path::Path;
use std::time::Duration;

use rusqlite::{params, Connection, OptionalExtension, Transaction};
use serde::de::DeserializeOwned;
use serde::Serialize;
use serde_json::Value;
use thiserror::Error;

use crate::auth::{
    AuthContext, AuthError, GrantEngine, GrantRecord, GrantRequest, GrantStatus,
};
use crate::model::{
    Confidence, Delta, Notification, NotificationKind, Phase, Snapshot, SourceHealthStatus,
    SourceKind, TaskProjection, ValidationError,
};

#[derive(Debug, Error)]
pub enum StoreError {
    #[error(transparent)]
    Sqlite(#[from] rusqlite::Error),
    #[error(transparent)]
    Validation(#[from] ValidationError),
    #[error(transparent)]
    Auth(#[from] AuthError),
    #[error(transparent)]
    Serde(#[from] serde_json::Error),
    #[error("stream requires resync: {0}")]
    ResyncRequired(&'static str),
    #[error("stream identity does not match existing stream")]
    StreamMismatch,
    #[error("snapshot watermark is older than the committed cursor")]
    StaleSnapshot,
    #[error("stored value is invalid: {0}")]
    Corrupt(String),
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ApplyMode {
    Live,
    Reconcile,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct StreamContext {
    pub host_id: String,
    pub subscription_id: String,
    pub host_generation: u32,
    pub grant_id: String,
    pub grant_revision: u32,
    pub now_ms: u64,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ApplyResult {
    pub applied: bool,
    pub duplicate: bool,
    pub watermark: u64,
    pub enqueued_notifications: Vec<Notification>,
    pub stale_updates: usize,
    pub suppressed_notifications: usize,
    pub suppressed_historical_notifications: usize,
}

impl ApplyResult {
    fn duplicate(watermark: u64) -> Self {
        Self {
            applied: false,
            duplicate: true,
            watermark,
            enqueued_notifications: Vec::new(),
            stale_updates: 0,
            suppressed_notifications: 0,
            suppressed_historical_notifications: 0,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct StoredTask {
    pub projection: TaskProjection,
    pub stream_id: String,
    pub host_generation: u32,
    pub resolved: bool,
    pub first_seen_at_ms: u64,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct StoredNotification {
    pub notification: Notification,
    pub status: String,
    pub updated_at_ms: u64,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CursorState {
    pub stream_id: String,
    pub host_id: String,
    pub subscription_id: String,
    pub watermark: u64,
    pub last_range_id: u64,
    pub earliest_replayable: u64,
    pub grant_id: String,
    pub grant_revision: u32,
    pub updated_at_ms: u64,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct PendingOutbox {
    pub id: i64,
    pub stream_id: String,
    pub range_id: u64,
    pub watermark: u64,
    pub payload_json: String,
    pub created_at_ms: u64,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SessionCursor {
    pub task_id: String,
    pub turn_id: String,
    pub updated_at_ms: u64,
}

pub struct Store {
    conn: Connection,
}

impl Store {
    pub fn open(path: impl AsRef<Path>) -> Result<Self, StoreError> {
        let conn = Connection::open(path)?;
        Self::configure(conn)
    }

    pub fn open_in_memory() -> Result<Self, StoreError> {
        let conn = Connection::open_in_memory()?;
        Self::configure(conn)
    }

    fn configure(conn: Connection) -> Result<Self, StoreError> {
        conn.busy_timeout(Duration::from_secs(5))?;
        let mode: String = conn.query_row("PRAGMA journal_mode=WAL", [], |row| row.get(0))?;
        if !mode.eq_ignore_ascii_case("wal") && !mode.eq_ignore_ascii_case("memory") {
            return Err(StoreError::Corrupt(format!(
                "unexpected journal mode {mode}"
            )));
        }
        conn.execute_batch("PRAGMA synchronous=NORMAL; PRAGMA foreign_keys=ON;")?;
        let store = Self { conn };
        store.migrate()?;
        Ok(store)
    }

    fn migrate(&self) -> Result<(), StoreError> {
        self.conn.execute_batch(
            "
            CREATE TABLE IF NOT EXISTS meta (
                key TEXT PRIMARY KEY,
                value TEXT NOT NULL
            );
            CREATE TABLE IF NOT EXISTS grants (
                grant_id TEXT PRIMARY KEY,
                subject_device_id TEXT NOT NULL,
                issuer_device_id TEXT NOT NULL,
                direction TEXT NOT NULL,
                purpose TEXT NOT NULL,
                revision INTEGER NOT NULL CHECK(revision > 0),
                issued_at_ms INTEGER NOT NULL CHECK(issued_at_ms > 0),
                expires_at_ms INTEGER NOT NULL CHECK(expires_at_ms > issued_at_ms),
                scopes_json TEXT NOT NULL,
                status TEXT NOT NULL,
                revoked_at_ms INTEGER,
                revoke_reason TEXT,
                host_generation INTEGER NOT NULL CHECK(host_generation > 0)
            );
            CREATE TABLE IF NOT EXISTS source_health (
                subscription_id TEXT NOT NULL,
                source TEXT NOT NULL,
                health_status TEXT NOT NULL,
                host_version TEXT NOT NULL,
                coverage TEXT NOT NULL,
                confidence TEXT NOT NULL,
                observed_at_ms INTEGER NOT NULL CHECK(observed_at_ms > 0),
                PRIMARY KEY(subscription_id, source)
            );
            CREATE TABLE IF NOT EXISTS streams (
                stream_id TEXT PRIMARY KEY,
                subscription_id TEXT NOT NULL,
                host_id TEXT NOT NULL,
                host_generation INTEGER NOT NULL,
                watermark INTEGER NOT NULL CHECK(watermark > 0),
                earliest_replayable INTEGER NOT NULL,
                grant_id TEXT NOT NULL,
                grant_revision INTEGER NOT NULL,
                updated_at_ms INTEGER NOT NULL
            );
            CREATE TABLE IF NOT EXISTS receive_cursors (
                stream_id TEXT PRIMARY KEY REFERENCES streams(stream_id) ON DELETE CASCADE,
                watermark INTEGER NOT NULL CHECK(watermark > 0),
                last_range_id INTEGER NOT NULL,
                grant_id TEXT NOT NULL,
                grant_revision INTEGER NOT NULL,
                updated_at_ms INTEGER NOT NULL
            );
            CREATE TABLE IF NOT EXISTS tasks (
                task_id TEXT PRIMARY KEY,
                stream_id TEXT NOT NULL,
                host_generation INTEGER NOT NULL,
                canonical_session_id TEXT NOT NULL,
                turn_id TEXT NOT NULL,
                source TEXT NOT NULL,
                host_alias TEXT NOT NULL,
                project_alias TEXT NOT NULL,
                session_alias TEXT NOT NULL,
                phase TEXT NOT NULL,
                wait_reason TEXT NOT NULL,
                confidence TEXT NOT NULL,
                coverage TEXT NOT NULL,
                observed_at_ms INTEGER NOT NULL,
                updated_at_ms INTEGER NOT NULL,
                last_progress_at_ms INTEGER NOT NULL,
                actionable INTEGER NOT NULL CHECK(actionable IN (0, 1)),
                stale INTEGER NOT NULL CHECK(stale IN (0, 1)),
                resolved INTEGER NOT NULL CHECK(resolved IN (0, 1)),
                first_seen_at_ms INTEGER NOT NULL
            );
            CREATE INDEX IF NOT EXISTS tasks_stream_idx ON tasks(stream_id);
            CREATE INDEX IF NOT EXISTS tasks_session_idx ON tasks(canonical_session_id);
            CREATE TABLE IF NOT EXISTS session_current (
                canonical_session_id TEXT PRIMARY KEY,
                task_id TEXT NOT NULL,
                turn_id TEXT NOT NULL,
                updated_at_ms INTEGER NOT NULL
            );
            CREATE TABLE IF NOT EXISTS events (
                host_id TEXT NOT NULL,
                stream_id TEXT NOT NULL,
                range_id INTEGER NOT NULL,
                watermark INTEGER NOT NULL,
                observed_at_ms INTEGER NOT NULL,
                kind TEXT NOT NULL,
                task_id TEXT,
                phase TEXT,
                PRIMARY KEY(host_id, stream_id, range_id)
            );
            CREATE INDEX IF NOT EXISTS events_observed_idx ON events(observed_at_ms);
            CREATE TABLE IF NOT EXISTS notifications (
                dedupe_key TEXT PRIMARY KEY,
                kind TEXT NOT NULL,
                task_id TEXT NOT NULL,
                created_at_ms INTEGER NOT NULL,
                actionable INTEGER NOT NULL CHECK(actionable IN (0, 1)),
                status TEXT NOT NULL CHECK(status IN ('pending', 'delivered', 'suppressed')),
                updated_at_ms INTEGER NOT NULL
            );
            CREATE INDEX IF NOT EXISTS notifications_task_idx ON notifications(task_id);
            CREATE TABLE IF NOT EXISTS pending_outbox (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                stream_id TEXT NOT NULL,
                range_id INTEGER NOT NULL,
                watermark INTEGER NOT NULL,
                payload_json TEXT NOT NULL CHECK(length(payload_json) <= 131072),
                created_at_ms INTEGER NOT NULL,
                sent_at_ms INTEGER,
                UNIQUE(stream_id, range_id)
            );
            ",
        )?;
        Ok(())
    }

    pub fn journal_mode(&self) -> Result<String, StoreError> {
        Ok(self
            .conn
            .query_row("PRAGMA journal_mode", [], |row| row.get(0))?)
    }

    pub fn integrity_check(&self) -> Result<String, StoreError> {
        Ok(self
            .conn
            .query_row("PRAGMA integrity_check", [], |row| row.get(0))?)
    }

    pub fn schema_columns(&self, table: &str) -> Result<Vec<String>, StoreError> {
        let mut statement = self
            .conn
            .prepare(&format!("PRAGMA table_info({table})"))?;
        let rows = statement.query_map([], |row| row.get::<_, String>(1))?;
        let mut columns = Vec::new();
        for row in rows {
            columns.push(row?);
        }
        Ok(columns)
    }

    pub fn save_grant(&mut self, record: &GrantRecord) -> Result<(), StoreError> {
        GrantEngine::from_records([record.clone()])?;
        let tx = self
            .conn
            .transaction_with_behavior(rusqlite::TransactionBehavior::Immediate)?;
        if let Some(existing) = load_grant_opt_tx(&tx, &record.grant_id)? {
            if record.revision < existing.revision {
                return Err(AuthError::RevisionRollback.into());
            }
            if existing.status == GrantStatus::Revoked && record.status == GrantStatus::Active {
                return Err(AuthError::Revoked.into());
            }
            if record.revision == existing.revision && record != &existing {
                return Err(AuthError::RevisionConflict.into());
            }
        }
        upsert_grant_tx(&tx, record)?;
        tx.commit()?;
        Ok(())
    }

    pub fn approve_and_save_grant(
        &mut self,
        context: &AuthContext,
        request: &GrantRequest,
        issued_at_ms: u64,
    ) -> Result<GrantRecord, StoreError> {
        let mut engine = self.load_grants()?;
        let record = engine.approve(context, request, issued_at_ms)?;
        self.save_grant(&record)?;
        Ok(record)
    }

    pub fn load_grants(&self) -> Result<GrantEngine, StoreError> {
        let mut statement = self.conn.prepare(
            "SELECT grant_id, subject_device_id, issuer_device_id, direction, purpose,
                    revision, issued_at_ms, expires_at_ms, scopes_json, status,
                    revoked_at_ms, revoke_reason, host_generation
             FROM grants ORDER BY grant_id",
        )?;
        let rows = statement.query_map([], grant_from_row)?;
        let mut records = Vec::new();
        for row in rows {
            records.push(row?);
        }
        Ok(GrantEngine::from_records(records)?)
    }

    pub fn revoke_and_save_grant(
        &mut self,
        grant_id: &str,
        expected_revision: u32,
        now_ms: u64,
        reason: &str,
    ) -> Result<GrantRecord, StoreError> {
        let mut engine = self.load_grants()?;
        let revoked = engine.revoke(grant_id, expected_revision, now_ms, reason)?;
        let tx = self
            .conn
            .transaction_with_behavior(rusqlite::TransactionBehavior::Immediate)?;
        upsert_grant_tx(&tx, &revoked)?;
        let now_db = db_u64(now_ms)?;
        tx.execute(
            "UPDATE notifications
             SET status='suppressed', updated_at_ms=?1
             WHERE status='pending'
               AND task_id IN (
                   SELECT task_id FROM tasks
                   WHERE stream_id IN (
                       SELECT stream_id FROM streams WHERE grant_id=?2
                   )
               )",
            params![now_db, grant_id],
        )?;
        tx.commit()?;
        Ok(revoked)
    }

    pub fn apply_snapshot(
        &mut self,
        context: &StreamContext,
        snapshot: &Snapshot,
        received_at_ms: u64,
    ) -> Result<ApplyResult, StoreError> {
        snapshot.validate()?;
        let required_sources = snapshot_sources(snapshot);
        let tx = self
            .conn
            .transaction_with_behavior(rusqlite::TransactionBehavior::Immediate)?;
        authorize_tx(&tx, context, &required_sources)?;
        if let Some(existing) = load_stream_tx(&tx, &snapshot.stream_id)? {
            if existing.subscription_id != context.subscription_id
                || existing.host_id != context.host_id
                || existing.grant_id != context.grant_id
            {
                return Err(StoreError::StreamMismatch);
            }
            if snapshot.watermark < existing.last_range_id {
                return Err(StoreError::StaleSnapshot);
            }
        }
        let now_db = db_u64(received_at_ms)?;
        let generated_db = db_u64(snapshot.generated_at_ms)?;
        let watermark_db = db_u64(snapshot.watermark)?;
        let earliest_db = db_u64(snapshot.earliest_replayable)?;
        let host_generation_db = db_u64(u64::from(context.host_generation))?;
        let grant_revision_db = db_u64(u64::from(context.grant_revision))?;
        tx.execute(
            "INSERT INTO streams (
                stream_id, subscription_id, host_id, host_generation, watermark,
                earliest_replayable, grant_id, grant_revision, updated_at_ms
             ) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9)
             ON CONFLICT(stream_id) DO UPDATE SET
                subscription_id=excluded.subscription_id,
                host_id=excluded.host_id,
                host_generation=excluded.host_generation,
                watermark=excluded.watermark,
                earliest_replayable=excluded.earliest_replayable,
                grant_id=excluded.grant_id,
                grant_revision=excluded.grant_revision,
                updated_at_ms=excluded.updated_at_ms",
            params![
                snapshot.stream_id,
                context.subscription_id,
                context.host_id,
                host_generation_db,
                watermark_db,
                earliest_db,
                context.grant_id,
                grant_revision_db,
                now_db,
            ],
        )?;
        for source in &snapshot.sources {
            upsert_source_health_tx(&tx, &context.subscription_id, source)?;
        }

        let previous_task_ids = task_ids_for_stream_tx(&tx, &snapshot.stream_id)?;
        let current_task_ids: HashSet<&str> =
            snapshot.records.iter().map(|record| record.task_id.as_str()).collect();
        let mut suppressed_historical_notifications = 0usize;
        let mut enqueued_notifications = Vec::new();
        let mut latest_by_session: BTreeMap<&str, &TaskProjection> = BTreeMap::new();
        for record in &snapshot.records {
            upsert_task_tx(&tx, &snapshot.stream_id, context, record, now_db, 0)?;
            match record.notification_decision(&context.host_id) {
                Some(notification) if notification.kind == NotificationKind::Waiting => {
                    if !record.stale {
                        if insert_notification_tx(&tx, &notification, now_db)? {
                            enqueued_notifications.push(notification);
                        }
                    } else {
                        suppressed_historical_notifications += 1;
                    }
                }
                Some(_) => {
                    suppressed_historical_notifications += 1;
                }
                None => {}
            }
            if let Some(existing) = latest_by_session.get(record.canonical_session_id.as_str()) {
                if session_order(record) > session_order(existing) {
                    latest_by_session.insert(record.canonical_session_id.as_str(), record);
                }
            } else {
                latest_by_session.insert(record.canonical_session_id.as_str(), record);
            }
        }
        let mut suppressed_notifications = 0usize;
        for task_id in previous_task_ids {
            if !current_task_ids.contains(task_id.as_str()) {
                mark_resolved_tx(&tx, &task_id, now_db)?;
                suppressed_notifications += suppress_task_notifications_tx(&tx, &task_id, now_db)?;
            }
        }
        for record in snapshot.records.iter() {
            if let Some(latest) = latest_by_session.get(record.canonical_session_id.as_str()) {
                if latest.task_id == record.task_id {
                    let updated_db = db_u64(record.updated_at_ms)?;
                    tx.execute(
                        "INSERT INTO session_current (
                            canonical_session_id, task_id, turn_id, updated_at_ms
                         ) VALUES (?1, ?2, ?3, ?4)
                         ON CONFLICT(canonical_session_id) DO UPDATE SET
                            task_id=excluded.task_id,
                            turn_id=excluded.turn_id,
                            updated_at_ms=excluded.updated_at_ms
                         WHERE excluded.updated_at_ms >= session_current.updated_at_ms",
                        params![
                            record.canonical_session_id,
                            record.task_id,
                            record.turn_id,
                            updated_db
                        ],
                    )?;
                }
            }
        }
        tx.execute(
            "INSERT OR IGNORE INTO events (
                host_id, stream_id, range_id, watermark, observed_at_ms, kind, task_id, phase
             ) VALUES (?1, ?2, ?3, ?4, ?5, 'snapshot', NULL, NULL)",
            params![
                context.host_id,
                snapshot.stream_id,
                watermark_db,
                watermark_db,
                generated_db
            ],
        )?;
        tx.execute(
            "INSERT INTO receive_cursors (
                stream_id, watermark, last_range_id, grant_id, grant_revision, updated_at_ms
             ) VALUES (?1, ?2, ?2, ?3, ?4, ?5)
             ON CONFLICT(stream_id) DO UPDATE SET
                watermark=excluded.watermark,
                last_range_id=excluded.last_range_id,
                grant_id=excluded.grant_id,
                grant_revision=excluded.grant_revision,
                updated_at_ms=excluded.updated_at_ms",
            params![
                snapshot.stream_id,
                watermark_db,
                context.grant_id,
                grant_revision_db,
                now_db
            ],
        )?;
        tx.commit()?;
        Ok(ApplyResult {
            applied: true,
            duplicate: false,
            watermark: snapshot.watermark,
            enqueued_notifications,
            stale_updates: 0,
            suppressed_notifications,
            suppressed_historical_notifications,
        })
    }

    pub fn apply_delta(
        &mut self,
        context: &StreamContext,
        delta: &Delta,
        mode: ApplyMode,
        received_at_ms: u64,
    ) -> Result<ApplyResult, StoreError> {
        delta.validate()?;
        let required_sources = delta_sources(delta);
        let tx = self
            .conn
            .transaction_with_behavior(rusqlite::TransactionBehavior::Immediate)?;
        authorize_tx(&tx, context, &required_sources)?;
        let Some(cursor) = load_cursor_tx(&tx, &delta.stream_id)? else {
            return Err(StoreError::ResyncRequired("missing_snapshot"));
        };
        if cursor.host_id != context.host_id || cursor.subscription_id != context.subscription_id {
            return Err(StoreError::ResyncRequired("stream_identity"));
        }
        if cursor.grant_id != context.grant_id {
            return Err(StoreError::ResyncRequired("grant_changed"));
        }
        if u64::from(context.grant_revision) < u64::from(cursor.grant_revision) {
            return Err(AuthError::RevisionRollback.into());
        }
        if u64::from(context.grant_revision) > u64::from(cursor.grant_revision) {
            return Err(StoreError::ResyncRequired("grant_revision_changed"));
        }
        if delta.stream_id != cursor.stream_id {
            return Err(StoreError::StreamMismatch);
        }
        if delta.watermark < cursor.watermark {
            return Err(StoreError::ResyncRequired("watermark_rollback"));
        }
        if delta.range_id <= cursor.last_range_id {
            if delta.watermark <= cursor.watermark {
                return Ok(ApplyResult::duplicate(cursor.watermark));
            }
            return Err(StoreError::ResyncRequired("range_overlap"));
        }
        if delta.range_id > cursor.last_range_id.saturating_add(1) {
            return Err(StoreError::ResyncRequired("range_gap"));
        }

        let now_db = db_u64(received_at_ms)?;
        let observed_db = db_u64(delta.observed_at_ms)?;
        let range_db = db_u64(delta.range_id)?;
        let watermark_db = db_u64(delta.watermark)?;
        let grant_revision_db = db_u64(u64::from(context.grant_revision))?;
        for source in &delta.sources {
            upsert_source_health_tx(&tx, &context.subscription_id, source)?;
        }

        let resolved_set: HashSet<&str> =
            delta.resolved_task_ids.iter().map(String::as_str).collect();
        let mut applied_records: Vec<(TaskProjection, Option<Phase>, bool)> = Vec::new();
        let mut stale_updates = 0usize;
        for record in &delta.upserted {
            let existing = load_task_tx(&tx, &record.task_id)?;
            if let Some(existing) = &existing {
                if existing.projection.updated_at_ms > record.updated_at_ms {
                    stale_updates += 1;
                    continue;
                }
            }
            let current = load_session_current_tx(&tx, &record.canonical_session_id)?;
            let late_history = current.as_ref().is_some_and(|current| {
                current.task_id != record.task_id && record.updated_at_ms < current.updated_at_ms
            });
            upsert_task_tx(&tx, &delta.stream_id, context, record, now_db, 0)?;
            if !late_history
                && !resolved_set.contains(record.task_id.as_str())
                && current.as_ref().is_none_or(|current| {
                    current.task_id == record.task_id
                        || record.updated_at_ms >= current.updated_at_ms
                })
            {
                let updated_db = db_u64(record.updated_at_ms)?;
                tx.execute(
                    "INSERT INTO session_current (
                        canonical_session_id, task_id, turn_id, updated_at_ms
                     ) VALUES (?1, ?2, ?3, ?4)
                     ON CONFLICT(canonical_session_id) DO UPDATE SET
                        task_id=excluded.task_id,
                        turn_id=excluded.turn_id,
                        updated_at_ms=excluded.updated_at_ms
                     WHERE excluded.updated_at_ms >= session_current.updated_at_ms",
                    params![
                        record.canonical_session_id,
                        record.task_id,
                        record.turn_id,
                        updated_db
                    ],
                )?;
            }
            applied_records.push((
                record.clone(),
                existing.as_ref().map(|task| task.projection.phase),
                late_history,
            ));
        }
        let mut suppressed_notifications = 0usize;
        for task_id in &delta.resolved_task_ids {
            mark_resolved_tx(&tx, task_id, now_db)?;
            suppressed_notifications += suppress_task_notifications_tx(&tx, task_id, now_db)?;
        }

        let mut enqueued_notifications = Vec::new();
        let mut suppressed_historical_notifications = 0usize;
        for (record, previous_phase, late_history) in &applied_records {
            if *late_history || resolved_set.contains(record.task_id.as_str()) {
                suppressed_historical_notifications += 1;
                continue;
            }
            let Some(notification) = record.notification_decision(&context.host_id) else {
                continue;
            };
            if record.stale
                || (mode == ApplyMode::Reconcile
                    && notification.kind != NotificationKind::Waiting)
            {
                suppressed_notifications += 1;
                continue;
            }
            if notification.kind == NotificationKind::Completed
                && previous_phase.is_some_and(|phase| phase.is_terminal())
            {
                suppressed_notifications += 1;
                continue;
            }
            if insert_notification_tx(&tx, &notification, now_db)? {
                enqueued_notifications.push(notification);
            }
        }
        for notification in &delta.notifications {
            if resolved_set.contains(notification.task_id.as_str())
                || (mode == ApplyMode::Reconcile
                    && notification.kind != NotificationKind::Waiting)
            {
                suppressed_notifications += 1;
                continue;
            }
            let Some(task) = load_task_tx(&tx, &notification.task_id)? else {
                suppressed_notifications += 1;
                continue;
            };
            if task.resolved || task.projection.stale {
                suppressed_notifications += 1;
                continue;
            }
            if insert_notification_tx(&tx, notification, now_db)? {
                enqueued_notifications.push(notification.clone());
            }
        }

        tx.execute(
            "INSERT OR IGNORE INTO events (
                host_id, stream_id, range_id, watermark, observed_at_ms, kind, task_id, phase
             ) VALUES (?1, ?2, ?3, ?4, ?5, 'delta', ?6, ?7)",
            params![
                context.host_id,
                delta.stream_id,
                range_db,
                watermark_db,
                observed_db,
                single_task_id(delta),
                single_phase(delta),
            ],
        )?;
        tx.execute(
            "UPDATE streams
             SET watermark=?1, earliest_replayable=MAX(earliest_replayable, ?2),
                 grant_revision=?3, updated_at_ms=?4
             WHERE stream_id=?5",
            params![
                watermark_db,
                db_u64(cursor.earliest_replayable)?,
                grant_revision_db,
                now_db,
                delta.stream_id
            ],
        )?;
        tx.execute(
            "UPDATE receive_cursors
             SET watermark=?1, last_range_id=?2, grant_revision=?3, updated_at_ms=?4
             WHERE stream_id=?5",
            params![
                watermark_db,
                range_db,
                grant_revision_db,
                now_db,
                delta.stream_id
            ],
        )?;
        tx.commit()?;
        Ok(ApplyResult {
            applied: true,
            duplicate: false,
            watermark: delta.watermark.max(cursor.watermark),
            enqueued_notifications,
            stale_updates,
            suppressed_notifications,
            suppressed_historical_notifications,
        })
    }

    pub fn tasks(&self, include_resolved: bool) -> Result<Vec<StoredTask>, StoreError> {
        let sql = if include_resolved {
            "SELECT task_id, stream_id, host_generation, canonical_session_id, turn_id,
                    source, host_alias, project_alias, session_alias, phase, wait_reason,
                    confidence, coverage, observed_at_ms, updated_at_ms, last_progress_at_ms,
                    actionable, stale, resolved, first_seen_at_ms
             FROM tasks ORDER BY resolved ASC, actionable DESC, updated_at_ms DESC, task_id ASC"
        } else {
            "SELECT task_id, stream_id, host_generation, canonical_session_id, turn_id,
                    source, host_alias, project_alias, session_alias, phase, wait_reason,
                    confidence, coverage, observed_at_ms, updated_at_ms, last_progress_at_ms,
                    actionable, stale, resolved, first_seen_at_ms
             FROM tasks WHERE resolved=0
             ORDER BY actionable DESC, updated_at_ms DESC, task_id ASC"
        };
        let mut statement = self.conn.prepare(sql)?;
        let rows = statement.query_map([], stored_task_from_row)?;
        let mut tasks = Vec::new();
        for row in rows {
            tasks.push(row?);
        }
        Ok(tasks)
    }

    pub fn task(&self, task_id: &str) -> Result<Option<StoredTask>, StoreError> {
        load_task_conn(&self.conn, task_id)
    }

    pub fn session_cursor(&self, canonical_session_id: &str) -> Result<Option<SessionCursor>, StoreError> {
        load_session_current_conn(&self.conn, canonical_session_id)
    }

    pub fn cursor(&self, stream_id: &str) -> Result<Option<CursorState>, StoreError> {
        load_cursor_conn(&self.conn, stream_id)
    }

    pub fn source_health(
        &self,
        subscription_id: &str,
    ) -> Result<Vec<crate::model::SourceHealth>, StoreError> {
        let mut statement = self.conn.prepare(
            "SELECT source, health_status, host_version, coverage, confidence, observed_at_ms
             FROM source_health WHERE subscription_id=?1 ORDER BY source",
        )?;
        let rows = statement.query_map(params![subscription_id], source_health_from_row)?;
        let mut sources = Vec::new();
        for row in rows {
            sources.push(row?);
        }
        Ok(sources)
    }

    pub fn notifications(
        &self,
        status: Option<&str>,
    ) -> Result<Vec<StoredNotification>, StoreError> {
        let mut notifications = Vec::new();
        if let Some(status) = status {
            let mut statement = self.conn.prepare(
                "SELECT dedupe_key, kind, task_id, created_at_ms, actionable, status, updated_at_ms
                 FROM notifications WHERE status=?1 ORDER BY created_at_ms, dedupe_key",
            )?;
            let rows = statement.query_map(params![status], stored_notification_from_row)?;
            for row in rows {
                notifications.push(row?);
            }
        } else {
            let mut statement = self.conn.prepare(
                "SELECT dedupe_key, kind, task_id, created_at_ms, actionable, status, updated_at_ms
                 FROM notifications ORDER BY created_at_ms, dedupe_key",
            )?;
            let rows = statement.query_map([], stored_notification_from_row)?;
            for row in rows {
                notifications.push(row?);
            }
        }
        Ok(notifications)
    }

    pub fn mark_notification_delivered(
        &mut self,
        dedupe_key: &str,
        now_ms: u64,
    ) -> Result<bool, StoreError> {
        let changed = self.conn.execute(
            "UPDATE notifications SET status='delivered', updated_at_ms=?1
             WHERE dedupe_key=?2 AND status='pending'",
            params![db_u64(now_ms)?, dedupe_key],
        )?;
        Ok(changed == 1)
    }

    pub fn event_count(&self) -> Result<u64, StoreError> {
        let count: i64 = self
            .conn
            .query_row("SELECT COUNT(*) FROM events", [], |row| row.get(0))?;
        u64_from(count)
    }

    pub fn purge_events_before(&mut self, cutoff_ms: u64) -> Result<usize, StoreError> {
        let tx = self
            .conn
            .transaction_with_behavior(rusqlite::TransactionBehavior::Immediate)?;
        let cutoff_db = db_u64(cutoff_ms)?;
        let deleted = tx.execute(
            "DELETE FROM events WHERE observed_at_ms < ?1",
            params![cutoff_db],
        )?;
        let stream_ids = {
            let mut statement = tx.prepare("SELECT stream_id, host_id FROM streams")?;
            let rows = statement.query_map([], |row| {
                Ok((row.get::<_, String>(0)?, row.get::<_, String>(1)?))
            })?;
            let mut values = Vec::new();
            for row in rows {
                values.push(row?);
            }
            values
        };
        for (stream_id, host_id) in stream_ids {
            let next: Option<i64> = tx
                .query_row(
                    "SELECT MIN(range_id) FROM events WHERE stream_id=?1 AND host_id=?2",
                    params![stream_id, host_id],
                    |row| row.get(0),
                )
                .optional()?
                .flatten();
            let earliest_db = if let Some(next) = next {
                next
            } else {
                let watermark: i64 = tx.query_row(
                    "SELECT watermark FROM streams WHERE stream_id=?1",
                    params![stream_id],
                    |row| row.get(0),
                )?;
                watermark.saturating_add(1)
            };
            tx.execute(
                "UPDATE streams SET earliest_replayable=MAX(earliest_replayable, ?1)
                 WHERE stream_id=?2",
                params![earliest_db, stream_id],
            )?;
        }
        tx.commit()?;
        Ok(deleted)
    }

    pub fn enqueue_outbox_delta(
        &mut self,
        delta: &Delta,
        created_at_ms: u64,
    ) -> Result<bool, StoreError> {
        delta.validate()?;
        let payload_json = serde_json::to_string(delta)?;
        if payload_json.len() > 131_072 {
            return Err(StoreError::Corrupt("outbox payload exceeds bound".into()));
        }
        let changed = self.conn.execute(
            "INSERT OR IGNORE INTO pending_outbox (
                stream_id, range_id, watermark, payload_json, created_at_ms, sent_at_ms
             ) VALUES (?1, ?2, ?3, ?4, ?5, NULL)",
            params![
                delta.stream_id,
                db_u64(delta.range_id)?,
                db_u64(delta.watermark)?,
                payload_json,
                db_u64(created_at_ms)?
            ],
        )?;
        Ok(changed == 1)
    }

    pub fn pending_outbox(&self, limit: usize) -> Result<Vec<PendingOutbox>, StoreError> {
        let mut statement = self.conn.prepare(
            "SELECT id, stream_id, range_id, watermark, payload_json, created_at_ms
             FROM pending_outbox WHERE sent_at_ms IS NULL
             ORDER BY id ASC LIMIT ?1",
        )?;
        let rows = statement.query_map(params![db_u64(limit as u64)?], outbox_from_row)?;
        let mut pending = Vec::new();
        for row in rows {
            pending.push(row?);
        }
        Ok(pending)
    }

    pub fn mark_outbox_sent(
        &mut self,
        stream_id: &str,
        range_id: u64,
        sent_at_ms: u64,
    ) -> Result<bool, StoreError> {
        let changed = self.conn.execute(
            "UPDATE pending_outbox SET sent_at_ms=?1
             WHERE stream_id=?2 AND range_id=?3 AND sent_at_ms IS NULL",
            params![
                db_u64(sent_at_ms)?,
                stream_id,
                db_u64(range_id)?
            ],
        )?;
        Ok(changed == 1)
    }
}

fn snapshot_sources(snapshot: &Snapshot) -> Vec<SourceKind> {
    let mut sources = Vec::new();
    for source in &snapshot.sources {
        if !sources.contains(&source.source) {
            sources.push(source.source);
        }
    }
    for record in &snapshot.records {
        if !sources.contains(&record.source) {
            sources.push(record.source);
        }
    }
    sources
}

fn delta_sources(delta: &Delta) -> Vec<SourceKind> {
    let mut sources = Vec::new();
    for source in &delta.sources {
        if !sources.contains(&source.source) {
            sources.push(source.source);
        }
    }
    for record in &delta.upserted {
        if !sources.contains(&record.source) {
            sources.push(record.source);
        }
    }
    sources
}

fn session_order(record: &TaskProjection) -> (u64, u8) {
    let priority = match record.phase {
        Phase::WaitingApproval | Phase::WaitingInput => 4,
        Phase::Failed | Phase::Limited => 3,
        Phase::Running | Phase::Background => 2,
        Phase::Completed => 1,
        _ => 0,
    };
    (record.updated_at_ms, priority)
}

fn single_task_id(delta: &Delta) -> Option<&str> {
    if delta.upserted.len() == 1 && delta.resolved_task_ids.is_empty() {
        Some(delta.upserted[0].task_id.as_str())
    } else {
        None
    }
}

fn single_phase(delta: &Delta) -> Option<String> {
    if delta.upserted.len() == 1 && delta.resolved_task_ids.is_empty() {
        enum_to_text(&delta.upserted[0].phase).ok()
    } else {
        None
    }
}

fn authorize_tx(
    tx: &Transaction<'_>,
    context: &StreamContext,
    required_sources: &[SourceKind],
) -> Result<GrantRecord, StoreError> {
    let record = load_grant_opt_tx(tx, &context.grant_id)?
        .ok_or(AuthError::Unauthorized)?;
    if record.status != GrantStatus::Active {
        return Err(AuthError::Revoked.into());
    }
    if record.is_expired(context.now_ms) {
        return Err(AuthError::Expired.into());
    }
    if record.host_generation != context.host_generation {
        return Err(AuthError::HostGenerationChanged.into());
    }
    if context.grant_revision < record.revision {
        return Err(AuthError::RevisionRollback.into());
    }
    if context.grant_revision > record.revision {
        return Err(AuthError::RevisionConflict.into());
    }
    if required_sources
        .iter()
        .any(|source| !GrantEngine::scope_allows_source(&record, *source))
    {
        return Err(AuthError::Unauthorized.into());
    }
    Ok(record)
}

fn upsert_grant_tx(tx: &Transaction<'_>, record: &GrantRecord) -> Result<(), StoreError> {
    let scopes_json = serde_json::to_string(&record.scopes)?;
    tx.execute(
        "INSERT INTO grants (
            grant_id, subject_device_id, issuer_device_id, direction, purpose,
            revision, issued_at_ms, expires_at_ms, scopes_json, status,
            revoked_at_ms, revoke_reason, host_generation
         ) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12, ?13)
         ON CONFLICT(grant_id) DO UPDATE SET
            subject_device_id=excluded.subject_device_id,
            issuer_device_id=excluded.issuer_device_id,
            direction=excluded.direction,
            purpose=excluded.purpose,
            revision=excluded.revision,
            issued_at_ms=excluded.issued_at_ms,
            expires_at_ms=excluded.expires_at_ms,
            scopes_json=excluded.scopes_json,
            status=excluded.status,
            revoked_at_ms=excluded.revoked_at_ms,
            revoke_reason=excluded.revoke_reason,
            host_generation=excluded.host_generation",
        params![
            record.grant_id,
            record.subject_device_id,
            record.issuer_device_id,
            enum_to_text(&record.direction)?,
            enum_to_text(&record.purpose)?,
            db_u64(u64::from(record.revision))?,
            db_u64(record.issued_at_ms)?,
            db_u64(record.expires_at_ms)?,
            scopes_json,
            enum_to_text(&record.status)?,
            record
                .revoked_at_ms
                .map(db_u64)
                .transpose()?,
            record.revoke_reason,
            db_u64(u64::from(record.host_generation))?,
        ],
    )?;
    Ok(())
}

fn load_grant_opt_tx(
    tx: &Transaction<'_>,
    grant_id: &str,
) -> Result<Option<GrantRecord>, StoreError> {
    load_grant_opt_conn(tx, grant_id)
}

fn load_grant_opt_conn(
    conn: &Connection,
    grant_id: &str,
) -> Result<Option<GrantRecord>, StoreError> {
    conn.query_row(
        "SELECT grant_id, subject_device_id, issuer_device_id, direction, purpose,
                revision, issued_at_ms, expires_at_ms, scopes_json, status,
                revoked_at_ms, revoke_reason, host_generation
         FROM grants WHERE grant_id=?1",
        params![grant_id],
        grant_from_row,
    )
    .optional()
    .map_err(StoreError::from)
}

fn grant_from_row(row: &rusqlite::Row<'_>) -> rusqlite::Result<GrantRecord> {
    let scopes_json: String = row.get(8)?;
    let scopes: Vec<String> =
        serde_json::from_str(&scopes_json).map_err(|error| sql_row_error(error.into()))?;
    let revoked_at_ms: Option<i64> = row.get(10)?;
    Ok(GrantRecord {
        grant_id: row.get(0)?,
        subject_device_id: row.get(1)?,
        issuer_device_id: row.get(2)?,
        direction: enum_from_text(row.get::<_, String>(3)?.as_str())
            .map_err(sql_row_error)?,
        purpose: enum_from_text(row.get::<_, String>(4)?.as_str()).map_err(sql_row_error)?,
        revision: u32_from(row.get::<_, i64>(5)?).map_err(sql_row_error)?,
        issued_at_ms: u64_from(row.get::<_, i64>(6)?).map_err(sql_row_error)?,
        expires_at_ms: u64_from(row.get::<_, i64>(7)?).map_err(sql_row_error)?,
        scopes,
        status: enum_from_text(row.get::<_, String>(9)?.as_str()).map_err(sql_row_error)?,
        revoked_at_ms: revoked_at_ms
            .map(u64_from)
            .transpose()
            .map_err(sql_row_error)?,
        revoke_reason: row.get(11)?,
        host_generation: u32_from(row.get::<_, i64>(12)?).map_err(sql_row_error)?,
    })
}

fn upsert_source_health_tx(
    tx: &Transaction<'_>,
    subscription_id: &str,
    source: &crate::model::SourceHealth,
) -> Result<(), StoreError> {
    tx.execute(
        "INSERT INTO source_health (
            subscription_id, source, health_status, host_version, coverage,
            confidence, observed_at_ms
         ) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7)
         ON CONFLICT(subscription_id, source) DO UPDATE SET
            health_status=excluded.health_status,
            host_version=excluded.host_version,
            coverage=excluded.coverage,
            confidence=excluded.confidence,
            observed_at_ms=excluded.observed_at_ms
         WHERE excluded.observed_at_ms >= source_health.observed_at_ms",
        params![
            subscription_id,
            enum_to_text(&source.source)?,
            enum_to_text(&source.status)?,
            source.host_version,
            source.coverage,
            enum_to_text(&source.confidence)?,
            db_u64(source.observed_at_ms)?,
        ],
    )?;
    Ok(())
}

fn upsert_task_tx(
    tx: &Transaction<'_>,
    stream_id: &str,
    context: &StreamContext,
    record: &TaskProjection,
    now_db: i64,
    resolved: i64,
) -> Result<(), StoreError> {
    let first_seen: i64 = tx
        .query_row(
            "SELECT first_seen_at_ms FROM tasks WHERE task_id=?1",
            params![record.task_id],
            |row| row.get(0),
        )
        .optional()?
        .unwrap_or(now_db);
    tx.execute(
        "INSERT INTO tasks (
            task_id, stream_id, host_generation, canonical_session_id, turn_id,
            source, host_alias, project_alias, session_alias, phase, wait_reason,
            confidence, coverage, observed_at_ms, updated_at_ms, last_progress_at_ms,
            actionable, stale, resolved, first_seen_at_ms
         ) VALUES (
            ?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11,
            ?12, ?13, ?14, ?15, ?16, ?17, ?18, ?19, ?20
         )
         ON CONFLICT(task_id) DO UPDATE SET
            stream_id=excluded.stream_id,
            host_generation=excluded.host_generation,
            canonical_session_id=excluded.canonical_session_id,
            turn_id=excluded.turn_id,
            source=excluded.source,
            host_alias=excluded.host_alias,
            project_alias=excluded.project_alias,
            session_alias=excluded.session_alias,
            phase=excluded.phase,
            wait_reason=excluded.wait_reason,
            confidence=excluded.confidence,
            coverage=excluded.coverage,
            observed_at_ms=excluded.observed_at_ms,
            updated_at_ms=excluded.updated_at_ms,
            last_progress_at_ms=excluded.last_progress_at_ms,
            actionable=excluded.actionable,
            stale=excluded.stale,
            resolved=excluded.resolved
         WHERE excluded.updated_at_ms >= tasks.updated_at_ms",
        params![
            record.task_id,
            stream_id,
            db_u64(u64::from(context.host_generation))?,
            record.canonical_session_id,
            record.turn_id,
            enum_to_text(&record.source)?,
            record.host_alias,
            record.project_alias,
            record.session_alias,
            enum_to_text(&record.phase)?,
            enum_to_text(&record.wait_reason)?,
            enum_to_text(&record.confidence)?,
            record.coverage,
            db_u64(record.observed_at_ms)?,
            db_u64(record.updated_at_ms)?,
            db_u64(record.last_progress_at_ms)?,
            i64::from(record.actionable),
            i64::from(record.stale),
            resolved,
            first_seen,
        ],
    )?;
    Ok(())
}

fn insert_notification_tx(
    tx: &Transaction<'_>,
    notification: &Notification,
    now_db: i64,
) -> Result<bool, StoreError> {
    notification.validate()?;
    let changed = tx.execute(
        "INSERT OR IGNORE INTO notifications (
            dedupe_key, kind, task_id, created_at_ms, actionable, status, updated_at_ms
         ) VALUES (?1, ?2, ?3, ?4, ?5, 'pending', ?6)",
        params![
            notification.dedupe_key,
            enum_to_text(&notification.kind)?,
            notification.task_id,
            db_u64(notification.created_at_ms)?,
            i64::from(notification.actionable),
            now_db,
        ],
    )?;
    Ok(changed == 1)
}

fn mark_resolved_tx(tx: &Transaction<'_>, task_id: &str, now_db: i64) -> Result<(), StoreError> {
    tx.execute(
        "UPDATE tasks SET resolved=1, actionable=0, stale=1, observed_at_ms=MAX(observed_at_ms, ?1)
         WHERE task_id=?2",
        params![now_db, task_id],
    )?;
    Ok(())
}

fn suppress_task_notifications_tx(
    tx: &Transaction<'_>,
    task_id: &str,
    now_db: i64,
) -> Result<usize, StoreError> {
    Ok(tx.execute(
        "UPDATE notifications SET status='suppressed', updated_at_ms=?1
         WHERE task_id=?2 AND status='pending'",
        params![now_db, task_id],
    )?)
}

fn task_ids_for_stream_tx(
    tx: &Transaction<'_>,
    stream_id: &str,
) -> Result<Vec<String>, StoreError> {
    let mut statement = tx.prepare("SELECT task_id FROM tasks WHERE stream_id=?1")?;
    let rows = statement.query_map(params![stream_id], |row| row.get(0))?;
    let mut task_ids = Vec::new();
    for row in rows {
        task_ids.push(row?);
    }
    Ok(task_ids)
}

fn load_stream_tx(
    tx: &Transaction<'_>,
    stream_id: &str,
) -> Result<Option<CursorState>, StoreError> {
    load_cursor_conn(tx, stream_id)
}

fn load_cursor_tx(
    tx: &Transaction<'_>,
    stream_id: &str,
) -> Result<Option<CursorState>, StoreError> {
    load_cursor_conn(tx, stream_id)
}

fn load_cursor_conn(
    conn: &Connection,
    stream_id: &str,
) -> Result<Option<CursorState>, StoreError> {
    conn.query_row(
        "SELECT s.stream_id, s.host_id, c.watermark, c.last_range_id,
                s.earliest_replayable, c.grant_id, c.grant_revision, c.updated_at_ms,
                s.subscription_id
         FROM receive_cursors c
         JOIN streams s ON s.stream_id = c.stream_id
         WHERE c.stream_id=?1",
        params![stream_id],
        cursor_from_row,
    )
    .optional()
    .map_err(StoreError::from)
}

fn cursor_from_row(row: &rusqlite::Row<'_>) -> rusqlite::Result<CursorState> {
    Ok(CursorState {
        stream_id: row.get(0)?,
        host_id: row.get(1)?,
        watermark: u64_from(row.get::<_, i64>(2)?).map_err(sql_row_error)?,
        last_range_id: u64_from(row.get::<_, i64>(3)?).map_err(sql_row_error)?,
        earliest_replayable: u64_from(row.get::<_, i64>(4)?).map_err(sql_row_error)?,
        grant_id: row.get(5)?,
        grant_revision: u32_from(row.get::<_, i64>(6)?).map_err(sql_row_error)?,
        updated_at_ms: u64_from(row.get::<_, i64>(7)?).map_err(sql_row_error)?,
        subscription_id: row.get(8)?,
    })
}

fn load_task_tx(
    tx: &Transaction<'_>,
    task_id: &str,
) -> Result<Option<StoredTask>, StoreError> {
    load_task_conn(tx, task_id)
}

fn load_task_conn(
    conn: &Connection,
    task_id: &str,
) -> Result<Option<StoredTask>, StoreError> {
    conn.query_row(
        "SELECT task_id, stream_id, host_generation, canonical_session_id, turn_id,
                source, host_alias, project_alias, session_alias, phase, wait_reason,
                confidence, coverage, observed_at_ms, updated_at_ms, last_progress_at_ms,
                actionable, stale, resolved, first_seen_at_ms
         FROM tasks WHERE task_id=?1",
        params![task_id],
        stored_task_from_row,
    )
    .optional()
    .map_err(StoreError::from)
}

fn stored_task_from_row(row: &rusqlite::Row<'_>) -> rusqlite::Result<StoredTask> {
    Ok(StoredTask {
        projection: TaskProjection {
            task_id: row.get(0)?,
            canonical_session_id: row.get(3)?,
            turn_id: row.get(4)?,
            source: enum_from_text(row.get::<_, String>(5)?.as_str())
                .map_err(sql_row_error)?,
            host_alias: row.get(6)?,
            project_alias: row.get(7)?,
            session_alias: row.get(8)?,
            phase: enum_from_text(row.get::<_, String>(9)?.as_str())
                .map_err(sql_row_error)?,
            wait_reason: enum_from_text(row.get::<_, String>(10)?.as_str())
                .map_err(sql_row_error)?,
            confidence: enum_from_text(row.get::<_, String>(11)?.as_str())
                .map_err(sql_row_error)?,
            coverage: row.get(12)?,
            observed_at_ms: u64_from(row.get::<_, i64>(13)?).map_err(sql_row_error)?,
            updated_at_ms: u64_from(row.get::<_, i64>(14)?).map_err(sql_row_error)?,
            last_progress_at_ms: u64_from(row.get::<_, i64>(15)?).map_err(sql_row_error)?,
            actionable: row.get::<_, i64>(16)? != 0,
            stale: row.get::<_, i64>(17)? != 0,
        },
        stream_id: row.get(1)?,
        host_generation: u32_from(row.get::<_, i64>(2)?).map_err(sql_row_error)?,
        resolved: row.get::<_, i64>(18)? != 0,
        first_seen_at_ms: u64_from(row.get::<_, i64>(19)?).map_err(sql_row_error)?,
    })
}

fn stored_notification_from_row(
    row: &rusqlite::Row<'_>,
) -> rusqlite::Result<StoredNotification> {
    Ok(StoredNotification {
        notification: Notification {
            dedupe_key: row.get(0)?,
            kind: enum_from_text(row.get::<_, String>(1)?.as_str())
                .map_err(sql_row_error)?,
            task_id: row.get(2)?,
            created_at_ms: u64_from(row.get::<_, i64>(3)?).map_err(sql_row_error)?,
            actionable: row.get::<_, i64>(4)? != 0,
        },
        status: row.get(5)?,
        updated_at_ms: u64_from(row.get::<_, i64>(6)?).map_err(sql_row_error)?,
    })
}

fn source_health_from_row(
    row: &rusqlite::Row<'_>,
) -> rusqlite::Result<crate::model::SourceHealth> {
    Ok(crate::model::SourceHealth {
        source: enum_from_text::<SourceKind>(row.get::<_, String>(0)?.as_str())
            .map_err(sql_row_error)?,
        status: enum_from_text::<SourceHealthStatus>(row.get::<_, String>(1)?.as_str())
            .map_err(sql_row_error)?,
        host_version: row.get(2)?,
        coverage: row.get(3)?,
        confidence: enum_from_text::<Confidence>(row.get::<_, String>(4)?.as_str())
            .map_err(sql_row_error)?,
        observed_at_ms: u64_from(row.get::<_, i64>(5)?).map_err(sql_row_error)?,
    })
}

fn outbox_from_row(row: &rusqlite::Row<'_>) -> rusqlite::Result<PendingOutbox> {
    Ok(PendingOutbox {
        id: row.get(0)?,
        stream_id: row.get(1)?,
        range_id: u64_from(row.get::<_, i64>(2)?).map_err(sql_row_error)?,
        watermark: u64_from(row.get::<_, i64>(3)?).map_err(sql_row_error)?,
        payload_json: row.get(4)?,
        created_at_ms: u64_from(row.get::<_, i64>(5)?).map_err(sql_row_error)?,
    })
}

fn load_session_current_conn(
    conn: &Connection,
    canonical_session_id: &str,
) -> Result<Option<SessionCursor>, StoreError> {
    conn.query_row(
        "SELECT task_id, turn_id, updated_at_ms FROM session_current
         WHERE canonical_session_id=?1",
        params![canonical_session_id],
        |row| {
            Ok(SessionCursor {
                task_id: row.get(0)?,
                turn_id: row.get(1)?,
                updated_at_ms: u64_from(row.get::<_, i64>(2)?).map_err(sql_row_error)?,
            })
        },
    )
    .optional()
    .map_err(StoreError::from)
}

fn load_session_current_tx(
    tx: &Transaction<'_>,
    canonical_session_id: &str,
) -> Result<Option<SessionCursor>, StoreError> {
    load_session_current_conn(tx, canonical_session_id)
}

fn enum_to_text<T: Serialize>(value: &T) -> Result<String, StoreError> {
    match serde_json::to_value(value)? {
        Value::String(text) => Ok(text),
        _ => Err(StoreError::Corrupt("enum did not encode as string".into())),
    }
}

fn enum_from_text<T: DeserializeOwned>(text: &str) -> Result<T, StoreError> {
    serde_json::from_value(Value::String(text.to_string()))
        .map_err(|error| StoreError::Corrupt(error.to_string()))
}

fn db_u64(value: u64) -> Result<i64, StoreError> {
    i64::try_from(value).map_err(|_| StoreError::Corrupt("integer overflow".into()))
}

fn u64_from(value: i64) -> Result<u64, StoreError> {
    u64::try_from(value).map_err(|_| StoreError::Corrupt("negative integer".into()))
}

fn u32_from(value: i64) -> Result<u32, StoreError> {
    u32::try_from(value).map_err(|_| StoreError::Corrupt("integer out of range".into()))
}

fn sql_row_error(error: StoreError) -> rusqlite::Error {
    rusqlite::Error::FromSqlConversionFailure(
        0,
        rusqlite::types::Type::Text,
        Box::new(error),
    )
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::auth::{
        AuthContext, Direction, GrantRequest, NegotiatedCapabilities, Purpose,
        STATUS_READ_SCOPE,
    };
    use crate::model::WaitReason;
    use tempfile::tempdir;

    fn auth_context() -> AuthContext {
        AuthContext {
            local_device_id: "host-1".into(),
            peer_device_id: "observer-1".into(),
            peer_paired: true,
            host_generation: 7,
            negotiated: Some(NegotiatedCapabilities::m1()),
        }
    }

    fn grant_request(expected_revision: u32) -> GrantRequest {
        GrantRequest {
            device_id: "observer-1".into(),
            direction: Direction::HostToObserver,
            purpose: Purpose::StatusProjection,
            expected_revision,
            expires_at_ms: 100_000,
            scopes: vec![STATUS_READ_SCOPE.into(), "codex".into()],
            nonce: vec![9; 16],
        }
    }

    fn grant(store: &mut Store) -> GrantRecord {
        store
            .approve_and_save_grant(&auth_context(), &grant_request(0), 1_000)
            .unwrap()
    }

    fn context(grant: &GrantRecord, now_ms: u64) -> StreamContext {
        StreamContext {
            host_id: "host-1".into(),
            subscription_id: "sub-1".into(),
            host_generation: 7,
            grant_id: grant.grant_id.clone(),
            grant_revision: grant.revision,
            now_ms,
        }
    }

    fn projection(
        task_id: &str,
        turn_id: &str,
        phase: Phase,
        wait_reason: WaitReason,
        updated_at_ms: u64,
    ) -> TaskProjection {
        TaskProjection {
            task_id: task_id.into(),
            canonical_session_id: "session-1".into(),
            turn_id: turn_id.into(),
            source: SourceKind::Codex,
            host_alias: "Home Mac".into(),
            project_alias: "示例项目".into(),
            session_alias: "会话 1".into(),
            phase,
            wait_reason,
            confidence: Confidence::Confirmed,
            coverage: "loaded turns".into(),
            observed_at_ms: updated_at_ms.saturating_sub(1),
            updated_at_ms,
            last_progress_at_ms: updated_at_ms.saturating_sub(2),
            actionable: phase.is_waiting(),
            stale: false,
        }
    }

    fn snapshot(records: Vec<TaskProjection>) -> Snapshot {
        Snapshot {
            stream_id: "stream-1".into(),
            watermark: 10,
            earliest_replayable: 1,
            generated_at_ms: 10_000,
            sources: vec![crate::model::SourceHealth {
                source: SourceKind::Codex,
                status: SourceHealthStatus::Ok,
                host_version: "codex 0.172.0".into(),
                coverage: "loaded turns".into(),
                confidence: Confidence::Confirmed,
                observed_at_ms: 9_900,
            }],
            records,
        }
    }

    #[test]
    fn database_uses_wal_and_contains_no_body_columns() {
        let dir = tempdir().unwrap();
        let path = dir.path().join("monitor.sqlite");
        let store = Store::open(&path).unwrap();
        assert_eq!(store.journal_mode().unwrap().to_ascii_lowercase(), "wal");
        assert_eq!(store.integrity_check().unwrap(), "ok");
        for table in ["tasks", "events", "notifications", "pending_outbox"] {
            let columns = store.schema_columns(table).unwrap();
            for forbidden in ["body", "prompt", "command", "clipboard", "path", "secret"] {
                assert!(
                    columns.iter().all(|column| column != forbidden),
                    "{table} unexpectedly contains {forbidden}"
                );
            }
        }
    }

    #[test]
    fn snapshot_deduplicates_waiting_and_suppresses_historical_completion() {
        let mut store = Store::open_in_memory().unwrap();
        let granted = grant(&mut store);
        let ctx = context(&granted, 20_000);
        let snap = snapshot(vec![
            projection(
                "task-wait",
                "turn-1",
                Phase::WaitingApproval,
                WaitReason::Approval,
                11_000,
            ),
            projection(
                "task-done",
                "turn-2",
                Phase::Completed,
                WaitReason::Unspecified,
                12_000,
            ),
        ]);
        let first = store.apply_snapshot(&ctx, &snap, 20_000).unwrap();
        assert!(first.applied);
        assert_eq!(first.enqueued_notifications.len(), 1);
        assert_eq!(first.enqueued_notifications[0].kind, NotificationKind::Waiting);
        assert_eq!(first.suppressed_historical_notifications, 1);
        let second = store.apply_snapshot(&ctx, &snap, 20_100).unwrap();
        assert!(second.enqueued_notifications.is_empty());
        let notifications = store.notifications(None).unwrap();
        assert_eq!(notifications.len(), 1);
        assert_eq!(notifications[0].status, "pending");
        assert_eq!(store.tasks(false).unwrap().len(), 2);
        assert_eq!(store.cursor("stream-1").unwrap().unwrap().watermark, 10);
    }

    #[test]
    fn delta_is_idempotent_detects_gaps_and_suppresses_resolved_notifications() {
        let mut store = Store::open_in_memory().unwrap();
        let granted = grant(&mut store);
        let ctx = context(&granted, 20_000);
        let snap = snapshot(vec![projection(
            "task-1",
            "turn-1",
            Phase::Running,
            WaitReason::Unspecified,
            11_000,
        )]);
        store.apply_snapshot(&ctx, &snap, 20_000).unwrap();

        let delta = Delta {
            stream_id: "stream-1".into(),
            range_id: 11,
            watermark: 11,
            observed_at_ms: 21_000,
            sources: Vec::new(),
            upserted: vec![projection(
                "task-1",
                "turn-1",
                Phase::Running,
                WaitReason::Unspecified,
                11_100,
            )],
            resolved_task_ids: Vec::new(),
            notifications: Vec::new(),
        };
        let applied = store
            .apply_delta(&ctx, &delta, ApplyMode::Live, 21_000)
            .unwrap();
        assert!(applied.applied);
        let duplicate = store
            .apply_delta(&ctx, &delta, ApplyMode::Live, 21_100)
            .unwrap();
        assert!(duplicate.duplicate);

        let gap = Delta {
            range_id: 13,
            watermark: 13,
            observed_at_ms: 22_000,
            ..delta.clone()
        };
        assert!(matches!(
            store.apply_delta(&ctx, &gap, ApplyMode::Live, 22_000),
            Err(StoreError::ResyncRequired("range_gap"))
        ));

        let waiting = Delta {
            range_id: 12,
            watermark: 12,
            observed_at_ms: 23_000,
            upserted: vec![projection(
                "task-1",
                "turn-1",
                Phase::WaitingApproval,
                WaitReason::Approval,
                12_000,
            )],
            ..delta.clone()
        };
        let waiting_result = store
            .apply_delta(&ctx, &waiting, ApplyMode::Reconcile, 23_000)
            .unwrap();
        assert_eq!(waiting_result.enqueued_notifications.len(), 1);
        let resolved = Delta {
            range_id: 13,
            watermark: 13,
            observed_at_ms: 24_000,
            upserted: Vec::new(),
            resolved_task_ids: vec!["task-1".into()],
            notifications: Vec::new(),
            ..delta.clone()
        };
        let result = store
            .apply_delta(&ctx, &resolved, ApplyMode::Reconcile, 24_000)
            .unwrap();
        assert_eq!(result.suppressed_notifications, 1);
        assert!(store.notifications(Some("pending")).unwrap().is_empty());
        assert!(store.task("task-1").unwrap().unwrap().resolved);
    }

    #[test]
    fn late_old_turn_updates_history_without_overwriting_current_session() {
        let mut store = Store::open_in_memory().unwrap();
        let granted = grant(&mut store);
        let ctx = context(&granted, 20_000);
        store
            .apply_snapshot(
                &ctx,
                &snapshot(vec![projection(
                    "task-1",
                    "turn-1",
                    Phase::Running,
                    WaitReason::Unspecified,
                    11_000,
                )]),
                20_000,
            )
            .unwrap();
        let new_turn = Delta {
            stream_id: "stream-1".into(),
            range_id: 11,
            watermark: 11,
            observed_at_ms: 21_000,
            sources: Vec::new(),
            upserted: vec![projection(
                "task-2",
                "turn-2",
                Phase::Running,
                WaitReason::Unspecified,
                20_000,
            )],
            resolved_task_ids: Vec::new(),
            notifications: Vec::new(),
        };
        store
            .apply_delta(&ctx, &new_turn, ApplyMode::Live, 21_000)
            .unwrap();
        assert_eq!(
            store.session_cursor("session-1").unwrap().unwrap().task_id,
            "task-2"
        );
        let late = Delta {
            range_id: 12,
            watermark: 12,
            observed_at_ms: 22_000,
            upserted: vec![projection(
                "task-1",
                "turn-1",
                Phase::Completed,
                WaitReason::Unspecified,
                15_000,
            )],
            ..new_turn.clone()
        };
        let result = store
            .apply_delta(&ctx, &late, ApplyMode::Live, 22_000)
            .unwrap();
        assert_eq!(result.suppressed_historical_notifications, 1);
        assert_eq!(
            store.session_cursor("session-1").unwrap().unwrap().task_id,
            "task-2"
        );
        assert_eq!(
            store.task("task-1").unwrap().unwrap().projection.phase,
            Phase::Completed
        );
        assert!(store.notifications(None).unwrap().is_empty());
    }

    #[test]
    fn revocation_persists_across_reopen_and_blocks_old_revision() {
        let dir = tempdir().unwrap();
        let path = dir.path().join("monitor.sqlite");
        let (granted, snap) = {
            let mut store = Store::open(&path).unwrap();
            let granted = grant(&mut store);
            let ctx = context(&granted, 20_000);
            let snap = snapshot(vec![projection(
                "task-1",
                "turn-1",
                Phase::WaitingApproval,
                WaitReason::Approval,
                11_000,
            )]);
            store.apply_snapshot(&ctx, &snap, 20_000).unwrap();
            let revoked = store
                .revoke_and_save_grant(&granted.grant_id, 1, 21_000, "user_revoked")
                .unwrap();
            assert_eq!(revoked.revision, 2);
            assert!(store.notifications(Some("pending")).unwrap().is_empty());
            (revoked, snap)
        };
        let mut reopened = Store::open(&path).unwrap();
        let engine = reopened.load_grants().unwrap();
        let restored = engine.get(&granted.grant_id).unwrap();
        assert_eq!(restored.status, GrantStatus::Revoked);
        assert_eq!(restored.revision, 2);
        let old_ctx = context(&granted, 22_000);
        let delta = Delta {
            stream_id: "stream-1".into(),
            range_id: 11,
            watermark: 11,
            observed_at_ms: 22_000,
            sources: Vec::new(),
            upserted: vec![projection(
                "task-1",
                "turn-1",
                Phase::Completed,
                WaitReason::Unspecified,
                12_000,
            )],
            resolved_task_ids: Vec::new(),
            notifications: Vec::new(),
        };
        assert!(matches!(
            reopened.apply_delta(&old_ctx, &delta, ApplyMode::Live, 22_000),
            Err(StoreError::Auth(AuthError::Revoked))
        ));
        assert_eq!(reopened.cursor("stream-1").unwrap().unwrap().watermark, 10);
        assert_eq!(snap.watermark, 10);
        assert_eq!(reopened.event_count().unwrap(), 1);
    }

    #[test]
    fn reconcile_suppresses_terminal_notifications_but_keeps_waiting() {
        let mut store = Store::open_in_memory().unwrap();
        let granted = grant(&mut store);
        let ctx = context(&granted, 20_000);
        store
            .apply_snapshot(
                &ctx,
                &snapshot(vec![projection(
                    "task-1",
                    "turn-1",
                    Phase::Running,
                    WaitReason::Unspecified,
                    11_000,
                )]),
                20_000,
            )
            .unwrap();
        let terminal = Delta {
            stream_id: "stream-1".into(),
            range_id: 11,
            watermark: 11,
            observed_at_ms: 21_000,
            sources: Vec::new(),
            upserted: vec![projection(
                "task-1",
                "turn-1",
                Phase::Completed,
                WaitReason::Unspecified,
                12_000,
            )],
            resolved_task_ids: Vec::new(),
            notifications: Vec::new(),
        };
        let result = store
            .apply_delta(&ctx, &terminal, ApplyMode::Reconcile, 21_000)
            .unwrap();
        assert!(result.enqueued_notifications.is_empty());
        assert_eq!(result.suppressed_notifications, 1);
    }

    #[test]
    fn outbox_roundtrip_and_event_purge_advance_earliest_replayable() {
        let mut store = Store::open_in_memory().unwrap();
        let granted = grant(&mut store);
        let ctx = context(&granted, 20_000);
        store
            .apply_snapshot(
                &ctx,
                &snapshot(vec![projection(
                    "task-1",
                    "turn-1",
                    Phase::Running,
                    WaitReason::Unspecified,
                    11_000,
                )]),
                20_000,
            )
            .unwrap();
        let delta = Delta {
            stream_id: "stream-1".into(),
            range_id: 11,
            watermark: 11,
            observed_at_ms: 21_000,
            sources: Vec::new(),
            upserted: vec![projection(
                "task-1",
                "turn-1",
                Phase::Completed,
                WaitReason::Unspecified,
                12_000,
            )],
            resolved_task_ids: Vec::new(),
            notifications: Vec::new(),
        };
        assert!(store.enqueue_outbox_delta(&delta, 21_000).unwrap());
        assert!(!store.enqueue_outbox_delta(&delta, 21_100).unwrap());
        let pending = store.pending_outbox(10).unwrap();
        assert_eq!(pending.len(), 1);
        let decoded: Delta = serde_json::from_str(&pending[0].payload_json).unwrap();
        assert_eq!(decoded, delta);
        assert!(store.mark_outbox_sent("stream-1", 11, 22_000).unwrap());
        assert!(store.pending_outbox(10).unwrap().is_empty());

        store
            .apply_delta(&ctx, &delta, ApplyMode::Live, 21_000)
            .unwrap();
        assert!(store.purge_events_before(25_000).unwrap() >= 1);
        let cursor = store.cursor("stream-1").unwrap().unwrap();
        assert!(cursor.earliest_replayable >= 12);
    }
}
