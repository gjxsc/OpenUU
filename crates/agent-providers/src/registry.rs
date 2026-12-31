use std::collections::BTreeMap;
use std::sync::Arc;

use serde::{Deserialize, Serialize};

use crate::model::{
    AdapterError, CoverageLimitation, ProbeResult, ProbeStatus, SourceAdapter, SourceCoverage,
    SourceHealth, SourceKind, SourceSnapshot,
};

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct SourceReport {
    pub source: SourceKind,
    pub probe: ProbeResult,
    pub health: SourceHealth,
    pub coverage: SourceCoverage,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub snapshot: Option<SourceSnapshot>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub error: Option<AdapterError>,
}

impl SourceReport {
    /// True when the adapter yielded a snapshot, including an explicit
    /// degraded snapshot such as an unsupported version or no trusted source.
    pub fn has_snapshot(&self) -> bool {
        self.snapshot.is_some() && self.error.is_none()
    }

    /// True only when the probe reports the source available and a snapshot
    /// was produced without an adapter error.
    pub fn is_available(&self) -> bool {
        self.probe.status.is_available() && self.has_snapshot()
    }

    pub fn is_healthy(&self) -> bool {
        self.health == SourceHealth::Ok && self.is_available()
    }
}

fn ordered_kinds() -> [SourceKind; 14] {
    [
        SourceKind::Codex,
        SourceKind::Orca,
        SourceKind::Claude,
        SourceKind::Antigravity,
        SourceKind::Zcode,
        SourceKind::MinimaxCode,
        SourceKind::KimiCode,
        SourceKind::Cursor,
        SourceKind::DeepseekHarness,
        SourceKind::Workbuddy,
        SourceKind::Codebuddy,
        SourceKind::Trae,
        SourceKind::T3Code,
        SourceKind::Gemini,
    ]
}

fn failed_coverage(probe: &ProbeResult) -> SourceCoverage {
    let coverage = SourceCoverage::complete(probe.source, probe.interface.clone());
    normalize_probe_coverage(coverage, &probe.status, false)
}

fn normalize_probe_coverage(
    mut coverage: SourceCoverage,
    status: &ProbeStatus,
    keep_complete: bool,
) -> SourceCoverage {
    if !keep_complete {
        coverage.complete = false;
    }
    match status {
        ProbeStatus::UnsupportedVersion { .. } => {
            coverage.complete = false;
            coverage.add_limitation(CoverageLimitation::UnsupportedVersion);
        }
        ProbeStatus::NoTrustedSource => {
            coverage.complete = false;
            coverage.add_limitation(CoverageLimitation::NoTrustedSource);
        }
        ProbeStatus::NotInstalled
        | ProbeStatus::PermissionDenied
        | ProbeStatus::Unavailable => {
            coverage.complete = false;
        }
        ProbeStatus::Available => {}
    }
    coverage
}

/// Owns the enabled source adapters and isolates failures per source.
///
/// A probe or snapshot error from one source is captured in that source's
/// report and never prevents the remaining registered sources from running.
#[derive(Default)]
pub struct ProviderRegistry {
    adapters: BTreeMap<SourceKind, Arc<dyn SourceAdapter>>,
}

impl ProviderRegistry {
    pub fn new() -> Self {
        Self::default()
    }

    /// Registers or replaces the adapter for its source kind.
    pub fn register(
        &mut self,
        adapter: Arc<dyn SourceAdapter>,
    ) -> Option<Arc<dyn SourceAdapter>> {
        self.adapters.insert(adapter.kind(), adapter)
    }

    pub fn register_owned<A>(&mut self, adapter: A) -> Option<Arc<dyn SourceAdapter>>
    where
        A: SourceAdapter + 'static,
    {
        self.register(Arc::new(adapter))
    }

    pub fn remove(&mut self, kind: SourceKind) -> Option<Arc<dyn SourceAdapter>> {
        self.adapters.remove(&kind)
    }

    pub fn adapter(&self, kind: SourceKind) -> Option<Arc<dyn SourceAdapter>> {
        self.adapters.get(&kind).cloned()
    }

    pub fn contains(&self, kind: SourceKind) -> bool {
        self.adapters.contains_key(&kind)
    }

    pub fn len(&self) -> usize {
        self.adapters.len()
    }

    pub fn is_empty(&self) -> bool {
        self.adapters.is_empty()
    }

    /// Returns registered source kinds in a stable UI order.
    pub fn kinds(&self) -> Vec<SourceKind> {
        ordered_kinds()
            .into_iter()
            .filter(|kind| self.adapters.contains_key(kind))
            .collect()
    }

    /// Probes every registered source in stable order. Each probe is
    /// independent, so an unavailable or unsupported source cannot suppress
    /// another source's result.
    pub fn probe_all(&self) -> Vec<ProbeResult> {
        self.kinds()
            .into_iter()
            .filter_map(|kind| self.adapters.get(&kind))
            .map(|adapter| adapter.probe())
            .collect()
    }

    pub fn snapshot_one(&self, kind: SourceKind) -> Option<SourceReport> {
        let adapter = self.adapters.get(&kind)?;
        Some(Self::run_snapshot(adapter.as_ref()))
    }

    /// Snapshots every registered source in stable order. Failures are
    /// represented per source and never short-circuit the batch.
    pub fn snapshot_all(&self) -> Vec<SourceReport> {
        self.kinds()
            .into_iter()
            .filter_map(|kind| self.adapters.get(&kind))
            .map(|adapter| Self::run_snapshot(adapter.as_ref()))
            .collect()
    }

    fn run_snapshot(adapter: &dyn SourceAdapter) -> SourceReport {
        let probe = adapter.probe();
        let source = adapter.kind();
        match adapter.snapshot() {
            Ok(mut snapshot) if snapshot.source == source => {
                snapshot.coverage = normalize_probe_coverage(
                    snapshot.coverage,
                    &probe.status,
                    true,
                );
                SourceReport {
                    source,
                    health: snapshot.health,
                    coverage: snapshot.coverage.clone(),
                    probe,
                    snapshot: Some(snapshot),
                    error: None,
                }
            }
            Ok(_) => SourceReport {
                source,
                health: SourceHealth::Degraded,
                coverage: failed_coverage(&probe),
                probe,
                snapshot: None,
                error: Some(AdapterError::InvalidPayload {
                    field: "snapshot.source".to_string(),
                }),
            },
            Err(error) => SourceReport {
                source,
                health: probe.health,
                coverage: failed_coverage(&probe),
                probe,
                snapshot: None,
                error: Some(error),
            },
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::replay::ScriptedAdapter;
    use crate::{
        ProbeStatus, RuntimeKind, SourceCapabilities, SourceSnapshot,
        PROVIDER_SCHEMA_VERSION,
    };

    fn scripted(kind: SourceKind, status: ProbeStatus, health: SourceHealth) -> ScriptedAdapter {
        let at = 1_700_000_000_000;
        let snapshot = SourceSnapshot {
            schema_version: PROVIDER_SCHEMA_VERSION,
            source: kind,
            stream_id: format!("{}:test", kind.as_str()),
            cursor: None,
            observed_at_ms: at,
            complete: false,
            health,
            coverage: SourceCoverage::complete(kind, "test"),
            observations: Vec::new(),
        };
        let probe = ProbeResult {
            source: kind,
            status,
            health,
            version: Some("1.0.0".to_string()),
            interface: "test".to_string(),
            runtime: RuntimeKind::Unknown,
            probed_at_ms: at,
            detail_code: None,
        };
        ScriptedAdapter::new(
            kind,
            probe,
            snapshot,
            Vec::new(),
            SourceCapabilities::default(),
        )
    }

    #[test]
    fn unavailable_sources_do_not_suppress_healthy_sources() {
        let mut registry = ProviderRegistry::new();
        registry.register_owned(scripted(
            SourceKind::Codex,
            ProbeStatus::Available,
            SourceHealth::Ok,
        ));
        registry.register_owned(scripted(
            SourceKind::Orca,
            ProbeStatus::NotInstalled,
            SourceHealth::Unavailable,
        ));
        registry.register_owned(scripted(
            SourceKind::Claude,
            ProbeStatus::UnsupportedVersion {
                detected: Some("0.0.1".to_string()),
                supported: Some(">=1.0.0".to_string()),
            },
            SourceHealth::UnsupportedVersion,
        ));
        registry.register_owned(scripted(
            SourceKind::Antigravity,
            ProbeStatus::NoTrustedSource,
            SourceHealth::NoTrustedSource,
        ));

        let probes = registry.probe_all();
        assert_eq!(probes.len(), 4);
        assert_eq!(
            probes.iter().map(|probe| probe.source).collect::<Vec<_>>(),
            vec![
                SourceKind::Codex,
                SourceKind::Orca,
                SourceKind::Claude,
                SourceKind::Antigravity
            ]
        );

        let reports = registry.snapshot_all();
        assert_eq!(reports.len(), 4);
        let codex = &reports[0];
        assert!(codex.is_available());
        assert!(codex.is_healthy());
        assert_eq!(codex.health, SourceHealth::Ok);
        assert!(codex.snapshot.is_some());
        assert!(codex.error.is_none());

        let orca = &reports[1];
        assert!(!orca.is_available());
        assert_eq!(orca.error, Some(AdapterError::NotInstalled));
        assert!(!orca.coverage.complete);

        let claude = &reports[2];
        assert_eq!(claude.health, SourceHealth::UnsupportedVersion);
        assert!(claude
            .coverage
            .limitations
            .contains(&CoverageLimitation::UnsupportedVersion));

        let antigravity = &reports[3];
        assert_eq!(antigravity.health, SourceHealth::NoTrustedSource);
        assert!(antigravity
            .coverage
            .limitations
            .contains(&CoverageLimitation::NoTrustedSource));
    }

    #[test]
    fn replacing_an_adapter_is_scoped_to_its_source() {
        let mut registry = ProviderRegistry::new();
        registry.register_owned(scripted(
            SourceKind::Codex,
            ProbeStatus::NotInstalled,
            SourceHealth::Unavailable,
        ));
        let previous = registry.register_owned(scripted(
            SourceKind::Codex,
            ProbeStatus::Available,
            SourceHealth::Ok,
        ));
        assert!(previous.is_some());
        assert_eq!(registry.len(), 1);
        assert!(registry
            .snapshot_one(SourceKind::Codex)
            .expect("registered")
            .is_available());
        assert!(registry.snapshot_one(SourceKind::Orca).is_none());
    }

    #[test]
    fn ordered_kinds_matches_thirteen_bit_source_mask_order() {
        const EXPECTED: [SourceKind; 14] = [
            SourceKind::Codex,
            SourceKind::Orca,
            SourceKind::Claude,
            SourceKind::Antigravity,
            SourceKind::Zcode,
            SourceKind::MinimaxCode,
            SourceKind::KimiCode,
            SourceKind::Cursor,
            SourceKind::DeepseekHarness,
            SourceKind::Workbuddy,
            SourceKind::Codebuddy,
            SourceKind::Trae,
            SourceKind::T3Code,
            SourceKind::Gemini,
        ];
        const WIRES: [&str; 14] = [
            "codex",
            "orca",
            "claude",
            "antigravity",
            "zcode",
            "minimax_code",
            "kimi_code",
            "cursor",
            "deepseek_harness",
            "workbuddy",
            "codebuddy",
            "trae",
            "t3_code",
            "gemini",
        ];

        assert_eq!(ordered_kinds(), EXPECTED);
        for (kind, wire) in ordered_kinds().into_iter().zip(WIRES) {
            assert_eq!(kind.as_str(), wire);
        }

        let mut registry = ProviderRegistry::new();
        for kind in EXPECTED.iter().rev().copied() {
            registry.register_owned(scripted(
                kind,
                ProbeStatus::Available,
                SourceHealth::Ok,
            ));
        }
        assert_eq!(registry.kinds(), EXPECTED.to_vec());
    }
}
