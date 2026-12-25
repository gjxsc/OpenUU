use bytes::{Buf, BufMut, Bytes, BytesMut};
use prost::Message;

use crate::error::{OpenUUError, Result};
pub use crate::agent_wire;

pub mod pb {
    include!(concat!(env!("OUT_DIR"), "/openuu.v1.rs"));
}

pub const PROTOCOL_VERSION: u32 = 1;
pub const MAX_CONTROL_FRAME_LEN: usize = 16 * 1024 * 1024; // 16 MiB (supports Retina clipboard images)
pub const MAX_VIDEO_FRAME_LEN: usize = 16 * 1024 * 1024; // 16 MiB
pub const MAX_AUDIO_FRAME_LEN: usize = 65_535; // 64 KiB max per audio packet

/// Unidirectional QUIC stream type discriminator (first byte on the stream).
#[repr(u8)]
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum StreamType {
    Video = 0x01,
    Audio = 0x02,
    Blob = 0x03,
    FileTransfer = 0x04,
}

impl TryFrom<u8> for StreamType {
    type Error = OpenUUError;

    fn try_from(value: u8) -> Result<Self> {
        match value {
            0x01 => Ok(Self::Video),
            0x02 => Ok(Self::Audio),
            0x03 => Ok(Self::Blob),
            0x04 => Ok(Self::FileTransfer),
            other => Err(OpenUUError::Protocol(format!("unknown stream type: {other}"))),
        }
    }
}

#[repr(u8)]
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum VideoCodec {
    H264 = 1,
    Hevc = 2,
}

impl TryFrom<u8> for VideoCodec {
    type Error = OpenUUError;

    fn try_from(value: u8) -> Result<Self> {
        match value {
            1 => Ok(Self::H264),
            2 => Ok(Self::Hevc),
            other => Err(OpenUUError::Protocol(format!("unknown video codec: {other}"))),
        }
    }
}

pub const VIDEO_FLAG_KEYFRAME: u8 = 0x01;
pub const VIDEO_FLAG_CONFIG: u8 = 0x02;

/// Binary wire header size (after the 1-byte StreamType):
/// codec(1) + flags(1) + reserved(1) + window_id(4) + timestamp_us(8) + width(2) + height(2) + payload_len(4) = 23 bytes
pub const VIDEO_HEADER_LEN: usize = 23;

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct VideoFrame {
    pub codec: VideoCodec,
    pub flags: u8,
    pub window_id: u32,
    pub timestamp_us: u64,
    pub width: u16,
    pub height: u16,
    pub payload: Bytes,
}

impl VideoFrame {
    pub fn is_keyframe(&self) -> bool {
        (self.flags & VIDEO_FLAG_KEYFRAME) != 0
    }

    pub fn encode_frame(&self) -> Bytes {
        let mut buf = BytesMut::with_capacity(VIDEO_HEADER_LEN + self.payload.len());
        buf.put_u8(self.codec as u8);
        buf.put_u8(self.flags);
        buf.put_u8(0); // reserved
        buf.put_u32(self.window_id);
        buf.put_u64(self.timestamp_us);
        buf.put_u16(self.width);
        buf.put_u16(self.height);
        buf.put_u32(self.payload.len() as u32);
        buf.put_slice(&self.payload);
        buf.freeze()
    }

    pub fn decode_header(mut header: &[u8]) -> Result<(VideoCodec, u8, u32, u64, u16, u16, usize)> {
        if header.len() < VIDEO_HEADER_LEN {
            return Err(OpenUUError::Protocol("video header truncated".into()));
        }
        let codec = VideoCodec::try_from(header.get_u8())?;
        let flags = header.get_u8();
        let _reserved = header.get_u8();
        let window_id = header.get_u32();
        let timestamp_us = header.get_u64();
        let width = header.get_u16();
        let height = header.get_u16();
        let payload_len = header.get_u32() as usize;
        if payload_len > MAX_VIDEO_FRAME_LEN {
            return Err(OpenUUError::Protocol(format!(
                "video frame too large: {payload_len}"
            )));
        }
        Ok((codec, flags, window_id, timestamp_us, width, height, payload_len))
    }
}

#[repr(u8)]
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum AudioCodec {
    PcmS16Le = 1,
    Opus = 2,
    AacLc = 3,
}

impl TryFrom<u8> for AudioCodec {
    type Error = OpenUUError;

    fn try_from(value: u8) -> Result<Self> {
        match value {
            1 => Ok(Self::PcmS16Le),
            2 => Ok(Self::Opus),
            3 => Ok(Self::AacLc),
            other => Err(OpenUUError::Protocol(format!("unknown audio codec: {other}"))),
        }
    }
}

pub const AUDIO_FLAG_CONFIG: u8 = 0x02;

/// Binary wire header size (after the 1-byte StreamType::Audio):
/// codec(1) + flags(1) + channels(1) + reserved(1) + sample_rate(4) + timestamp_us(8) + payload_len(2) = 18 bytes
pub const AUDIO_HEADER_LEN: usize = 18;

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct AudioFrame {
    pub codec: AudioCodec,
    pub flags: u8,
    pub channels: u8,
    pub sample_rate: u32,
    pub timestamp_us: u64,
    pub payload: Bytes,
}

impl AudioFrame {
    pub fn encode_frame(&self) -> Result<Bytes> {
        if self.payload.len() > MAX_AUDIO_FRAME_LEN {
            return Err(OpenUUError::Protocol(format!(
                "audio frame too large: {}",
                self.payload.len()
            )));
        }
        let mut buf = BytesMut::with_capacity(AUDIO_HEADER_LEN + self.payload.len());
        buf.put_u8(self.codec as u8);
        buf.put_u8(self.flags);
        buf.put_u8(self.channels);
        buf.put_u8(0); // reserved
        buf.put_u32(self.sample_rate);
        buf.put_u64(self.timestamp_us);
        buf.put_u16(self.payload.len() as u16);
        buf.put_slice(&self.payload);
        Ok(buf.freeze())
    }

    pub fn decode_header(mut header: &[u8]) -> Result<(AudioCodec, u8, u8, u32, u64, usize)> {
        if header.len() < AUDIO_HEADER_LEN {
            return Err(OpenUUError::Protocol("audio header truncated".into()));
        }
        let codec = AudioCodec::try_from(header.get_u8())?;
        let flags = header.get_u8();
        let channels = header.get_u8();
        let _reserved = header.get_u8();
        let sample_rate = header.get_u32();
        let timestamp_us = header.get_u64();
        let payload_len = header.get_u16() as usize;
        Ok((codec, flags, channels, sample_rate, timestamp_us, payload_len))
    }
}

pub fn encode_control(env: &pb::ControlEnvelope) -> Result<Bytes> {
    let payload_len = env.encoded_len();
    if payload_len > MAX_CONTROL_FRAME_LEN {
        return Err(OpenUUError::Protocol(format!(
            "control frame too large: {payload_len}"
        )));
    }
    let mut buf = BytesMut::with_capacity(4 + payload_len);
    buf.put_u32(payload_len as u32);
    env.encode(&mut buf)?;
    Ok(buf.freeze())
}

pub fn decode_control_payload(bytes: &[u8]) -> Result<pb::ControlEnvelope> {
    precheck_agent_wire_bounds(bytes)?;
    Ok(pb::ControlEnvelope::decode(bytes)?)
}

fn read_protobuf_varint(bytes: &[u8], mut cursor: usize) -> Result<(u64, usize)> {
    let mut value = 0u64;
    for shift in (0..64).step_by(7) {
        let byte = *bytes.get(cursor).ok_or_else(|| {
            OpenUUError::Protocol("truncated varint in control frame".into())
        })?;
        cursor += 1;
        if shift == 63 && byte > 1 {
            return Err(OpenUUError::Protocol(
                "varint overflows u64 in control frame".into(),
            ));
        }
        value |= u64::from(byte & 0x7f) << shift;
        if byte & 0x80 == 0 {
            return Ok((value, cursor));
        }
    }
    Err(OpenUUError::Protocol(
        "varint exceeds ten bytes in control frame".into(),
    ))
}

/// Bound the raw field-80 payload before prost allocates/decodes it and reject
/// duplicate Agent namespace fields so unknown-field padding cannot bypass the
/// 64 KiB Agent frame limit.
const MAX_PROTOBUF_GROUP_DEPTH: usize = 100;

fn skip_protobuf_group(
    bytes: &[u8],
    cursor: &mut usize,
    group_field: u64,
    depth: usize,
) -> Result<()> {
    if depth > MAX_PROTOBUF_GROUP_DEPTH {
        return Err(OpenUUError::Protocol(
            "protobuf group nesting exceeds limit in control frame".into(),
        ));
    }
    loop {
        if *cursor >= bytes.len() {
            return Err(OpenUUError::Protocol(
                "unterminated protobuf group in control frame".into(),
            ));
        }
        let (tag, next) = read_protobuf_varint(bytes, *cursor)?;
        *cursor = next;
        if tag == 0 {
            return Err(OpenUUError::Protocol(
                "invalid zero tag in control frame".into(),
            ));
        }
        let field_number = tag >> 3;
        let wire_type = tag & 0x07;
        if field_number == 0 {
            return Err(OpenUUError::Protocol(
                "invalid zero field number in control frame".into(),
            ));
        }
        match wire_type {
            0 => {
                let (_, next) = read_protobuf_varint(bytes, *cursor)?;
                *cursor = next;
            }
            1 => {
                *cursor = cursor
                    .checked_add(8)
                    .filter(|&end| end <= bytes.len())
                    .ok_or_else(|| {
                        OpenUUError::Protocol("truncated fixed64 in control frame".into())
                    })?;
            }
            2 => {
                let (len, next) = read_protobuf_varint(bytes, *cursor)?;
                *cursor = next;
                let len = usize::try_from(len).map_err(|_| {
                    OpenUUError::Protocol("control field length exceeds usize".into())
                })?;
                *cursor = cursor
                    .checked_add(len)
                    .filter(|&end| end <= bytes.len())
                    .ok_or_else(|| {
                        OpenUUError::Protocol("truncated length-delimited field".into())
                    })?;
            }
            3 => skip_protobuf_group(bytes, cursor, field_number, depth + 1)?,
            4 => {
                if field_number == group_field {
                    return Ok(());
                }
                return Err(OpenUUError::Protocol(
                    "mismatched protobuf end group in control frame".into(),
                ));
            }
            5 => {
                *cursor = cursor
                    .checked_add(4)
                    .filter(|&end| end <= bytes.len())
                    .ok_or_else(|| {
                        OpenUUError::Protocol("truncated fixed32 in control frame".into())
                    })?;
            }
            _ => {
                return Err(OpenUUError::Protocol(
                    "unsupported protobuf wire type in control frame".into(),
                ))
            }
        }
    }
}

fn precheck_agent_wire_bounds(bytes: &[u8]) -> Result<()> {
    let mut cursor = 0usize;
    let mut agent_field_seen = false;
    while cursor < bytes.len() {
        let (tag, next) = read_protobuf_varint(bytes, cursor)?;
        cursor = next;
        if tag == 0 {
            return Err(OpenUUError::Protocol(
                "invalid zero tag in control frame".into(),
            ));
        }
        let field_number = tag >> 3;
        let wire_type = tag & 0x07;
        if field_number == 0 {
            return Err(OpenUUError::Protocol(
                "invalid zero field number in control frame".into(),
            ));
        }
        if field_number == 80 {
            if agent_field_seen {
                return Err(OpenUUError::Protocol(
                    "duplicate Agent Monitor field in control frame".into(),
                ));
            }
            agent_field_seen = true;
            if wire_type != 2 {
                return Err(OpenUUError::Protocol(
                    "Agent Monitor control field must be length-delimited".into(),
                ));
            }
        }
        match wire_type {
            0 => {
                let (_, next) = read_protobuf_varint(bytes, cursor)?;
                cursor = next;
            }
            1 => {
                cursor = cursor
                    .checked_add(8)
                    .filter(|&end| end <= bytes.len())
                    .ok_or_else(|| {
                        OpenUUError::Protocol("truncated fixed64 in control frame".into())
                    })?;
            }
            2 => {
                let (len, next) = read_protobuf_varint(bytes, cursor)?;
                cursor = next;
                let len = usize::try_from(len).map_err(|_| {
                    OpenUUError::Protocol("control field length exceeds usize".into())
                })?;
                let end = cursor
                    .checked_add(len)
                    .filter(|&end| end <= bytes.len())
                    .ok_or_else(|| {
                        OpenUUError::Protocol("truncated length-delimited field".into())
                    })?;
                if field_number == 80 {
                    if len == 0 || len > crate::agent_wire::MAX_AGENT_FRAME_LEN {
                        return Err(OpenUUError::Protocol(
                            "Agent Monitor control wrapper exceeds 64 KiB".into(),
                        ));
                    }
                }
                cursor = end;
            }
            5 => {
                cursor = cursor
                    .checked_add(4)
                    .filter(|&end| end <= bytes.len())
                    .ok_or_else(|| {
                        OpenUUError::Protocol("truncated fixed32 in control frame".into())
                    })?;
            }
            3 => {
                skip_protobuf_group(bytes, &mut cursor, field_number, 1)?;
            }
            4 => {
                return Err(OpenUUError::Protocol(
                    "unexpected protobuf end group in control frame".into(),
                ))
            }
            _ => {
                return Err(OpenUUError::Protocol(
                    "unsupported protobuf wire type in control frame".into(),
                ))
            }
        }
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn legacy_relay_feedback_and_new_echoes_are_wire_compatible() {
        #[derive(Clone, PartialEq, prost::Message)]
        struct LegacyDelivery {
            #[prost(uint32, tag = "1")]
            estimated_kbps: u32,
        }
        let old = LegacyDelivery { estimated_kbps: 500 };
        let decoded = pb::RelayDelivery::decode(old.encode_to_vec().as_slice()).unwrap();
        assert_eq!(decoded.received_timestamp_us, None);
        assert_eq!(decoded.receiver_elapsed_us, None);
        let new = pb::RelayDelivery {
            window_id: 77,
            received_timestamp_us: Some(0),
            receiver_elapsed_us: Some(123_456),
            ..decoded
        };
        let encoded = new.encode_to_vec();
        assert_eq!(LegacyDelivery::decode(encoded.as_slice()).unwrap(), old);
        assert_eq!(pb::RelayDelivery::decode(encoded.as_slice()).unwrap(), new);
    }

    #[test]
    fn roundtrip_video_frame() {
        let frame = VideoFrame {
            codec: VideoCodec::Hevc,
            flags: VIDEO_FLAG_KEYFRAME,
            window_id: 42,
            timestamp_us: 123_456_789,
            width: 1920,
            height: 1080,
            payload: Bytes::from_static(&[0x00, 0x00, 0x00, 0x01, 0x26, 0xAA]),
        };
        let encoded = frame.encode_frame();
        let (codec, flags, win_id, ts, w, h, len) =
            VideoFrame::decode_header(&encoded[..VIDEO_HEADER_LEN]).unwrap();
        assert_eq!(codec, VideoCodec::Hevc);
        assert_eq!(flags, VIDEO_FLAG_KEYFRAME);
        assert_eq!(win_id, 42);
        assert_eq!(ts, 123_456_789);
        assert_eq!(w, 1920);
        assert_eq!(h, 1080);
        assert_eq!(len, 6);
        assert_eq!(&encoded[VIDEO_HEADER_LEN..], frame.payload.as_ref());
    }

    #[test]
    fn roundtrip_audio_frame() {
        let frame = AudioFrame {
            codec: AudioCodec::AacLc,
            flags: 0,
            channels: 2,
            sample_rate: 48_000,
            timestamp_us: 987_654_321,
            payload: Bytes::from_static(&[0x21, 0x10, 0x04, 0x60, 0x8C, 0x1C]),
        };
        let encoded = frame.encode_frame().unwrap();
        let (codec, flags, ch, sr, ts, len) =
            AudioFrame::decode_header(&encoded[..AUDIO_HEADER_LEN]).unwrap();
        assert_eq!(codec, AudioCodec::AacLc);
        assert_eq!(flags, 0);
        assert_eq!(ch, 2);
        assert_eq!(sr, 48_000);
        assert_eq!(ts, 987_654_321);
        assert_eq!(len, 6);
        assert_eq!(&encoded[AUDIO_HEADER_LEN..], frame.payload.as_ref());
    }

    #[test]
    fn roundtrip_control_envelope() {
        let env = pb::ControlEnvelope {
            seq: 7,
            payload: Some(pb::control_envelope::Payload::TextCommit(
                pb::TextCommitEvent {
                    window_id: 101,
                    text: "你好，微信！".to_string(),
                },
            )),
        };
        let framed = encode_control(&env).unwrap();
        let len = u32::from_be_bytes(framed[..4].try_into().unwrap()) as usize;
        assert_eq!(len, framed.len() - 4);
        let decoded = decode_control_payload(&framed[4..]).unwrap();
        assert_eq!(decoded, env);
    }

    #[test]
    fn agent_control_field_raw_size_and_duplicates_are_rejected_before_decode() {
        fn varint(mut value: u64) -> Vec<u8> {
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

        let mut oversized = varint((80u64 << 3) | 2);
        oversized.extend(varint((crate::agent_wire::MAX_AGENT_FRAME_LEN as u64) + 1));
        oversized.extend(vec![0u8; crate::agent_wire::MAX_AGENT_FRAME_LEN + 1]);
        assert!(matches!(
            decode_control_payload(&oversized),
            Err(OpenUUError::Protocol(_))
        ));

        let mut duplicate = varint((80u64 << 3) | 2);
        duplicate.extend(varint(2));
        duplicate.extend([0x08, 0x01]);
        duplicate.extend(varint((80u64 << 3) | 2));
        duplicate.extend(varint(2));
        duplicate.extend([0x08, 0x01]);
        assert!(matches!(
            decode_control_payload(&duplicate),
            Err(OpenUUError::Protocol(_))
        ));

        for wire_type in [0u64, 1, 5, 3] {
            let mut invalid_wire_type = varint((80u64 << 3) | wire_type);
            match wire_type {
                0 => invalid_wire_type.push(0),
                1 => invalid_wire_type.extend([0u8; 8]),
                5 => invalid_wire_type.extend([0u8; 4]),
                _ => {}
            }
            assert!(
                matches!(
                    decode_control_payload(&invalid_wire_type),
                    Err(OpenUUError::Protocol(_))
                ),
                "field 80 with wire type {wire_type} must be rejected"
            );
        }

        let valid_agent = crate::agent_wire::encode_agent_envelope(
            &crate::protocol::pb::AgentMonitorEnvelope {
                protocol_version: 1,
                frame_id: "frame-1".into(),
                sequence: 1,
                subscription_id: "sub-1".into(),
                frame: Some(pb::agent_monitor_envelope::Frame::Hello(
                    pb::AgentMonitorHello {
                        device_id: "observer-1".into(),
                        host_generation: 1,
                        supported_sources: vec![pb::AgentSourceKind::AgentSourceCodex as i32],
                        read_only: true,
                    },
                )),
            },
        )
        .unwrap();
        let valid = encode_control(&pb::ControlEnvelope {
            seq: 1,
            payload: Some(pb::control_envelope::Payload::AgentMonitor(
                pb::AgentMonitorEnvelope::decode(valid_agent.as_ref()).unwrap(),
            )),
        })
        .unwrap();
        assert!(decode_control_payload(&valid[4..]).is_ok());

        let mut unknown_group = varint((1000u64 << 3) | 3);
        unknown_group.extend(varint((1u64 << 3) | 0));
        unknown_group.push(7);
        unknown_group.extend(varint((1000u64 << 3) | 4));
        let grouped = decode_control_payload(&unknown_group)
            .expect("unknown group fields remain forward-compatible");
        assert_eq!(grouped.seq, 0);

        let mut mismatched_group = varint((1000u64 << 3) | 3);
        mismatched_group.extend(varint((1001u64 << 3) | 4));
        assert!(matches!(
            decode_control_payload(&mismatched_group),
            Err(OpenUUError::Protocol(_))
        ));
    }
}
