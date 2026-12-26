use std::collections::BTreeMap;

use crate::error::MediaError;
use crate::types::VideoCodec;

/// Fixed 12-byte RTP header size (RFC 3550).
pub const RTP_HEADER_LEN: usize = 12;

/// Parsed RFC 3550 RTP packet.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct RtpPacket {
    pub version: u8,
    pub padding: bool,
    pub extension: bool,
    pub marker: bool,
    pub payload_type: u8,
    pub sequence_number: u16,
    pub timestamp: u32,
    pub ssrc: u32,
    pub csrc: Vec<u32>,
    pub extension_profile: u16,
    pub extension_data: Vec<u8>,
    pub payload: Vec<u8>,
}

impl RtpPacket {
    /// Creates a standard RTP v2 packet with no CSRC or header extension.
    pub fn new(
        payload_type: u8,
        marker: bool,
        sequence_number: u16,
        timestamp: u32,
        ssrc: u32,
        payload: Vec<u8>,
    ) -> Self {
        Self {
            version: 2,
            padding: false,
            extension: false,
            marker,
            payload_type: payload_type & 0x7F,
            sequence_number,
            timestamp,
            ssrc,
            csrc: Vec::new(),
            extension_profile: 0,
            extension_data: Vec::new(),
            payload,
        }
    }

    /// Encodes the RTP packet to wire bytes.
    pub fn encode(&self) -> Vec<u8> {
        let cc = self.csrc.len().min(15);
        let has_ext = self.extension && !self.extension_data.is_empty();
        let ext_words = if has_ext {
            self.extension_data.len().div_ceil(4)
        } else {
            0
        };
        let total_len = RTP_HEADER_LEN
            + cc * 4
            + if has_ext { 4 + ext_words * 4 } else { 0 }
            + self.payload.len();
        let mut out = Vec::with_capacity(total_len);

        let b0 = ((self.version & 0x03) << 6)
            | (if self.padding { 0x20 } else { 0 })
            | (if has_ext { 0x10 } else { 0 })
            | (cc as u8 & 0x0F);
        let b1 = (if self.marker { 0x80 } else { 0 }) | (self.payload_type & 0x7F);

        out.push(b0);
        out.push(b1);
        out.extend_from_slice(&self.sequence_number.to_be_bytes());
        out.extend_from_slice(&self.timestamp.to_be_bytes());
        out.extend_from_slice(&self.ssrc.to_be_bytes());

        for c in self.csrc.iter().take(cc) {
            out.extend_from_slice(&c.to_be_bytes());
        }

        if has_ext {
            out.extend_from_slice(&self.extension_profile.to_be_bytes());
            out.extend_from_slice(&(ext_words as u16).to_be_bytes());
            out.extend_from_slice(&self.extension_data);
            let pad = ext_words * 4 - self.extension_data.len();
            out.resize(out.len() + pad, 0);
        }

        out.extend_from_slice(&self.payload);
        out
    }

    /// Decodes an RTP packet from wire bytes.
    pub fn decode(bytes: &[u8]) -> Result<Self, MediaError> {
        if bytes.len() < RTP_HEADER_LEN {
            return Err(MediaError::InvalidRtpPacket(format!(
                "packet too short: {} bytes",
                bytes.len()
            )));
        }

        let b0 = bytes[0];
        let version = (b0 >> 6) & 0x03;
        if version != 2 {
            return Err(MediaError::InvalidRtpPacket(format!(
                "unsupported RTP version: {version}"
            )));
        }
        let padding = (b0 & 0x20) != 0;
        let extension = (b0 & 0x10) != 0;
        let cc = (b0 & 0x0F) as usize;

        let b1 = bytes[1];
        let marker = (b1 & 0x80) != 0;
        let payload_type = b1 & 0x7F;
        let sequence_number = u16::from_be_bytes([bytes[2], bytes[3]]);
        let timestamp = u32::from_be_bytes([bytes[4], bytes[5], bytes[6], bytes[7]]);
        let ssrc = u32::from_be_bytes([bytes[8], bytes[9], bytes[10], bytes[11]]);

        let mut offset = RTP_HEADER_LEN;
        if bytes.len() < offset + cc * 4 {
            return Err(MediaError::InvalidRtpPacket("truncated CSRC list".into()));
        }
        let mut csrc = Vec::with_capacity(cc);
        for _ in 0..cc {
            csrc.push(u32::from_be_bytes([
                bytes[offset],
                bytes[offset + 1],
                bytes[offset + 2],
                bytes[offset + 3],
            ]));
            offset += 4;
        }

        let mut extension_profile = 0;
        let mut extension_data = Vec::new();
        if extension {
            if bytes.len() < offset + 4 {
                return Err(MediaError::InvalidRtpPacket(
                    "truncated RTP extension header".into(),
                ));
            }
            extension_profile = u16::from_be_bytes([bytes[offset], bytes[offset + 1]]);
            let ext_words = u16::from_be_bytes([bytes[offset + 2], bytes[offset + 3]]) as usize;
            offset += 4;
            let ext_len = ext_words * 4;
            if bytes.len() < offset + ext_len {
                return Err(MediaError::InvalidRtpPacket(
                    "truncated RTP extension body".into(),
                ));
            }
            extension_data = bytes[offset..offset + ext_len].to_vec();
            offset += ext_len;
        }

        let mut end = bytes.len();
        if padding {
            if end <= offset {
                return Err(MediaError::InvalidRtpPacket(
                    "padding flag set with empty payload".into(),
                ));
            }
            let pad_len = bytes[end - 1] as usize;
            if pad_len == 0 || end - offset < pad_len {
                return Err(MediaError::InvalidRtpPacket(
                    "invalid RTP padding length".into(),
                ));
            }
            end -= pad_len;
        }

        Ok(Self {
            version,
            padding,
            extension,
            marker,
            payload_type,
            sequence_number,
            timestamp,
            ssrc,
            csrc,
            extension_profile,
            extension_data,
            payload: bytes[offset..end].to_vec(),
        })
    }
}

/// Strips a single leading 3-byte (`0x000001`) or 4-byte (`0x00000001`) Annex-B start code.
pub fn strip_annex_b_start_code(data: &[u8]) -> &[u8] {
    if data.len() >= 4 && data[0] == 0 && data[1] == 0 && data[2] == 0 && data[3] == 1 {
        &data[4..]
    } else if data.len() >= 3 && data[0] == 0 && data[1] == 0 && data[2] == 1 {
        &data[3..]
    } else {
        data
    }
}

/// Splits an Annex-B bitstream into individual raw NAL unit slices (without start codes).
pub fn split_annex_b_nalus(data: &[u8]) -> Vec<&[u8]> {
    if data.is_empty() {
        return Vec::new();
    }

    let mut nalus = Vec::new();
    let mut i = 0;
    let mut start: Option<usize> = None;

    while i + 2 < data.len() {
        let prefix_len = if data[i] == 0 && data[i + 1] == 0 && data[i + 2] == 1 {
            Some(3)
        } else if i + 3 < data.len()
            && data[i] == 0
            && data[i + 1] == 0
            && data[i + 2] == 0
            && data[i + 3] == 1
        {
            Some(4)
        } else {
            None
        };

        if let Some(plen) = prefix_len {
            if let Some(s) = start {
                if i > s {
                    nalus.push(&data[s..i]);
                }
            }
            start = Some(i + plen);
            i += plen;
        } else {
            i += 1;
        }
    }

    match start {
        Some(s) if s < data.len() => nalus.push(&data[s..]),
        None => nalus.push(data),
        _ => {}
    }

    nalus
}

/// Returns `true` if the Annex-B H.264 access unit contains an IDR slice (type 5).
pub fn is_h264_keyframe(data: &[u8]) -> bool {
    split_annex_b_nalus(data)
        .iter()
        .any(|nalu| !nalu.is_empty() && (nalu[0] & 0x1F) == 5)
}

/// Returns `true` if the Annex-B H.265 access unit contains an IRAP slice (types 19..=21).
pub fn is_h265_keyframe(data: &[u8]) -> bool {
    split_annex_b_nalus(data).iter().any(|nalu| {
        if nalu.is_empty() {
            return false;
        }
        let nal_type = (nalu[0] >> 1) & 0x3F;
        (19..=21).contains(&nal_type)
    })
}

/// Shared polymorphic interface for RTP payload packetizers.
pub trait RtpPacketizer: Send + Sync {
    fn codec_mime(&self) -> &'static str;
    fn default_payload_type(&self) -> u8;
    fn clock_rate_hz(&self) -> u32;
    fn sdp_attributes(&self, payload_type: Option<u8>, bitrate_bps: u32, fps: u32) -> Vec<String>;
    fn packetize(
        &self,
        frame_bytes: &[u8],
        rtp_timestamp: u32,
        ssrc: u32,
        start_seq: u16,
        max_payload_size: usize,
        is_keyframe: bool,
    ) -> Vec<RtpPacket>;
    fn depacketize(&self, packets: &[RtpPacket]) -> Vec<u8>;
}

fn wrap_payloads(
    payloads: Vec<Vec<u8>>,
    payload_type: u8,
    rtp_timestamp: u32,
    ssrc: u32,
    start_seq: u16,
) -> Vec<RtpPacket> {
    let total = payloads.len();
    payloads
        .into_iter()
        .enumerate()
        .map(|(i, p)| {
            RtpPacket::new(
                payload_type,
                i + 1 == total,
                start_seq.wrapping_add(i as u16),
                rtp_timestamp,
                ssrc,
                p,
            )
        })
        .collect()
}

fn append_annex_b_nalus(nal_units: &[Vec<u8>]) -> Vec<u8> {
    let cap: usize = nal_units.iter().map(|n| n.len() + 4).sum();
    let mut out = Vec::with_capacity(cap);
    for nalu in nal_units {
        if nalu.len() >= 4 && nalu[0] == 0 && nalu[1] == 0 && nalu[2] == 0 && nalu[3] == 1 {
            out.extend_from_slice(nalu);
        } else if nalu.len() >= 3 && nalu[0] == 0 && nalu[1] == 0 && nalu[2] == 1 {
            out.push(0);
            out.extend_from_slice(nalu);
        } else {
            out.extend_from_slice(&[0, 0, 0, 1]);
            out.extend_from_slice(nalu);
        }
    }
    out
}

/// H.264 (AVC) RTP payload packetizer (RFC 6184: Single NAL, STAP-A, FU-A).
#[derive(Debug, Default, Clone, Copy)]
pub struct H264Packetizer;

impl H264Packetizer {
    pub const NAL_TYPE_STAP_A: u8 = 24;
    pub const NAL_TYPE_FU_A: u8 = 28;

    /// Packs multiple small H.264 NAL units into a STAP-A (type 24) aggregation packet.
    pub fn build_stap_a(&self, nal_units: &[&[u8]]) -> Vec<u8> {
        let mut max_nri = 0u8;
        let mut total = 1usize;
        for nalu in nal_units {
            if nalu.is_empty() {
                continue;
            }
            max_nri = max_nri.max((nalu[0] >> 5) & 0x03);
            total += 2 + nalu.len();
        }
        let mut out = Vec::with_capacity(total);
        out.push((max_nri << 5) | Self::NAL_TYPE_STAP_A);
        for nalu in nal_units {
            if nalu.is_empty() {
                continue;
            }
            out.extend_from_slice(&(nalu.len() as u16).to_be_bytes());
            out.extend_from_slice(nalu);
        }
        out
    }

    fn fragment_nalu(&self, nalu: &[u8], max_payload_size: usize) -> Vec<Vec<u8>> {
        if nalu.is_empty() {
            return Vec::new();
        }
        if nalu.len() <= max_payload_size {
            return vec![nalu.to_vec()];
        }

        let header = nalu[0];
        let fnri = header & 0xE0;
        let orig_type = header & 0x1F;
        let fu_indicator = fnri | Self::NAL_TYPE_FU_A;
        let body = &nalu[1..];
        let max_chunk = max_payload_size.saturating_sub(2).max(1);

        let mut out = Vec::with_capacity(body.len().div_ceil(max_chunk));
        let mut offset = 0;
        while offset < body.len() {
            let chunk_len = (body.len() - offset).min(max_chunk);
            let is_first = offset == 0;
            let is_last = offset + chunk_len >= body.len();
            let fu_header = ((is_first as u8) << 7) | ((is_last as u8) << 6) | orig_type;

            let mut pkt = Vec::with_capacity(2 + chunk_len);
            pkt.push(fu_indicator);
            pkt.push(fu_header);
            pkt.extend_from_slice(&body[offset..offset + chunk_len]);
            out.push(pkt);
            offset += chunk_len;
        }
        out
    }
}

impl RtpPacketizer for H264Packetizer {
    fn codec_mime(&self) -> &'static str {
        "H264"
    }

    fn default_payload_type(&self) -> u8 {
        96
    }

    fn clock_rate_hz(&self) -> u32 {
        90_000
    }

    fn sdp_attributes(&self, payload_type: Option<u8>, _bitrate_bps: u32, fps: u32) -> Vec<String> {
        let pt = payload_type.unwrap_or_else(|| self.default_payload_type());
        vec![
            format!("a=rtpmap:{pt} H264/{}", self.clock_rate_hz()),
            format!("a=fmtp:{pt} packetization-mode=1;profile-level-id=42e01f"),
            format!("a=framerate:{fps}"),
        ]
    }

    fn packetize(
        &self,
        frame_bytes: &[u8],
        rtp_timestamp: u32,
        ssrc: u32,
        start_seq: u16,
        max_payload_size: usize,
        _is_keyframe: bool,
    ) -> Vec<RtpPacket> {
        let mut payloads = Vec::new();
        for nalu in split_annex_b_nalus(frame_bytes) {
            payloads.extend(self.fragment_nalu(nalu, max_payload_size));
        }
        wrap_payloads(
            payloads,
            self.default_payload_type(),
            rtp_timestamp,
            ssrc,
            start_seq,
        )
    }

    fn depacketize(&self, packets: &[RtpPacket]) -> Vec<u8> {
        let mut nal_units: Vec<Vec<u8>> = Vec::new();
        let mut fu_buf: Vec<u8> = Vec::new();
        let mut active_header: Option<u8> = None;

        for pkt in packets {
            let p = &pkt.payload;
            if p.is_empty() {
                continue;
            }
            let nal_type = p[0] & 0x1F;
            if nal_type == Self::NAL_TYPE_FU_A {
                if p.len() < 2 {
                    continue;
                }
                let fu_indicator = p[0];
                let fu_header = p[1];
                let is_start = (fu_header & 0x80) != 0;
                let is_end = (fu_header & 0x40) != 0;

                if is_start {
                    fu_buf.clear();
                    active_header = Some((fu_indicator & 0xE0) | (fu_header & 0x1F));
                    fu_buf.extend_from_slice(&p[2..]);
                } else if active_header.is_some() {
                    fu_buf.extend_from_slice(&p[2..]);
                }

                if is_end {
                    if let Some(hdr) = active_header.take() {
                        let mut full = Vec::with_capacity(1 + fu_buf.len());
                        full.push(hdr);
                        full.extend_from_slice(&fu_buf);
                        nal_units.push(full);
                        fu_buf.clear();
                    }
                }
            } else if nal_type == Self::NAL_TYPE_STAP_A {
                active_header = None;
                fu_buf.clear();
                let mut offset = 1;
                while offset + 2 <= p.len() {
                    let len = u16::from_be_bytes([p[offset], p[offset + 1]]) as usize;
                    offset += 2;
                    if offset + len <= p.len() {
                        nal_units.push(p[offset..offset + len].to_vec());
                        offset += len;
                    } else {
                        break;
                    }
                }
            } else if (1..=23).contains(&nal_type) {
                active_header = None;
                fu_buf.clear();
                nal_units.push(p.to_vec());
            }
        }

        append_annex_b_nalus(&nal_units)
    }
}

/// H.265 (HEVC) RTP payload packetizer (RFC 7798: Single NAL, AP, FU).
#[derive(Debug, Default, Clone, Copy)]
pub struct H265Packetizer;

impl H265Packetizer {
    pub const HEVC_TYPE_AP: u8 = 48;
    pub const HEVC_TYPE_FU: u8 = 49;

    fn fragment_nalu(&self, nalu: &[u8], max_payload_size: usize) -> Vec<Vec<u8>> {
        if nalu.len() < 2 {
            return Vec::new();
        }
        if nalu.len() <= max_payload_size {
            return vec![nalu.to_vec()];
        }

        let b0 = nalu[0];
        let b1 = nalu[1];
        let orig_type = (b0 >> 1) & 0x3F;
        let payload_hdr0 = (b0 & 0x81) | ((Self::HEVC_TYPE_FU & 0x3F) << 1);
        let payload_hdr1 = b1;
        let body = &nalu[2..];
        let max_chunk = max_payload_size.saturating_sub(3).max(1);

        let mut out = Vec::with_capacity(body.len().div_ceil(max_chunk));
        let mut offset = 0;
        while offset < body.len() {
            let chunk_len = (body.len() - offset).min(max_chunk);
            let is_first = offset == 0;
            let is_last = offset + chunk_len >= body.len();
            let fu_header = ((is_first as u8) << 7) | ((is_last as u8) << 6) | orig_type;

            let mut pkt = Vec::with_capacity(3 + chunk_len);
            pkt.push(payload_hdr0);
            pkt.push(payload_hdr1);
            pkt.push(fu_header);
            pkt.extend_from_slice(&body[offset..offset + chunk_len]);
            out.push(pkt);
            offset += chunk_len;
        }
        out
    }
}

impl RtpPacketizer for H265Packetizer {
    fn codec_mime(&self) -> &'static str {
        "H265"
    }

    fn default_payload_type(&self) -> u8 {
        97
    }

    fn clock_rate_hz(&self) -> u32 {
        90_000
    }

    fn sdp_attributes(&self, payload_type: Option<u8>, _bitrate_bps: u32, fps: u32) -> Vec<String> {
        let pt = payload_type.unwrap_or_else(|| self.default_payload_type());
        vec![
            format!("a=rtpmap:{pt} H265/{}", self.clock_rate_hz()),
            format!("a=fmtp:{pt} profile-space=0;profile-id=1;tier-flag=0;level-id=120"),
            format!("a=framerate:{fps}"),
        ]
    }

    fn packetize(
        &self,
        frame_bytes: &[u8],
        rtp_timestamp: u32,
        ssrc: u32,
        start_seq: u16,
        max_payload_size: usize,
        _is_keyframe: bool,
    ) -> Vec<RtpPacket> {
        let mut payloads = Vec::new();
        for nalu in split_annex_b_nalus(frame_bytes) {
            payloads.extend(self.fragment_nalu(nalu, max_payload_size));
        }
        wrap_payloads(
            payloads,
            self.default_payload_type(),
            rtp_timestamp,
            ssrc,
            start_seq,
        )
    }

    fn depacketize(&self, packets: &[RtpPacket]) -> Vec<u8> {
        let mut nal_units: Vec<Vec<u8>> = Vec::new();
        let mut fu_buf: Vec<u8> = Vec::new();
        let mut active_hdr: Option<(u8, u8)> = None;

        for pkt in packets {
            let p = &pkt.payload;
            if p.len() < 2 {
                continue;
            }
            let nal_type = (p[0] >> 1) & 0x3F;
            if nal_type == Self::HEVC_TYPE_FU {
                if p.len() < 3 {
                    continue;
                }
                let fu_header = p[2];
                let is_start = (fu_header & 0x80) != 0;
                let is_end = (fu_header & 0x40) != 0;
                if is_start {
                    fu_buf.clear();
                    let orig_type = fu_header & 0x3F;
                    active_hdr = Some(((p[0] & 0x81) | (orig_type << 1), p[1]));
                    fu_buf.extend_from_slice(&p[3..]);
                } else if active_hdr.is_some() {
                    fu_buf.extend_from_slice(&p[3..]);
                }

                if is_end {
                    if let Some((b0, b1)) = active_hdr.take() {
                        let mut full = Vec::with_capacity(2 + fu_buf.len());
                        full.push(b0);
                        full.push(b1);
                        full.extend_from_slice(&fu_buf);
                        nal_units.push(full);
                        fu_buf.clear();
                    }
                }
            } else if nal_type == Self::HEVC_TYPE_AP {
                active_hdr = None;
                fu_buf.clear();
                let mut offset = 2;
                while offset + 2 <= p.len() {
                    let len = u16::from_be_bytes([p[offset], p[offset + 1]]) as usize;
                    offset += 2;
                    if offset + len <= p.len() {
                        nal_units.push(p[offset..offset + len].to_vec());
                        offset += len;
                    } else {
                        break;
                    }
                }
            } else if nal_type < 48 {
                active_hdr = None;
                fu_buf.clear();
                nal_units.push(p.to_vec());
            }
        }

        append_annex_b_nalus(&nal_units)
    }
}

/// AV1 RTP payload packetizer (AOMedia / IETF AVTCORE AV1-RTP v1.0).
#[derive(Debug, Default, Clone, Copy)]
pub struct Av1Packetizer;

impl Av1Packetizer {
    pub fn encode_leb128(mut value: u64) -> Vec<u8> {
        let mut out = Vec::new();
        loop {
            let mut byte = (value & 0x7F) as u8;
            value >>= 7;
            if value != 0 {
                byte |= 0x80;
            }
            out.push(byte);
            if value == 0 {
                break;
            }
        }
        out
    }

    pub fn decode_leb128(data: &[u8], offset: usize) -> (u64, usize) {
        let mut value = 0u64;
        let mut shift = 0u32;
        let mut read = 0usize;
        while offset + read < data.len() && shift < 64 {
            let byte = data[offset + read];
            value |= u64::from(byte & 0x7F) << shift;
            read += 1;
            if (byte & 0x80) == 0 {
                break;
            }
            shift += 7;
        }
        (value, read)
    }
}

impl RtpPacketizer for Av1Packetizer {
    fn codec_mime(&self) -> &'static str {
        "AV1"
    }

    fn default_payload_type(&self) -> u8 {
        98
    }

    fn clock_rate_hz(&self) -> u32 {
        90_000
    }

    fn sdp_attributes(&self, payload_type: Option<u8>, _bitrate_bps: u32, fps: u32) -> Vec<String> {
        let pt = payload_type.unwrap_or_else(|| self.default_payload_type());
        vec![
            format!("a=rtpmap:{pt} AV1/{}", self.clock_rate_hz()),
            format!("a=fmtp:{pt} profile=0;level-idx=8;tier=0"),
            format!("a=framerate:{fps}"),
        ]
    }

    fn packetize(
        &self,
        frame_bytes: &[u8],
        rtp_timestamp: u32,
        ssrc: u32,
        start_seq: u16,
        max_payload_size: usize,
        is_keyframe: bool,
    ) -> Vec<RtpPacket> {
        let clean = strip_annex_b_start_code(frame_bytes);
        if clean.is_empty() {
            return Vec::new();
        }
        let max_chunk = max_payload_size.saturating_sub(1).max(1);
        let mut payloads = Vec::with_capacity(clean.len().div_ceil(max_chunk));
        let mut offset = 0;

        while offset < clean.len() {
            let chunk_len = (clean.len() - offset).min(max_chunk);
            let is_first = offset == 0;
            let is_last = offset + chunk_len >= clean.len();
            let z = if is_first { 0 } else { 1 };
            let y = if is_last { 0 } else { 1 };
            let n = if is_first && is_keyframe { 1 } else { 0 };
            let agg_header = (z << 7) | (y << 6) | (1 << 4) | (n << 3);

            let mut pkt = Vec::with_capacity(1 + chunk_len);
            pkt.push(agg_header);
            pkt.extend_from_slice(&clean[offset..offset + chunk_len]);
            payloads.push(pkt);
            offset += chunk_len;
        }

        wrap_payloads(
            payloads,
            self.default_payload_type(),
            rtp_timestamp,
            ssrc,
            start_seq,
        )
    }

    fn depacketize(&self, packets: &[RtpPacket]) -> Vec<u8> {
        let mut out = Vec::new();
        for pkt in packets {
            let p = &pkt.payload;
            if p.len() < 2 {
                continue;
            }
            let agg = p[0];
            let w = (agg >> 4) & 0x03;
            if w == 0 {
                let mut offset = 1;
                while offset < p.len() {
                    let (len, read) = Self::decode_leb128(p, offset);
                    offset += read;
                    let end = (offset + len as usize).min(p.len());
                    out.extend_from_slice(&p[offset..end]);
                    offset = end;
                }
            } else {
                let z = (agg >> 7) & 0x01;
                if z == 1 && out.is_empty() {
                    continue;
                }
                out.extend_from_slice(&p[1..]);
            }
        }
        out
    }
}

/// Opus audio RTP payload packetizer (RFC 7587).
#[derive(Debug, Default, Clone, Copy)]
pub struct OpusPacketizer;

impl RtpPacketizer for OpusPacketizer {
    fn codec_mime(&self) -> &'static str {
        "opus"
    }

    fn default_payload_type(&self) -> u8 {
        111
    }

    fn clock_rate_hz(&self) -> u32 {
        48_000
    }

    fn sdp_attributes(&self, payload_type: Option<u8>, bitrate_bps: u32, _fps: u32) -> Vec<String> {
        let pt = payload_type.unwrap_or_else(|| self.default_payload_type());
        vec![
            format!("a=rtpmap:{pt} opus/{}/2", self.clock_rate_hz()),
            format!(
                "a=fmtp:{pt} minptime=10;useinbandfec=1;maxaveragebitrate={bitrate_bps};stereo=0"
            ),
        ]
    }

    fn packetize(
        &self,
        frame_bytes: &[u8],
        rtp_timestamp: u32,
        ssrc: u32,
        start_seq: u16,
        _max_payload_size: usize,
        _is_keyframe: bool,
    ) -> Vec<RtpPacket> {
        if frame_bytes.is_empty() {
            return Vec::new();
        }
        vec![RtpPacket::new(
            self.default_payload_type(),
            true,
            start_seq,
            rtp_timestamp,
            ssrc,
            frame_bytes.to_vec(),
        )]
    }

    fn depacketize(&self, packets: &[RtpPacket]) -> Vec<u8> {
        let cap: usize = packets.iter().map(|p| p.payload.len()).sum();
        let mut out = Vec::with_capacity(cap);
        for pkt in packets {
            out.extend_from_slice(&pkt.payload);
        }
        out
    }
}

/// Uncompressed 48 kHz 16-bit PCM RTP packetizer (RFC 3551 `audio/L16`).
#[derive(Debug, Default, Clone, Copy)]
pub struct PcmRtpPacketizer {
    pub channels: u8,
}

impl RtpPacketizer for PcmRtpPacketizer {
    fn codec_mime(&self) -> &'static str {
        "L16"
    }

    fn default_payload_type(&self) -> u8 {
        99
    }

    fn clock_rate_hz(&self) -> u32 {
        48_000
    }

    fn sdp_attributes(
        &self,
        payload_type: Option<u8>,
        _bitrate_bps: u32,
        _fps: u32,
    ) -> Vec<String> {
        let pt = payload_type.unwrap_or_else(|| self.default_payload_type());
        let ch = self.channels.max(1);
        vec![format!("a=rtpmap:{pt} L16/{}/{ch}", self.clock_rate_hz())]
    }

    fn packetize(
        &self,
        frame_bytes: &[u8],
        rtp_timestamp: u32,
        ssrc: u32,
        start_seq: u16,
        max_payload_size: usize,
        _is_keyframe: bool,
    ) -> Vec<RtpPacket> {
        if frame_bytes.is_empty() {
            return Vec::new();
        }
        let max_chunk = (max_payload_size & !1).max(2);
        let payloads: Vec<Vec<u8>> = frame_bytes.chunks(max_chunk).map(|c| c.to_vec()).collect();
        wrap_payloads(
            payloads,
            self.default_payload_type(),
            rtp_timestamp,
            ssrc,
            start_seq,
        )
    }

    fn depacketize(&self, packets: &[RtpPacket]) -> Vec<u8> {
        let cap: usize = packets.iter().map(|p| p.payload.len()).sum();
        let mut out = Vec::with_capacity(cap);
        for pkt in packets {
            out.extend_from_slice(&pkt.payload);
        }
        out
    }
}

/// Returns the polymorphic RTP packetizer for a given [`VideoCodec`].
pub fn video_packetizer(codec: VideoCodec) -> Box<dyn RtpPacketizer> {
    match codec {
        VideoCodec::H264 => Box::new(H264Packetizer),
        VideoCodec::H265 => Box::new(H265Packetizer),
        VideoCodec::Av1 => Box::new(Av1Packetizer),
    }
}

/// Complete video access unit emitted by [`RtpVideoAssembler`].
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct AssembledVideoFrame {
    pub timestamp: u32,
    pub data: Vec<u8>,
    pub is_keyframe: bool,
}

struct PendingVideoFrame {
    packets: BTreeMap<u16, RtpPacket>,
    end_seq: Option<u16>,
    order: u64,
}

/// Bounded, wraparound-safe stateful RTP video frame assembler.
///
/// Reassembles fragmented FU-A (H.264), FU (H.265), and OBU (AV1) video frames across
/// multiple RTP packets, including out-of-order / NACK-retransmitted packets that arrive
/// after the `marker` packet.
pub struct RtpVideoAssembler {
    pending: BTreeMap<u32, PendingVideoFrame>,
    next_order: u64,
    max_pending: usize,
    dropped_incomplete_frames: u64,
}

impl Default for RtpVideoAssembler {
    fn default() -> Self {
        Self::new()
    }
}

impl RtpVideoAssembler {
    /// Creates an assembler with a default bound of 8 active RTP timestamps.
    pub fn new() -> Self {
        Self {
            pending: BTreeMap::new(),
            next_order: 0,
            max_pending: 8,
            dropped_incomplete_frames: 0,
        }
    }

    /// Number of incomplete frames evicted due to missing packets or buffer pressure.
    pub fn dropped_incomplete_frames(&self) -> u64 {
        self.dropped_incomplete_frames
    }

    /// Inserts an incoming RTP video packet and returns a completed frame when every
    /// packet up to `marker` is present contiguously with a valid fragment start.
    pub fn push(
        &mut self,
        pkt: RtpPacket,
        codec: VideoCodec,
        depacketizer: &dyn RtpPacketizer,
    ) -> Option<AssembledVideoFrame> {
        let ts = pkt.timestamp;
        let seq = pkt.sequence_number;
        let marker = pkt.marker;

        let entry = self.pending.entry(ts).or_insert_with(|| {
            let order = self.next_order;
            self.next_order = self.next_order.wrapping_add(1);
            PendingVideoFrame {
                packets: BTreeMap::new(),
                end_seq: None,
                order,
            }
        });

        entry.packets.entry(seq).or_insert(pkt);
        if marker {
            entry.end_seq = Some(seq);
        }

        let ready: Option<(u64, Vec<RtpPacket>, bool)> = if let Some(end_seq) = entry.end_seq {
            // Walk backwards from `end_seq` through the contiguous suffix so stale packets
            // from an earlier dropped attempt sharing the same timestamp never deadlock assembly.
            let mut suffix: Vec<&RtpPacket> = Vec::new();
            let mut cursor = end_seq;
            while let Some(p) = entry.packets.get(&cursor) {
                suffix.push(p);
                if suffix.len() > 4096 {
                    break;
                }
                cursor = cursor.wrapping_sub(1);
            }
            suffix.reverse();

            if let Some(first) = suffix.first() {
                if is_valid_video_fragment_start(codec, &first.payload) {
                    let frame_order = entry.order;
                    let av1_keyframe = first.payload.first().is_some_and(|b| (b & 0x08) != 0);
                    let owned_ordered: Vec<RtpPacket> = suffix.into_iter().cloned().collect();
                    Some((frame_order, owned_ordered, av1_keyframe))
                } else {
                    None
                }
            } else {
                None
            }
        } else {
            None
        };

        let completed = if let Some((frame_order, owned_ordered, av1_keyframe)) = ready {
            let data = depacketizer.depacketize(&owned_ordered);
            self.pending.remove(&ts);

            // Evict stale incomplete frames more than 6 frames older than this completed one.
            let before = self.pending.len();
            self.pending
                .retain(|_, v| frame_order.saturating_sub(v.order) <= 6);
            self.dropped_incomplete_frames += (before - self.pending.len()) as u64;

            if !data.is_empty() {
                let is_keyframe = match codec {
                    VideoCodec::H264 => is_h264_keyframe(&data),
                    VideoCodec::H265 => is_h265_keyframe(&data),
                    VideoCodec::Av1 => av1_keyframe,
                };
                Some(AssembledVideoFrame {
                    timestamp: ts,
                    data,
                    is_keyframe,
                })
            } else {
                None
            }
        } else {
            None
        };

        // Keep pending map strictly bounded.
        while self.pending.len() > self.max_pending {
            let oldest_ts = self
                .pending
                .iter()
                .min_by_key(|(_, v)| v.order)
                .map(|(k, _)| *k);
            if let Some(k) = oldest_ts {
                self.pending.remove(&k);
                self.dropped_incomplete_frames += 1;
            } else {
                break;
            }
        }

        completed
    }
}

fn is_valid_video_fragment_start(codec: VideoCodec, payload: &[u8]) -> bool {
    match codec {
        VideoCodec::H264 => {
            if payload.len() >= 2 && (payload[0] & 0x1F) == H264Packetizer::NAL_TYPE_FU_A {
                (payload[1] & 0x80) != 0
            } else {
                !payload.is_empty()
            }
        }
        VideoCodec::H265 => {
            if payload.len() >= 3 && ((payload[0] >> 1) & 0x3F) == H265Packetizer::HEVC_TYPE_FU {
                (payload[2] & 0x80) != 0
            } else {
                payload.len() >= 2
            }
        }
        VideoCodec::Av1 => payload.first().is_some_and(|b| (b & 0x80) == 0),
    }
}
