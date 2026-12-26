use crate::error::MediaError;
use crate::types::{AudioCodec, EncodedAudioFrame, EncodedVideoFrame, VideoCodec};

/// ISO/IEC 13818-1 MPEG-TS packet length in bytes.
pub const TS_PACKET_SIZE: usize = 188;
/// MPEG-TS sync byte.
pub const TS_SYNC_BYTE: u8 = 0x47;
pub const PID_PAT: u16 = 0x0000;
pub const PID_PMT: u16 = 0x1000;
pub const PID_VIDEO: u16 = 0x0100;
pub const PID_AUDIO: u16 = 0x0101;

const STREAM_TYPE_H264: u8 = 0x1B;
const STREAM_TYPE_H265: u8 = 0x24;
const STREAM_TYPE_PRIVATE_DATA: u8 = 0x06;

const STREAM_ID_VIDEO: u8 = 0xE0;
const STREAM_ID_AUDIO: u8 = 0xBD; // Private stream 1 (Opus / LPCM in MPEG-TS)

/// Computes ISO/IEC 13818-1 MPEG-2 CRC-32 (`0x04C11DB7`, init `0xFFFFFFFF`, no final XOR).
pub fn mpeg2_crc32(data: &[u8]) -> u32 {
    let mut crc: u32 = 0xFFFF_FFFF;
    for &byte in data {
        crc ^= u32::from(byte) << 24;
        for _ in 0..8 {
            if (crc & 0x8000_0000) != 0 {
                crc = (crc << 1) ^ 0x04C1_1DB7;
            } else {
                crc <<= 1;
            }
        }
    }
    crc
}

/// Output item emitted by [`MpegTsDemuxer`].
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum DemuxedPacket {
    Video(EncodedVideoFrame),
    Audio(EncodedAudioFrame),
}

/// ISO/IEC 13818-1 MPEG-TS muxer compatible with OBS Studio, FFmpeg, and VLC 3+.
#[derive(Debug)]
pub struct MpegTsMuxer {
    video_codec: VideoCodec,
    audio_codec: AudioCodec,
    audio_channels: u8,
    cc_pat: u8,
    cc_pmt: u8,
    cc_video: u8,
    cc_audio: u8,
    packets_since_psi: usize,
    psi_interval: usize,
    width: u32,
    height: u32,
}

impl MpegTsMuxer {
    pub fn new(video_codec: VideoCodec, audio_codec: AudioCodec, audio_channels: u8) -> Self {
        Self {
            video_codec,
            audio_codec,
            audio_channels: audio_channels.max(1),
            cc_pat: 0,
            cc_pmt: 0,
            cc_video: 0,
            cc_audio: 0,
            packets_since_psi: usize::MAX / 2,
            psi_interval: 20,
            width: 0,
            height: 0,
        }
    }

    /// Muxes an encoded video access unit into 188-byte MPEG-TS packets.
    pub fn mux_video(&mut self, frame: &EncodedVideoFrame) -> Vec<u8> {
        self.video_codec = frame.codec;
        self.width = frame.width;
        self.height = frame.height;
        let pts_90k = us_to_90khz(frame.pts_us);

        let mut out = Vec::new();
        if frame.is_keyframe || self.packets_since_psi >= self.psi_interval {
            out.extend_from_slice(&self.build_pat_packet());
            out.extend_from_slice(&self.build_pmt_packet());
            self.packets_since_psi = 0;
        }

        let pes = build_pes_packet(STREAM_ID_VIDEO, pts_90k, &frame.data);
        let pcr_base = if frame.is_keyframe {
            Some(pts_90k)
        } else {
            None
        };
        let packets = packetize_pes(
            PID_VIDEO,
            &mut self.cc_video,
            &pes,
            pcr_base,
            frame.is_keyframe,
        );
        self.packets_since_psi += packets.len() / TS_PACKET_SIZE;
        out.extend_from_slice(&packets);
        out
    }

    /// Muxes an encoded audio frame (Opus or PCM 48 kHz) into 188-byte MPEG-TS packets.
    pub fn mux_audio(&mut self, frame: &EncodedAudioFrame) -> Vec<u8> {
        self.audio_codec = frame.codec;
        self.audio_channels = frame.channels.max(1);
        let pts_90k = us_to_90khz(frame.pts_us);

        let payload = match frame.codec {
            AudioCodec::Opus => wrap_opus_au(&frame.data),
            AudioCodec::Pcm48k => frame.data.clone(),
        };

        let pes = build_pes_packet(STREAM_ID_AUDIO, pts_90k, &payload);
        let packets = packetize_pes(PID_AUDIO, &mut self.cc_audio, &pes, None, false);
        self.packets_since_psi += packets.len() / TS_PACKET_SIZE;
        packets
    }

    fn build_pat_packet(&mut self) -> [u8; TS_PACKET_SIZE] {
        let mut section = vec![
            0x00, // table_id = PAT
            0xB0,
            0x0D, // section_syntax_indicator=1, section_length=13
            0x00,
            0x01, // transport_stream_id
            0xC1, // version=0, current_next=1
            0x00, // section_number
            0x00, // last_section_number
            0x00,
            0x01, // program_number = 1
            0xE0 | ((PID_PMT >> 8) as u8 & 0x1F),
            (PID_PMT & 0xFF) as u8,
        ];
        let crc = mpeg2_crc32(&section);
        section.extend_from_slice(&crc.to_be_bytes());
        build_psi_packet(PID_PAT, &mut self.cc_pat, &section)
    }

    fn build_pmt_packet(&mut self) -> [u8; TS_PACKET_SIZE] {
        let mut es_info = Vec::new();

        // Video elementary stream entry
        match self.video_codec {
            VideoCodec::H264 => {
                es_info.extend_from_slice(&[
                    STREAM_TYPE_H264,
                    0xE0 | ((PID_VIDEO >> 8) as u8),
                    (PID_VIDEO & 0xFF) as u8,
                    0xF0,
                    0x00,
                ]);
            }
            VideoCodec::H265 => {
                es_info.extend_from_slice(&[
                    STREAM_TYPE_H265,
                    0xE0 | ((PID_VIDEO >> 8) as u8),
                    (PID_VIDEO & 0xFF) as u8,
                    0xF0,
                    0x00,
                ]);
            }
            VideoCodec::Av1 => {
                // Registration descriptor 'AV01' (6 bytes)
                let desc = [0x05, 0x04, b'A', b'V', b'0', b'1'];
                es_info.extend_from_slice(&[
                    STREAM_TYPE_PRIVATE_DATA,
                    0xE0 | ((PID_VIDEO >> 8) as u8),
                    (PID_VIDEO & 0xFF) as u8,
                    0xF0,
                    desc.len() as u8,
                ]);
                es_info.extend_from_slice(&desc);
            }
        }

        // Audio elementary stream entry
        match self.audio_codec {
            AudioCodec::Opus => {
                // Registration descriptor 'Opus' + extension descriptor (tag 0x7F, ext 0x80)
                let desc = [
                    0x05,
                    0x04,
                    b'O',
                    b'p',
                    b'u',
                    b's',
                    0x7F,
                    0x02,
                    0x80,
                    self.audio_channels,
                ];
                es_info.extend_from_slice(&[
                    STREAM_TYPE_PRIVATE_DATA,
                    0xE0 | ((PID_AUDIO >> 8) as u8),
                    (PID_AUDIO & 0xFF) as u8,
                    0xF0,
                    desc.len() as u8,
                ]);
                es_info.extend_from_slice(&desc);
            }
            AudioCodec::Pcm48k => {
                // Registration descriptor 'LPCM'
                let desc = [0x05, 0x04, b'L', b'P', b'C', b'M'];
                es_info.extend_from_slice(&[
                    STREAM_TYPE_PRIVATE_DATA,
                    0xE0 | ((PID_AUDIO >> 8) as u8),
                    (PID_AUDIO & 0xFF) as u8,
                    0xF0,
                    desc.len() as u8,
                ]);
                es_info.extend_from_slice(&desc);
            }
        }

        let section_len = 9 + es_info.len() + 4;
        let mut section = Vec::with_capacity(3 + section_len);
        section.push(0x02); // table_id = PMT
        section.push(0xB0 | ((section_len >> 8) as u8 & 0x0F));
        section.push((section_len & 0xFF) as u8);
        section.extend_from_slice(&[0x00, 0x01]); // program_number = 1
        section.push(0xC1); // version=0, current_next=1
        section.push(0x00); // section_number
        section.push(0x00); // last_section_number
        section.push(0xE0 | ((PID_VIDEO >> 8) as u8)); // PCR_PID
        section.push((PID_VIDEO & 0xFF) as u8);
        section.extend_from_slice(&[0xF0, 0x00]); // program_info_length = 0
        section.extend_from_slice(&es_info);

        let crc = mpeg2_crc32(&section);
        section.extend_from_slice(&crc.to_be_bytes());
        build_psi_packet(PID_PMT, &mut self.cc_pmt, &section)
    }
}

/// ISO/IEC 13818-1 MPEG-TS demuxer with sync-byte recovery and CRC-32 validation.
#[derive(Debug)]
pub struct MpegTsDemuxer {
    buffer: Vec<u8>,
    pmt_pid: Option<u16>,
    video_pid: Option<u16>,
    audio_pid: Option<u16>,
    video_codec: VideoCodec,
    audio_codec: AudioCodec,
    audio_channels: u8,
    video_pes: Vec<u8>,
    audio_pes: Vec<u8>,
}

impl Default for MpegTsDemuxer {
    fn default() -> Self {
        Self::new()
    }
}

impl MpegTsDemuxer {
    pub fn new() -> Self {
        Self {
            buffer: Vec::new(),
            pmt_pid: None,
            video_pid: None,
            audio_pid: None,
            video_codec: VideoCodec::H264,
            audio_codec: AudioCodec::Opus,
            audio_channels: 1,
            video_pes: Vec::new(),
            audio_pes: Vec::new(),
        }
    }

    /// Feeds raw bytes (may contain leading garbage or partial TS packets) and returns
    /// all completed audio/video frames.
    pub fn push_bytes(&mut self, data: &[u8]) -> Result<Vec<DemuxedPacket>, MediaError> {
        self.buffer.extend_from_slice(data);
        let mut out = Vec::new();

        while self.buffer.len() >= TS_PACKET_SIZE {
            // Sync on 0x47 byte boundary.
            if self.buffer[0] != TS_SYNC_BYTE {
                if let Some(pos) = self.buffer.iter().position(|&b| b == TS_SYNC_BYTE) {
                    self.buffer.drain(..pos);
                    continue;
                } else {
                    self.buffer.clear();
                    break;
                }
            }

            let mut pkt = [0u8; TS_PACKET_SIZE];
            pkt.copy_from_slice(&self.buffer[..TS_PACKET_SIZE]);
            self.buffer.drain(..TS_PACKET_SIZE);

            self.handle_packet(&pkt, &mut out)?;
        }

        Ok(out)
    }

    /// Flushes any remaining in-flight PES buffers at end-of-stream.
    pub fn flush(&mut self) -> Vec<DemuxedPacket> {
        let mut out = Vec::new();
        if let Some(v) = self.finish_video_pes() {
            out.push(DemuxedPacket::Video(v));
        }
        if let Some(a) = self.finish_audio_pes() {
            out.push(DemuxedPacket::Audio(a));
        }
        out
    }

    fn handle_packet(
        &mut self,
        pkt: &[u8; TS_PACKET_SIZE],
        out: &mut Vec<DemuxedPacket>,
    ) -> Result<(), MediaError> {
        let pusi = (pkt[1] & 0x40) != 0;
        let pid = ((u16::from(pkt[1]) & 0x1F) << 8) | u16::from(pkt[2]);
        let afc = (pkt[3] >> 4) & 0x03;

        let mut offset = 4;
        if afc == 0x02 {
            return Ok(()); // Adaptation field only, no payload.
        }
        if afc == 0x03 {
            let af_len = pkt[4] as usize;
            offset = 5 + af_len;
            if offset >= TS_PACKET_SIZE {
                return Ok(());
            }
        }
        let payload = &pkt[offset..];

        if pid == PID_PAT {
            self.parse_pat(payload, pusi)?;
        } else if Some(pid) == self.pmt_pid {
            self.parse_pmt(payload, pusi)?;
        } else if Some(pid) == self.video_pid {
            if pusi && !self.video_pes.is_empty() {
                if let Some(frame) = self.finish_video_pes() {
                    out.push(DemuxedPacket::Video(frame));
                }
            }
            if pusi || !self.video_pes.is_empty() {
                self.video_pes.extend_from_slice(payload);
                if is_bounded_pes_complete(&self.video_pes) {
                    if let Some(frame) = self.finish_video_pes() {
                        out.push(DemuxedPacket::Video(frame));
                    }
                }
            }
        } else if Some(pid) == self.audio_pid {
            if pusi && !self.audio_pes.is_empty() {
                if let Some(frame) = self.finish_audio_pes() {
                    out.push(DemuxedPacket::Audio(frame));
                }
            }
            if pusi || !self.audio_pes.is_empty() {
                self.audio_pes.extend_from_slice(payload);
                if is_bounded_pes_complete(&self.audio_pes) {
                    if let Some(frame) = self.finish_audio_pes() {
                        out.push(DemuxedPacket::Audio(frame));
                    }
                }
            }
        }

        Ok(())
    }

    fn parse_pat(&mut self, payload: &[u8], pusi: bool) -> Result<(), MediaError> {
        let sec = psi_section_slice(payload, pusi)?;
        if sec.len() < 12 || sec[0] != 0x00 {
            return Ok(());
        }
        let sec_len = (((sec[1] & 0x0F) as usize) << 8) | (sec[2] as usize);
        let full_len = 3 + sec_len;
        if full_len > sec.len() || full_len < 12 {
            return Err(MediaError::MpegTsError("truncated PAT section".into()));
        }
        if mpeg2_crc32(&sec[..full_len]) != 0 {
            return Err(MediaError::MpegTsError("PAT CRC-32 mismatch".into()));
        }
        let entries = &sec[8..full_len - 4];
        for chunk in entries.as_chunks::<4>().0 {
            let program_num = u16::from_be_bytes([chunk[0], chunk[1]]);
            let pid = ((u16::from(chunk[2]) & 0x1F) << 8) | u16::from(chunk[3]);
            if program_num != 0 {
                self.pmt_pid = Some(pid);
                break;
            }
        }
        Ok(())
    }

    fn parse_pmt(&mut self, payload: &[u8], pusi: bool) -> Result<(), MediaError> {
        let sec = psi_section_slice(payload, pusi)?;
        if sec.len() < 16 || sec[0] != 0x02 {
            return Ok(());
        }
        let sec_len = (((sec[1] & 0x0F) as usize) << 8) | (sec[2] as usize);
        let full_len = 3 + sec_len;
        if full_len > sec.len() || full_len < 16 {
            return Err(MediaError::MpegTsError("truncated PMT section".into()));
        }
        if mpeg2_crc32(&sec[..full_len]) != 0 {
            return Err(MediaError::MpegTsError("PMT CRC-32 mismatch".into()));
        }
        let prog_info_len = (((sec[10] & 0x0F) as usize) << 8) | (sec[11] as usize);
        let mut idx = 12 + prog_info_len;
        let end = full_len - 4;
        while idx + 5 <= end {
            let stream_type = sec[idx];
            let es_pid = ((u16::from(sec[idx + 1]) & 0x1F) << 8) | u16::from(sec[idx + 2]);
            let es_info_len = (((sec[idx + 3] & 0x0F) as usize) << 8) | (sec[idx + 4] as usize);
            idx += 5;
            if idx + es_info_len > end {
                break;
            }
            let desc = &sec[idx..idx + es_info_len];
            idx += es_info_len;

            match stream_type {
                STREAM_TYPE_H264 => {
                    self.video_pid = Some(es_pid);
                    self.video_codec = VideoCodec::H264;
                }
                STREAM_TYPE_H265 => {
                    self.video_pid = Some(es_pid);
                    self.video_codec = VideoCodec::H265;
                }
                STREAM_TYPE_PRIVATE_DATA => {
                    if desc.windows(4).any(|w| w == b"AV01") {
                        self.video_pid = Some(es_pid);
                        self.video_codec = VideoCodec::Av1;
                    } else if desc.windows(4).any(|w| w == b"Opus") {
                        self.audio_pid = Some(es_pid);
                        self.audio_codec = AudioCodec::Opus;
                        // Check extension descriptor 0x7F 0x02 0x80 <channels>
                        if let Some(pos) = desc.windows(3).position(|w| w == [0x7F, 0x02, 0x80]) {
                            if pos + 3 < desc.len() {
                                self.audio_channels = desc[pos + 3].max(1);
                            }
                        }
                    } else if desc.windows(4).any(|w| w == b"LPCM") {
                        self.audio_pid = Some(es_pid);
                        self.audio_codec = AudioCodec::Pcm48k;
                    }
                }
                _ => {}
            }
        }
        Ok(())
    }

    fn finish_video_pes(&mut self) -> Option<EncodedVideoFrame> {
        let raw = std::mem::take(&mut self.video_pes);
        let (pts_90k, payload) = parse_pes_packet(&raw)?;
        let is_keyframe = match self.video_codec {
            VideoCodec::H264 => crate::rtp::is_h264_keyframe(payload),
            VideoCodec::H265 => crate::rtp::is_h265_keyframe(payload),
            VideoCodec::Av1 => false,
        };
        Some(EncodedVideoFrame {
            codec: self.video_codec,
            is_keyframe,
            pts_us: khz90_to_us(pts_90k),
            width: 0,
            height: 0,
            data: payload.to_vec(),
        })
    }

    fn finish_audio_pes(&mut self) -> Option<EncodedAudioFrame> {
        let raw = std::mem::take(&mut self.audio_pes);
        let (pts_90k, payload) = parse_pes_packet(&raw)?;
        let data = match self.audio_codec {
            AudioCodec::Opus => unwrap_opus_au(payload).unwrap_or(payload).to_vec(),
            AudioCodec::Pcm48k => payload.to_vec(),
        };
        Some(EncodedAudioFrame {
            codec: self.audio_codec,
            sample_rate: 48_000,
            channels: self.audio_channels,
            pts_us: khz90_to_us(pts_90k),
            data,
        })
    }
}

fn psi_section_slice(payload: &[u8], pusi: bool) -> Result<&[u8], MediaError> {
    if !pusi {
        return Ok(payload);
    }
    if payload.is_empty() {
        return Err(MediaError::MpegTsError("empty PSI payload".into()));
    }
    let pointer = payload[0] as usize;
    if 1 + pointer >= payload.len() {
        return Err(MediaError::MpegTsError("invalid PSI pointer field".into()));
    }
    Ok(&payload[1 + pointer..])
}

fn build_psi_packet(pid: u16, cc: &mut u8, section: &[u8]) -> [u8; TS_PACKET_SIZE] {
    let mut pkt = [0xFFu8; TS_PACKET_SIZE];
    pkt[0] = TS_SYNC_BYTE;
    pkt[1] = 0x40 | ((pid >> 8) as u8 & 0x1F); // PUSI = 1
    pkt[2] = (pid & 0xFF) as u8;
    pkt[3] = 0x10 | (*cc & 0x0F); // payload only
    *cc = (*cc + 1) & 0x0F;
    pkt[4] = 0x00; // pointer_field = 0
    let copy_len = section.len().min(TS_PACKET_SIZE - 5);
    pkt[5..5 + copy_len].copy_from_slice(&section[..copy_len]);
    pkt
}

fn build_pes_packet(stream_id: u8, pts_90k: u64, payload: &[u8]) -> Vec<u8> {
    let pes_header_data_len = 5usize; // PTS only
    let pes_packet_len = if payload.len() + 3 + pes_header_data_len <= u16::MAX as usize {
        (payload.len() + 3 + pes_header_data_len) as u16
    } else {
        0 // Unbounded video PES packet allowed by ISO 13818-1
    };

    let mut out = Vec::with_capacity(14 + payload.len());
    out.extend_from_slice(&[0x00, 0x00, 0x01, stream_id]);
    out.extend_from_slice(&pes_packet_len.to_be_bytes());
    out.push(0x80); // marker bits '10'
    out.push(0x80); // PTS_DTS_flags = '10' (PTS present)
    out.push(pes_header_data_len as u8);
    out.extend_from_slice(&encode_pts(pts_90k));
    out.extend_from_slice(payload);
    out
}

fn is_bounded_pes_complete(pes: &[u8]) -> bool {
    if pes.len() < 6 || pes[0] != 0 || pes[1] != 0 || pes[2] != 1 {
        return false;
    }
    let pes_len = u16::from_be_bytes([pes[4], pes[5]]) as usize;
    pes_len > 0 && pes.len() >= 6 + pes_len
}

fn parse_pes_packet(data: &[u8]) -> Option<(u64, &[u8])> {
    if data.len() < 9 || data[0] != 0 || data[1] != 0 || data[2] != 1 {
        return None;
    }
    let flags = data[7];
    let hdr_len = data[8] as usize;
    let payload_start = 9 + hdr_len;
    if data.len() < payload_start {
        return None;
    }
    let pts = if (flags & 0x80) != 0 && hdr_len >= 5 {
        decode_pts(&data[9..14])
    } else {
        0
    };
    let pes_len = u16::from_be_bytes([data[4], data[5]]) as usize;
    let payload_end = if pes_len > 0 {
        (6 + pes_len).min(data.len())
    } else {
        data.len()
    };
    Some((pts, &data[payload_start..payload_end]))
}

fn packetize_pes(
    pid: u16,
    cc: &mut u8,
    pes: &[u8],
    pcr_base: Option<u64>,
    random_access: bool,
) -> Vec<u8> {
    let mut out = Vec::with_capacity(pes.len().div_ceil(184) * TS_PACKET_SIZE + TS_PACKET_SIZE);
    let mut offset = 0;
    let mut first = true;

    while offset < pes.len() {
        let mut pkt = [0xFFu8; TS_PACKET_SIZE];
        pkt[0] = TS_SYNC_BYTE;
        pkt[1] = (if first { 0x40 } else { 0x00 }) | ((pid >> 8) as u8 & 0x1F);
        pkt[2] = (pid & 0xFF) as u8;

        let remaining = pes.len() - offset;
        let want_pcr = first && pcr_base.is_some();
        let af_overhead = if want_pcr { 8 } else { 0 }; // len(1) + flags(1) + PCR(6)
        let max_payload = TS_PACKET_SIZE - 4 - af_overhead;

        if want_pcr || remaining < max_payload {
            let payload_len = remaining.min(max_payload);
            let af_total = TS_PACKET_SIZE - 4 - payload_len;
            pkt[3] = 0x30 | (*cc & 0x0F); // adaptation + payload
            pkt[4] = (af_total - 1) as u8;
            if af_total >= 2 {
                let mut flags = 0u8;
                if first && random_access {
                    flags |= 0x40;
                }
                if want_pcr {
                    flags |= 0x10;
                }
                pkt[5] = flags;
                if let Some(base) = pcr_base.filter(|_| want_pcr) {
                    let b = encode_pcr(base);
                    pkt[6..12].copy_from_slice(&b);
                }
            }
            let payload_start = 4 + af_total;
            pkt[payload_start..payload_start + payload_len]
                .copy_from_slice(&pes[offset..offset + payload_len]);
            offset += payload_len;
        } else {
            pkt[3] = 0x10 | (*cc & 0x0F); // payload only
            pkt[4..TS_PACKET_SIZE].copy_from_slice(&pes[offset..offset + 184]);
            offset += 184;
        }

        *cc = (*cc + 1) & 0x0F;
        first = false;
        out.extend_from_slice(&pkt);
    }

    out
}

fn wrap_opus_au(opus_pkt: &[u8]) -> Vec<u8> {
    let mut out = Vec::with_capacity(2 + opus_pkt.len().div_ceil(255) + 1 + opus_pkt.len());
    // Standard MPEG-TS Opus Access Unit header (11-bit sync 0x7FE0).
    out.push(0x7F);
    out.push(0xE0);
    let mut rem = opus_pkt.len();
    while rem >= 255 {
        out.push(0xFF);
        rem -= 255;
    }
    out.push(rem as u8);
    out.extend_from_slice(opus_pkt);
    out
}

fn unwrap_opus_au(data: &[u8]) -> Option<&[u8]> {
    if data.len() < 3 || data[0] != 0x7F || (data[1] & 0xE0) != 0xE0 {
        return None;
    }
    let mut idx = 2;
    let mut len = 0usize;
    while idx < data.len() {
        let b = data[idx];
        idx += 1;
        len += b as usize;
        if b < 255 {
            break;
        }
    }
    if idx + len <= data.len() {
        Some(&data[idx..idx + len])
    } else {
        None
    }
}

fn encode_pts(pts: u64) -> [u8; 5] {
    let p = pts & 0x1_FFFF_FFFF; // 33 bits
    [
        0x21 | (((p >> 30) as u8 & 0x07) << 1),
        (p >> 22) as u8,
        0x01 | (((p >> 15) as u8 & 0x7F) << 1),
        (p >> 7) as u8,
        0x01 | (((p as u8) & 0x7F) << 1),
    ]
}

fn decode_pts(b: &[u8]) -> u64 {
    ((u64::from(b[0] >> 1) & 0x07) << 30)
        | (u64::from(b[1]) << 22)
        | ((u64::from(b[2] >> 1) & 0x7F) << 15)
        | (u64::from(b[3]) << 7)
        | (u64::from(b[4] >> 1) & 0x7F)
}

fn encode_pcr(base: u64) -> [u8; 6] {
    let b = base & 0x1_FFFF_FFFF;
    [
        (b >> 25) as u8,
        (b >> 17) as u8,
        (b >> 9) as u8,
        (b >> 1) as u8,
        ((b as u8 & 0x01) << 7) | 0x7E,
        0x00,
    ]
}

fn us_to_90khz(pts_us: i64) -> u64 {
    ((pts_us.max(0) as u128) * 90 / 1000) as u64
}

fn khz90_to_us(pts_90k: u64) -> i64 {
    ((pts_90k as u128) * 1000 / 90) as i64
}
