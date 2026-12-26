use koestream_media::{EncodedVideoFrame, VideoCodec};

/// 4-byte magic marker embedded inside synthetic H.264 Annex-B slices.
pub const STAMP_MAGIC: &[u8; 4] = b"KSTB";
/// Fixed ASCII stamp length: `KSTB` (4) + `frame_id` (8 hex) + `send_ns` (16 hex) + `payload_len` (8 hex).
pub const STAMP_LEN: usize = 36;

/// Decoded timestamp metadata recovered from a synthetic H.264 frame.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct ParsedFrameStamp {
    pub frame_id: u32,
    pub send_ns: u64,
    pub expected_len: usize,
}

/// Builds a synthetic H.264 Annex-B access unit containing a monotonic timestamp stamp.
///
/// All padding bytes stay in `0x20..=0x8F` (strictly non-zero) so Annex-B start-code
/// emulation (`0x00 0x00 0x01`) cannot occur inside the payload.
pub fn build_stamped_frame(
    frame_id: u32,
    send_ns: u64,
    is_keyframe: bool,
    target_bytes: usize,
    pts_us: i64,
) -> EncodedVideoFrame {
    let min_bytes = if is_keyframe {
        24 + STAMP_LEN
    } else {
        8 + STAMP_LEN
    };
    let total_len = target_bytes.max(min_bytes);
    let mut data = Vec::with_capacity(total_len);

    if is_keyframe {
        // Minimal Annex-B SPS + PPS + IDR header
        data.extend_from_slice(&[0x00, 0x00, 0x00, 0x01, 0x67, 0x42, 0xE0, 0x1E, 0xAA, 0xBB]);
        data.extend_from_slice(&[0x00, 0x00, 0x00, 0x01, 0x68, 0xCE, 0x3C, 0x80]);
        data.extend_from_slice(&[0x00, 0x00, 0x00, 0x01, 0x65]);
    } else {
        // Non-IDR P-slice header
        data.extend_from_slice(&[0x00, 0x00, 0x00, 0x01, 0x41]);
    }

    let stamp = format!("KSTB{frame_id:08X}{send_ns:016X}{total_len:08X}");
    data.extend_from_slice(stamp.as_bytes());

    let pad_len = total_len.saturating_sub(data.len());
    data.extend((0..pad_len).map(|i| (0x20 + (i % 0x70)) as u8));

    EncodedVideoFrame {
        codec: VideoCodec::H264,
        is_keyframe,
        pts_us,
        width: 1280,
        height: 720,
        data,
    }
}

/// Locates and validates the embedded `KSTB` timestamp stamp inside a received H.264 frame.
pub fn parse_stamped_frame(data: &[u8]) -> Option<ParsedFrameStamp> {
    let pos = data
        .windows(STAMP_MAGIC.len())
        .position(|w| w == STAMP_MAGIC)?;
    let slice = data.get(pos..pos + STAMP_LEN)?;
    let ascii = std::str::from_utf8(slice).ok()?;

    let frame_id = u32::from_str_radix(&ascii[4..12], 16).ok()?;
    let send_ns = u64::from_str_radix(&ascii[12..28], 16).ok()?;
    let expected_len = usize::from_str_radix(&ascii[28..36], 16).ok()?;
    if data.len() < expected_len {
        return None;
    }

    Some(ParsedFrameStamp {
        frame_id,
        send_ns,
        expected_len,
    })
}
