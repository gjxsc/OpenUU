use std::collections::HashMap;

use crate::{
    AdapterError, ProbeResult, SourceAdapter, SourceCapabilities, SourceDelta, SourceKind,
    SourceSnapshot,
};

#[derive(Debug, Clone)]
pub struct ScriptedAdapter {
    pub kind: SourceKind,
    pub probe: ProbeResult,
    pub snapshot: SourceSnapshot,
    pub deltas: Vec<SourceDelta>,
    defaults: SourceCapabilities,
}

impl ScriptedAdapter {
    pub fn new(
        kind: SourceKind,
        probe: ProbeResult,
        snapshot: SourceSnapshot,
        deltas: Vec<SourceDelta>,
        defaults: SourceCapabilities,
    ) -> Self {
        Self {
            kind,
            probe,
            snapshot,
            deltas,
            defaults,
        }
    }

    pub fn probe_result(&self) -> &ProbeResult {
        &self.probe
    }
}

impl SourceAdapter for ScriptedAdapter {
    fn kind(&self) -> SourceKind {
        self.kind
    }

    fn probe(&self) -> ProbeResult {
        self.probe.clone()
    }

    fn snapshot(&self) -> Result<SourceSnapshot, AdapterError> {
        match self.probe.status {
            crate::ProbeStatus::Available => Ok(self.snapshot.clone()),
            crate::ProbeStatus::NotInstalled => Err(AdapterError::NotInstalled),
            crate::ProbeStatus::PermissionDenied => Err(AdapterError::PermissionDenied),
            // Unsupported versions degrade to an explicit snapshot whose
            // observations are capped at Unknown and carry a coverage gap.
            crate::ProbeStatus::UnsupportedVersion { .. } => Ok(self.snapshot.clone()),
            crate::ProbeStatus::NoTrustedSource | crate::ProbeStatus::Unavailable => {
                Ok(self.snapshot.clone())
            }
        }
    }

    fn subscribe(&self, after_cursor: Option<&str>) -> Result<SourceDelta, AdapterError> {
        if self.deltas.is_empty() {
            return Err(AdapterError::Unsupported);
        }
        let expected = after_cursor.map(str::to_string);
        let snapshot_cursor = self.snapshot.cursor.clone();
        let found = self.deltas.iter().find(|delta| {
            delta.from_cursor == expected
                || (delta.from_cursor.is_none()
                    && expected.is_none()
                    && snapshot_cursor.is_none())
                || (delta.from_cursor == snapshot_cursor && expected == snapshot_cursor)
        });
        found.cloned().ok_or(AdapterError::ResyncRequired)
    }

    fn capabilities(&self, session_ref: &str) -> SourceCapabilities {
        for observation in self
            .snapshot
            .observations
            .iter()
            .chain(self.deltas.iter().flat_map(|delta| {
                delta.events.iter().map(|event| &event.observation)
            }))
        {
            if observation.session_ref == session_ref {
                return observation.capabilities.clone();
            }
        }
        self.defaults.clone()
    }

    fn resolve_target(&self, _session_ref: &str) -> Result<crate::TargetResolution, AdapterError> {
        Ok(crate::TargetResolution::Unsupported)
    }
}

pub(crate) fn chained_delta(
    kind: SourceKind,
    stream_id: String,
    snapshot: &SourceSnapshot,
    observed_at_ms: u64,
    coverage: crate::SourceCoverage,
    events: Vec<crate::SourceEvent>,
) -> SourceDelta {
    SourceDelta {
        schema_version: crate::PROVIDER_SCHEMA_VERSION,
        source: kind,
        stream_id,
        from_cursor: snapshot.cursor.clone(),
        next_cursor: format!(
            "{}:delta:{}",
            kind.as_str(),
            observed_at_ms
        ),
        observed_at_ms,
        coverage,
        events,
    }
}

pub(crate) fn dedupe_events(events: Vec<crate::SourceEvent>) -> Vec<crate::SourceEvent> {
    let mut seen = HashMap::<String, usize>::new();
    let mut out: Vec<crate::SourceEvent> = Vec::with_capacity(events.len());
    for event in events {
        let key = format!(
            "{}:{}:{}:{:?}:{:?}:{}",
            event.source.as_str(),
            event.observation.session_ref,
            event.observation.turn_ref,
            event.observation.phase,
            event.observation.wait_kind,
            event.observation.pending_request_ref.as_deref().unwrap_or("")
        );
        if let Some(index) = seen.get(&key).copied() {
            let existing_is_terminal = out[index].observation.phase.is_terminal();
            let incoming_is_terminal = event.observation.phase.is_terminal();
            if incoming_is_terminal && !existing_is_terminal {
                out[index] = event;
            } else if incoming_is_terminal && existing_is_terminal {
                out[index] = event;
            }
            continue;
        }
        seen.insert(key, out.len());
        out.push(event);
    }
    out
}
