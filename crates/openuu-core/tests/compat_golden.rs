use openuu_core::identity::{
    DEFAULT_COORD_URL, DEFAULT_RELAY_AUTH_TOKEN, DEFAULT_RELAY_URL,
};
use openuu_core::agent_wire::{
    encode_agent_envelope, AGENT_PROTOCOL_VERSION,
};
use openuu_core::protocol::{
    decode_control_payload, encode_control, pb, AudioCodec, AudioFrame, StreamType, VideoCodec,
    VideoFrame, AUDIO_HEADER_LEN, AUDIO_FLAG_CONFIG, MAX_CONTROL_FRAME_LEN, PROTOCOL_VERSION,
    VIDEO_FLAG_CONFIG, VIDEO_FLAG_KEYFRAME, VIDEO_HEADER_LEN,
};
use openuu_core::updater::{
    CORE_VERSION, GITHUB_LATEST_RELEASE_API, GITHUB_RELEASES_LIST_API, GITHUB_RELEASES_PAGE,
};
use openuu_core::wan::{LinkMode, LinkTransport};
use prost::Message;

const GOLDEN_HELLO_FRAME_HEX: &str = concat!(
    "0000003a",
    "0807",
    "5236",
    "0801",
    "120b746573742d646576696365",
    "1a0854657374204d6163",
    "22056d61636f73",
    "2a06313233343536",
    "320c656432353531392d74657374"
);

const GOLDEN_HELLO_ACK_FRAME_HEX: &str = concat!(
    "0000002e",
    "0808",
    "5a2a",
    "0801",
    "1a0b686f73742d646576696365",
    "2208486f7374204d6163",
    "2a056d61636f7332",
    "08686f73742d6b6579"
);

const GOLDEN_TEXT_COMMIT_FRAME_HEX: &str = concat!(
    "0000001b",
    "0809",
    "8a0216",
    "0865",
    "1212e4bda0e5a5bdefbc8ce5beaee4bfa1efbc81"
);

const GOLDEN_CLIPBOARD_TEXT_FRAME_HEX: &str = concat!(
    "00000033",
    "080a",
    "c2022e",
    "0a0e7368613235362d66697874757265",
    "1a10636c6970626f6172642d676f6c64656e",
    "2a0a746578742f706c61696e"
);

const GOLDEN_PING_FRAME_HEX: &str = concat!(
    "0000000c",
    "080b",
    "e20307",
    "08cb89ec8ff723"
);

const GOLDEN_AGENT_HELLO_FRAME_HEX: &str = concat!(
    "00000046",
    "0801",
    "5242",
    "0801",
    "120b746573742d646576696365",
    "1a0854657374204d6163",
    "22056d61636f73",
    "2a06313233343536",
    "320c656432353531392d74657374",
    "4001",
    "4a0808011001180f2001"
);

const GOLDEN_AGENT_HELLO_ACK_FRAME_HEX: &str = concat!(
    "00000038",
    "0802",
    "5a34",
    "0801",
    "1a0b686f73742d646576696365",
    "2208486f7374204d6163",
    "2a056d61636f73",
    "3208686f73742d6b6579",
    "5a0808011001180f2001"
);

const GOLDEN_AGENT_NAMESPACE_FRAME_HEX: &str = concat!(
    "0000002f",
    "0801",
    "82052a",
    "0801",
    "12076672616d652d31",
    "1801",
    "22057375622d31",
    "5214",
    "0a0b746573742d646576696365",
    "1001",
    "1a0101",
    "2001"
);

#[derive(Clone, PartialEq, prost::Message)]
struct LegacyHello {
    #[prost(uint32, tag = "1")]
    protocol_version: u32,
    #[prost(string, tag = "2")]
    device_id: String,
    #[prost(string, tag = "3")]
    device_name: String,
    #[prost(string, tag = "4")]
    os: String,
    #[prost(string, tag = "5")]
    pairing_pin: String,
    #[prost(string, tag = "6")]
    public_key: String,
    #[prost(bool, tag = "7")]
    diagnostic_only: bool,
    #[prost(bool, tag = "8")]
    no_trust: bool,
}

#[derive(Clone, PartialEq, prost::Message)]
struct LegacyHelloAck {
    #[prost(bool, tag = "1")]
    accepted: bool,
    #[prost(string, tag = "2")]
    reason: String,
    #[prost(string, tag = "3")]
    device_id: String,
    #[prost(string, tag = "4")]
    device_name: String,
    #[prost(string, tag = "5")]
    os: String,
    #[prost(string, tag = "6")]
    public_key: String,
}

#[derive(Clone, PartialEq, prost::Message)]
struct LegacyTextCommit {
    #[prost(uint32, tag = "1")]
    window_id: u32,
    #[prost(string, tag = "2")]
    text: String,
}

#[derive(Clone, PartialEq, prost::Message)]
struct LegacyClipboardSync {
    #[prost(string, tag = "1")]
    content_hash: String,
    #[prost(int32, tag = "2")]
    kind: i32,
    #[prost(string, tag = "3")]
    text: String,
    #[prost(string, tag = "4")]
    blob_id: String,
    #[prost(string, tag = "5")]
    mime_type: String,
    #[prost(bytes = "vec", tag = "6")]
    image_data: Vec<u8>,
}

#[derive(Clone, PartialEq, prost::Message)]
struct LegacyPing {
    #[prost(uint64, tag = "1")]
    timestamp_us: u64,
}

#[derive(Clone, PartialEq, prost::Message)]
struct LegacyControlEnvelope {
    #[prost(uint64, tag = "1")]
    seq: u64,
    #[prost(oneof = "legacy_payload::Payload", tags = "10, 11, 33, 40, 60")]
    payload: Option<legacy_payload::Payload>,
}

mod legacy_payload {
    use super::{
        LegacyClipboardSync, LegacyHello, LegacyHelloAck, LegacyPing, LegacyTextCommit,
    };

    #[derive(Clone, PartialEq, prost::Oneof)]
    pub enum Payload {
        #[prost(message, tag = "10")]
        Hello(LegacyHello),
        #[prost(message, tag = "11")]
        HelloAck(LegacyHelloAck),
        #[prost(message, tag = "33")]
        TextCommit(LegacyTextCommit),
        #[prost(message, tag = "40")]
        ClipboardSync(LegacyClipboardSync),
        #[prost(message, tag = "60")]
        Ping(LegacyPing),
    }
}

fn assert_golden_frame(label: &str, actual: &[u8], expected_hex: &str) {
    let expected = hex::decode(expected_hex).expect("valid golden hex");
    assert_eq!(
        actual,
        expected.as_slice(),
        "{label} wire bytes drifted from the v0.12.5 golden fixture"
    );
    let declared = u32::from_be_bytes(actual[..4].try_into().unwrap()) as usize;
    assert_eq!(declared, actual.len() - 4, "{label} length prefix");
}

fn encode_varint(mut value: u64) -> Vec<u8> {
    let mut out = Vec::new();
    loop {
        let mut byte = (value & 0x7f) as u8;
        value >>= 7;
        if value != 0 {
            byte |= 0x80;
        }
        out.push(byte);
        if value == 0 {
            return out;
        }
    }
}

fn encode_length_field(tag: u32, payload: &[u8]) -> Vec<u8> {
    let mut out = encode_varint((u64::from(tag) << 3) | 2);
    out.extend(encode_varint(payload.len() as u64));
    out.extend_from_slice(payload);
    out
}

fn encode_raw_control(seq: u64, payload_tag: u32, payload: &[u8]) -> Vec<u8> {
    let mut out = encode_varint(8);
    out.extend(encode_varint(seq));
    out.extend(encode_length_field(payload_tag, payload));
    out
}

fn hello_struct() -> pb::Hello {
    pb::Hello {
        protocol_version: 1,
        device_id: "test-device".into(),
        device_name: "Test Mac".into(),
        os: "macos".into(),
        pairing_pin: "123456".into(),
        public_key: "ed25519-test".into(),
        ..Default::default()
    }
}

fn hello_ack_struct() -> pb::HelloAck {
    pb::HelloAck {
        accepted: true,
        device_id: "host-device".into(),
        device_name: "Host Mac".into(),
        os: "macos".into(),
        public_key: "host-key".into(),
        ..Default::default()
    }
}

fn legacy_hello_from_env(env: &pb::ControlEnvelope) -> LegacyControlEnvelope {
    let Some(pb::control_envelope::Payload::Hello(hello)) = env.payload.as_ref() else {
        panic!("expected Hello payload");
    };
    LegacyControlEnvelope {
        seq: env.seq,
        payload: Some(legacy_payload::Payload::Hello(LegacyHello {
            protocol_version: hello.protocol_version,
            device_id: hello.device_id.clone(),
            device_name: hello.device_name.clone(),
            os: hello.os.clone(),
            pairing_pin: hello.pairing_pin.clone(),
            public_key: hello.public_key.clone(),
            diagnostic_only: hello.diagnostic_only,
            no_trust: hello.no_trust,
        })),
    }
}

#[test]
fn golden_handshake_frames_and_old_parser_are_stable() {
    let hello = pb::ControlEnvelope {
        seq: 7,
        payload: Some(pb::control_envelope::Payload::Hello(hello_struct())),
    };
    let encoded_hello = encode_control(&hello).unwrap();
    assert_golden_frame("Hello", encoded_hello.as_ref(), GOLDEN_HELLO_FRAME_HEX);

    let legacy = legacy_hello_from_env(&hello);
    assert_eq!(
        legacy.encode_to_vec(),
        decode_control_payload(&encoded_hello[4..])
            .unwrap()
            .encode_to_vec()
    );
    assert_eq!(
        LegacyControlEnvelope::decode(&encoded_hello[4..])
            .unwrap()
            .encode_to_vec(),
        legacy.encode_to_vec()
    );

    let hello_ack = pb::ControlEnvelope {
        seq: 8,
        payload: Some(pb::control_envelope::Payload::HelloAck(hello_ack_struct())),
    };
    let encoded_ack = encode_control(&hello_ack).unwrap();
    assert_golden_frame(
        "HelloAck",
        encoded_ack.as_ref(),
        GOLDEN_HELLO_ACK_FRAME_HEX,
    );
    let legacy_ack = LegacyControlEnvelope::decode(&encoded_ack[4..]).unwrap();
    assert_eq!(legacy_ack.seq, 8);
    match legacy_ack.payload {
        Some(legacy_payload::Payload::HelloAck(ack)) => {
            assert!(ack.accepted);
            assert_eq!(ack.reason, "");
            assert_eq!(ack.device_id, "host-device");
            assert_eq!(ack.device_name, "Host Mac");
            assert_eq!(ack.os, "macos");
            assert_eq!(ack.public_key, "host-key");
        }
        other => panic!("unexpected legacy HelloAck payload: {other:?}"),
    }
}

#[test]
fn golden_text_clipboard_and_ping_frames_are_stable() {
    let text_commit = pb::ControlEnvelope {
        seq: 9,
        payload: Some(pb::control_envelope::Payload::TextCommit(
            pb::TextCommitEvent {
                window_id: 101,
                text: "你好，微信！".into(),
                ..Default::default()
            },
        )),
    };
    let encoded_text = encode_control(&text_commit).unwrap();
    assert_golden_frame(
        "TextCommit",
        encoded_text.as_ref(),
        GOLDEN_TEXT_COMMIT_FRAME_HEX,
    );
    assert_eq!(
        decode_control_payload(&encoded_text[4..]).unwrap(),
        text_commit
    );

    let clipboard = pb::ControlEnvelope {
        seq: 10,
        payload: Some(pb::control_envelope::Payload::ClipboardSync(
            pb::ClipboardSync {
                content_hash: "sha256-fixture".into(),
                kind: 0,
                text: "clipboard-golden".into(),
                mime_type: "text/plain".into(),
                ..Default::default()
            },
        )),
    };
    let encoded_clipboard = encode_control(&clipboard).unwrap();
    assert_golden_frame(
        "ClipboardSync(text)",
        encoded_clipboard.as_ref(),
        GOLDEN_CLIPBOARD_TEXT_FRAME_HEX,
    );
    let legacy_clipboard = LegacyControlEnvelope::decode(&encoded_clipboard[4..]).unwrap();
    assert_eq!(legacy_clipboard.seq, 10);
    match legacy_clipboard.payload {
        Some(legacy_payload::Payload::ClipboardSync(sync)) => {
            assert_eq!(sync.kind, 0);
            assert_eq!(sync.content_hash, "sha256-fixture");
            assert_eq!(sync.text, "clipboard-golden");
            assert_eq!(sync.mime_type, "text/plain");
            assert!(sync.image_data.is_empty());
        }
        other => panic!("unexpected legacy ClipboardSync payload: {other:?}"),
    }

    let ping = pb::ControlEnvelope {
        seq: 11,
        payload: Some(pb::control_envelope::Payload::Ping(pb::Ping {
            timestamp_us: 1_234_567_890_123,
        })),
    };
    let encoded_ping = encode_control(&ping).unwrap();
    assert_golden_frame("Ping", encoded_ping.as_ref(), GOLDEN_PING_FRAME_HEX);
    assert_eq!(decode_control_payload(&encoded_ping[4..]).unwrap(), ping);
}

#[test]
fn legacy_parser_ignores_future_optional_handshake_fields() {
    let old_hello = LegacyHello {
        protocol_version: 1,
        device_id: "old-client".into(),
        device_name: String::new(),
        os: "macos".into(),
        pairing_pin: String::new(),
        public_key: String::new(),
        diagnostic_only: true,
        no_trust: false,
    };
    let mut extended_hello = old_hello.encode_to_vec();
    extended_hello.extend_from_slice(&[0x4a, 0x04, 0x08, 0x01, 0x10, 0x01]);
    extended_hello.extend_from_slice(&[0x7a, 0x00]);
    let raw = encode_raw_control(12, 10, &extended_hello);

    let decoded = LegacyControlEnvelope::decode(raw.as_slice()).unwrap();
    assert_eq!(decoded.seq, 12);
    match &decoded.payload {
        Some(legacy_payload::Payload::Hello(hello)) => {
            assert_eq!(hello.protocol_version, 1);
            assert_eq!(hello.device_id, "old-client");
            assert_eq!(hello.os, "macos");
            assert!(hello.diagnostic_only);
            assert!(!hello.no_trust);
        }
        other => panic!("unexpected legacy payload: {other:?}"),
    }

    let canonical = encode_raw_control(12, 10, &old_hello.encode_to_vec());
    assert_ne!(raw, canonical);
    assert_eq!(
        decoded.encode_to_vec(),
        canonical,
        "old parsers must ignore and not echo unknown optional handshake fields"
    );

    let current = pb::ControlEnvelope::decode(raw.as_slice()).unwrap();
    match &current.payload {
        Some(pb::control_envelope::Payload::Hello(hello)) => {
            assert_eq!(hello.protocol_version, 1);
            assert_eq!(hello.device_id, "old-client");
            assert_eq!(hello.os, "macos");
            assert!(hello.diagnostic_only);
            assert!(!hello.no_trust);
            let caps = hello
                .agent_monitor_capabilities
                .as_ref()
                .expect("current parser must decode the additive capabilities field");
            assert_eq!(caps.min_version, 1);
            assert_eq!(caps.max_version, 1);
            assert_eq!(caps.features, 0);
            assert!(!caps.enabled);
        }
        other => panic!("unexpected current payload: {other:?}"),
    }
}

#[test]
fn legacy_parser_ignores_new_top_level_agent_namespace_field() {
    let baseline_payload = hex::decode(
        GOLDEN_HELLO_FRAME_HEX
            .strip_prefix("0000003a")
            .expect("Hello prefix"),
    )
    .unwrap();
    let agent = pb::AgentMonitorEnvelope {
        protocol_version: AGENT_PROTOCOL_VERSION,
        frame_id: "frame-7".into(),
        sequence: 7,
        subscription_id: "sub-1".into(),
        frame: Some(pb::agent_monitor_envelope::Frame::Hello(
            pb::AgentMonitorHello {
                device_id: "test-device".into(),
                host_generation: 1,
                supported_sources: vec![pb::AgentSourceKind::AgentSourceCodex as i32],
                read_only: true,
            },
        )),
    };
    let agent_bytes = encode_agent_envelope(&agent).unwrap();
    let mut with_agent_namespace = baseline_payload.clone();
    with_agent_namespace.extend(encode_length_field(
        80,
        agent_bytes.as_ref(),
    ));

    let legacy = LegacyControlEnvelope::decode(with_agent_namespace.as_slice()).unwrap();
    assert_eq!(legacy.seq, 7);
    match &legacy.payload {
        Some(legacy_payload::Payload::Hello(hello)) => {
            assert_eq!(hello.device_id, "test-device");
            assert_eq!(hello.device_name, "Test Mac");
            assert_eq!(hello.os, "macos");
            assert_eq!(hello.pairing_pin, "123456");
            assert_eq!(hello.public_key, "ed25519-test");
        }
        other => panic!("unexpected legacy payload: {other:?}"),
    }
    assert_eq!(
        legacy.encode_to_vec(),
        baseline_payload,
        "unknown high-numbered envelope fields must not alter the old client's view"
    );

    let current = pb::ControlEnvelope::decode(with_agent_namespace.as_slice()).unwrap();
    let decoded = openuu_core::agent_wire::validate_agent_in_control_envelope(&current)
        .expect("current parser decodes the additive Agent namespace");
    assert_eq!(decoded, &agent);

    let mut with_unknown = baseline_payload.clone();
    with_unknown.extend(encode_length_field(81, &[]));
    let legacy_unknown = LegacyControlEnvelope::decode(with_unknown.as_slice()).unwrap();
    assert!(matches!(
        legacy_unknown.payload,
        Some(legacy_payload::Payload::Hello(_))
    ));
    let current_unknown = pb::ControlEnvelope::decode(with_unknown.as_slice()).unwrap();
    assert!(matches!(
        current_unknown.payload,
        Some(pb::control_envelope::Payload::Hello(_))
    ));
}

#[test]
fn golden_agent_handshake_and_namespace_bytes_stay_fixed() {
    let caps = pb::AgentMonitorCapabilities {
        min_version: 1,
        max_version: 1,
        features: openuu_core::agent_wire::M1_READ_ONLY_FEATURES,
        enabled: true,
    };
    let hello = pb::ControlEnvelope {
        seq: 1,
        payload: Some(pb::control_envelope::Payload::Hello(pb::Hello {
            protocol_version: PROTOCOL_VERSION,
            device_id: "test-device".into(),
            device_name: "Test Mac".into(),
            os: "macos".into(),
            pairing_pin: "123456".into(),
            public_key: "ed25519-test".into(),
            diagnostic_only: false,
            no_trust: true,
            agent_monitor_capabilities: Some(caps.clone()),
        })),
    };
    let encoded_hello = encode_control(&hello).unwrap();
    assert_golden_frame(
        "Agent-enabled Hello",
        encoded_hello.as_ref(),
        GOLDEN_AGENT_HELLO_FRAME_HEX,
    );
    let legacy_hello = LegacyControlEnvelope::decode(&encoded_hello[4..]).unwrap();
    match legacy_hello.payload {
        Some(legacy_payload::Payload::Hello(old)) => {
            assert_eq!(old.device_id, "test-device");
            assert_eq!(old.device_name, "Test Mac");
            assert_eq!(old.os, "macos");
            assert_eq!(old.pairing_pin, "123456");
            assert_eq!(old.public_key, "ed25519-test");
            assert!(old.no_trust);
        }
        other => panic!("unexpected legacy Hello payload: {other:?}"),
    }
    let decoded_hello = decode_control_payload(&encoded_hello[4..]).unwrap();
    assert_eq!(decoded_hello, hello);

    let hello_ack = pb::ControlEnvelope {
        seq: 2,
        payload: Some(pb::control_envelope::Payload::HelloAck(pb::HelloAck {
            accepted: true,
            reason: String::new(),
            device_id: "host-device".into(),
            device_name: "Host Mac".into(),
            os: "macos".into(),
            public_key: "host-key".into(),
            agent_monitor_capabilities: Some(caps),
            ..Default::default()
        })),
    };
    let encoded_ack = encode_control(&hello_ack).unwrap();
    assert_golden_frame(
        "Agent-enabled HelloAck",
        encoded_ack.as_ref(),
        GOLDEN_AGENT_HELLO_ACK_FRAME_HEX,
    );
    let legacy_ack = LegacyControlEnvelope::decode(&encoded_ack[4..]).unwrap();
    match legacy_ack.payload {
        Some(legacy_payload::Payload::HelloAck(old)) => {
            assert!(old.accepted);
            assert_eq!(old.device_id, "host-device");
            assert_eq!(old.device_name, "Host Mac");
            assert_eq!(old.os, "macos");
            assert_eq!(old.public_key, "host-key");
        }
        other => panic!("unexpected legacy HelloAck payload: {other:?}"),
    }
    assert_eq!(decode_control_payload(&encoded_ack[4..]).unwrap(), hello_ack);

    let agent = pb::AgentMonitorEnvelope {
        protocol_version: AGENT_PROTOCOL_VERSION,
        frame_id: "frame-1".into(),
        sequence: 1,
        subscription_id: "sub-1".into(),
        frame: Some(pb::agent_monitor_envelope::Frame::Hello(
            pb::AgentMonitorHello {
                device_id: "test-device".into(),
                host_generation: 1,
                supported_sources: vec![pb::AgentSourceKind::AgentSourceCodex as i32],
                read_only: true,
            },
        )),
    };
    let wrapped = openuu_core::agent_wire::wrap_agent_envelope(&agent).unwrap();
    let encoded_agent = encode_control(&wrapped).unwrap();
    assert_golden_frame(
        "Agent Monitor field 80 envelope",
        encoded_agent.as_ref(),
        GOLDEN_AGENT_NAMESPACE_FRAME_HEX,
    );
    let legacy_agent = LegacyControlEnvelope::decode(&encoded_agent[4..]).unwrap();
    assert_eq!(legacy_agent.seq, 1);
    assert!(
        legacy_agent.payload.is_none(),
        "old parser must ignore the Agent namespace field"
    );
    let current_agent = decode_control_payload(&encoded_agent[4..]).unwrap();
    assert_eq!(
        openuu_core::agent_wire::validate_agent_in_control_envelope(&current_agent).unwrap(),
        &agent
    );
}

#[test]
fn golden_video_and_audio_headers_keep_big_endian_layout() {
    let video = VideoFrame {
        codec: VideoCodec::Hevc,
        flags: VIDEO_FLAG_KEYFRAME | VIDEO_FLAG_CONFIG,
        window_id: 42,
        timestamp_us: 123_456_789,
        width: 1920,
        height: 1080,
        payload: bytes::Bytes::from_static(&[0x00, 0x00, 0x00, 0x01, 0x26, 0xAA]),
    };
    let encoded_video = video.encode_frame();
    assert_eq!(
        encoded_video.as_ref(),
        hex::decode("0203000000002a00000000075bcd1507800438000000060000000126aa")
            .unwrap()
            .as_slice()
    );
    assert_eq!(
        VideoFrame::decode_header(&encoded_video[..VIDEO_HEADER_LEN]).unwrap(),
        (
            VideoCodec::Hevc,
            VIDEO_FLAG_KEYFRAME | VIDEO_FLAG_CONFIG,
            42,
            123_456_789,
            1920,
            1080,
            6
        )
    );
    assert_eq!(VideoCodec::try_from(1).unwrap(), VideoCodec::H264);
    assert!(VideoCodec::try_from(0).is_err());

    let audio = AudioFrame {
        codec: AudioCodec::AacLc,
        flags: AUDIO_FLAG_CONFIG,
        channels: 2,
        sample_rate: 48_000,
        timestamp_us: 987_654_321,
        payload: bytes::Bytes::from_static(&[0x21, 0x10, 0x04, 0x60, 0x8C, 0x1C]),
    };
    let encoded_audio = audio.encode_frame().unwrap();
    assert_eq!(
        encoded_audio.as_ref(),
        hex::decode("030202000000bb80000000003ade68b10006211004608c1c")
            .unwrap()
            .as_slice()
    );
    assert_eq!(
        AudioFrame::decode_header(&encoded_audio[..AUDIO_HEADER_LEN]).unwrap(),
        (AudioCodec::AacLc, AUDIO_FLAG_CONFIG, 2, 48_000, 987_654_321, 6)
    );
    assert_eq!(AudioCodec::try_from(1).unwrap(), AudioCodec::PcmS16Le);
    assert!(AudioCodec::try_from(99).is_err());

    assert_eq!(StreamType::try_from(0x01).unwrap(), StreamType::Video);
    assert_eq!(StreamType::try_from(0x02).unwrap(), StreamType::Audio);
    assert_eq!(StreamType::try_from(0x03).unwrap(), StreamType::Blob);
    assert_eq!(StreamType::try_from(0x04).unwrap(), StreamType::FileTransfer);
    assert!(StreamType::try_from(0x05).is_err());
}

#[test]
fn golden_connection_identity_and_update_contract_remains_fixed() {
    assert_eq!(PROTOCOL_VERSION, 1);
    assert_eq!(MAX_CONTROL_FRAME_LEN, 16 * 1024 * 1024);
    assert_eq!(CORE_VERSION, "0.13.0");
    assert_eq!(DEFAULT_COORD_URL, "https://openuu.1kb.ren");
    assert_eq!(DEFAULT_RELAY_URL, "https://openuu-relay.1kb.ren");
    assert!(!DEFAULT_RELAY_AUTH_TOKEN.is_empty());
    assert_eq!(
        GITHUB_LATEST_RELEASE_API,
        "https://api.github.com/repos/onekb/OpenUU/releases/latest"
    );
    assert_eq!(
        GITHUB_RELEASES_LIST_API,
        "https://api.github.com/repos/onekb/OpenUU/releases?per_page=15"
    );
    assert_eq!(
        GITHUB_RELEASES_PAGE,
        "https://github.com/onekb/OpenUU/releases/latest"
    );

    for (mode, expected) in [
        (LinkMode::Lan, "\"lan\""),
        (LinkMode::WanDirect, "\"wan_direct\""),
        (LinkMode::WanRelay, "\"wan_relay\""),
    ] {
        assert_eq!(mode.as_str(), expected.trim_matches('"'));
        assert_eq!(serde_json::to_string(&mode).unwrap(), expected);
    }
    for (transport, expected) in [
        (LinkTransport::Unknown, "\"unknown\""),
        (LinkTransport::Quic, "\"quic\""),
        (LinkTransport::Iroh, "\"iroh\""),
        (LinkTransport::Webrtc, "\"webrtc\""),
    ] {
        assert_eq!(serde_json::to_string(&transport).unwrap(), expected);
    }
}
