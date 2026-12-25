use sha2::{Digest, Sha256};

use crate::{NativeCorrelation, SourceKind};
use crate::model::CorrelationEvidence;

const MAX_SAFE_LABEL_CHARS: usize = 48;

fn hex_prefix(bytes: &[u8], count: usize) -> String {
    const DIGITS: &[u8; 16] = b"0123456789abcdef";
    let mut out = String::with_capacity(count * 2);
    for byte in bytes.iter().take(count) {
        out.push(DIGITS[(byte >> 4) as usize] as char);
        out.push(DIGITS[(byte & 0x0f) as usize] as char);
    }
    out
}

/// Stable, domain-separated digest suitable for opaque references.
pub fn opaque_digest(namespace: &str, raw: &str) -> String {
    let mut hasher = Sha256::new();
    hasher.update(namespace.as_bytes());
    hasher.update([0]);
    hasher.update(raw.as_bytes());
    let digest = hasher.finalize();
    hex_prefix(&digest, 16)
}

pub fn opaque_ref(prefix: &str, namespace: &str, raw: &str) -> String {
    format!("{prefix}:{}", opaque_digest(namespace, raw))
}

pub fn native_session_ref(provider: SourceKind, raw_session_id: &str) -> String {
    opaque_ref(
        "native-session",
        &format!("provider:{}", provider.as_str()),
        raw_session_id,
    )
}

pub fn self_correlation(
    source: SourceKind,
    raw_session_id: &str,
    evidence: CorrelationEvidence,
) -> NativeCorrelation {
    NativeCorrelation {
        provider: source,
        native_session_ref: native_session_ref(source, raw_session_id),
        evidence,
    }
}

pub fn mapped_correlation(
    provider: SourceKind,
    raw_native_session_id: &str,
) -> NativeCorrelation {
    NativeCorrelation {
        provider,
        native_session_ref: native_session_ref(provider, raw_native_session_id),
        evidence: CorrelationEvidence::TrustedHostMapping,
    }
}

/// Accepts only an explicitly declared safe display label. Anything that looks
/// like a path, address, control sequence, or over-long title is rejected and
/// replaced with a deterministic opaque alias.
pub fn normalize_safe_label(raw: Option<&str>) -> Option<String> {
    let raw = raw?;
    let trimmed = raw.trim();
    if trimmed.is_empty() || trimmed.chars().count() > MAX_SAFE_LABEL_CHARS {
        return None;
    }
    if trimmed.contains(['/', '\\', '@']) || trimmed.contains("://") {
        return None;
    }
    if trimmed
        .chars()
        .any(|ch| ch.is_control() || ch == '\u{202e}' || ch == '\u{2066}')
    {
        return None;
    }
    let normalized = trimmed.split_whitespace().collect::<Vec<_>>().join(" ");
    if normalized.is_empty() {
        None
    } else {
        Some(normalized)
    }
}

pub fn fallback_safe_alias(source: SourceKind, opaque_session_ref: &str) -> String {
    let suffix = opaque_digest("alias", opaque_session_ref);
    format!("{} task {}", source.display_name(), &suffix[..6])
}

pub fn safe_alias_for(
    source: SourceKind,
    explicit_safe_alias: Option<&str>,
    opaque_session_ref: &str,
) -> String {
    normalize_safe_label(explicit_safe_alias)
        .unwrap_or_else(|| fallback_safe_alias(source, opaque_session_ref))
}

pub fn event_ref(
    source: SourceKind,
    session_ref: &str,
    turn_ref: &str,
    phase: &str,
    observed_at_ms: u64,
) -> String {
    let raw = format!(
        "{}:{session_ref}:{turn_ref}:{phase}:{observed_at_ms}",
        source.as_str()
    );
    opaque_ref("event", "provider-event", &raw)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn opaque_ids_are_domain_separated_and_deterministic() {
        let first = opaque_digest("one", "same");
        let second = opaque_digest("two", "same");
        assert_eq!(first, opaque_digest("one", "same"));
        assert_ne!(first, second);
        assert_eq!(first.len(), 32);
        assert!(!first.contains("same"));
    }

    #[test]
    fn safe_label_rejects_paths_and_control_text() {
        assert_eq!(
            normalize_safe_label(Some("  design   review  ")),
            Some("design review".to_string())
        );
        assert_eq!(
            normalize_safe_label(Some("设计评审")),
            Some("设计评审".to_string())
        );
        assert_eq!(normalize_safe_label(Some("/Users/private/project")), None);
        assert_eq!(normalize_safe_label(Some("https://example.test/a")), None);
        assert_eq!(normalize_safe_label(Some("line\nbreak")), None);
        assert_eq!(normalize_safe_label(Some("user@example.test")), None);
        assert_eq!(normalize_safe_label(Some(&"x".repeat(80))), None);
    }
}
