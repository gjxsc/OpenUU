use serde_json::Value;

use crate::{AdapterError, RuntimeKind};

pub(crate) fn parse_json(raw: &str) -> Result<Value, AdapterError> {
    serde_json::from_str(raw).map_err(|_| AdapterError::InvalidPayload {
        field: "json".to_string(),
    })
}

pub(crate) fn field<'a>(value: &'a Value, keys: &[&str]) -> Option<&'a Value> {
    let object = value.as_object()?;
    keys.iter().find_map(|key| object.get(*key))
}

pub(crate) fn str_at<'a>(value: &'a Value, keys: &[&str]) -> Option<&'a str> {
    field(value, keys).and_then(Value::as_str)
}

pub(crate) fn bool_at(value: &Value, keys: &[&str]) -> Option<bool> {
    field(value, keys).and_then(Value::as_bool)
}

pub(crate) fn u64_at(value: &Value, keys: &[&str]) -> Option<u64> {
    field(value, keys).and_then(|v| {
        v.as_u64()
            .or_else(|| v.as_str().and_then(|raw| raw.parse::<u64>().ok()))
    })
}

pub(crate) fn array_at<'a>(value: &'a Value, keys: &[&str]) -> Option<&'a Vec<Value>> {
    field(value, keys).and_then(Value::as_array)
}

pub(crate) fn object_at<'a>(value: &'a Value, keys: &[&str]) -> Option<&'a serde_json::Map<String, Value>> {
    field(value, keys).and_then(Value::as_object)
}

pub(crate) fn runtime_at(value: &Value, fallback: RuntimeKind) -> RuntimeKind {
    let parsed = str_at(value, &["runtime", "hostRuntime", "host_runtime"])
        .map(|raw| RuntimeKind::parse(Some(raw)))
        .unwrap_or(RuntimeKind::Unknown);
    if parsed == RuntimeKind::Unknown {
        fallback
    } else {
        parsed
    }
}

pub(crate) fn normalize_version(raw: Option<&str>) -> Option<String> {
    let raw = raw?.trim().trim_start_matches(['v', 'V']);
    if raw.is_empty() || raw.chars().count() > 40 {
        return None;
    }
    if raw.chars().all(|ch| {
        ch.is_ascii_alphanumeric() || matches!(ch, '.' | '-' | '_' | '+')
    }) {
        Some(raw.to_string())
    } else {
        None
    }
}

pub(crate) fn normalize_interface(raw: Option<&str>, fallback: &str) -> String {
    raw.map(str::trim)
        .filter(|value| {
            !value.is_empty()
                && value.chars().count() <= 64
                && value.chars().all(|ch| {
                    ch.is_ascii_alphanumeric() || matches!(ch, '-' | '_' | '.' | ':')
                })
        })
        .unwrap_or(fallback)
        .to_string()
}

pub(crate) fn response_truncated(value: &Value) -> bool {
    bool_at(value, &["truncated", "listTruncated", "isTruncated"]).unwrap_or(false)
        || field(value, &["response", "result"]).is_some_and(response_truncated)
}

pub(crate) fn state_token(raw: Option<&str>) -> String {
    let Some(raw) = raw else {
        return String::new();
    };
    raw.trim()
        .chars()
        .filter(|ch| ch.is_ascii_alphanumeric())
        .flat_map(char::to_lowercase)
        .collect()
}
