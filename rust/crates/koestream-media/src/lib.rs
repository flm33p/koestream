//! `koestream-media` — Real-time media framing, MIT Opus/PCM audio, SIMD color conversion,
//! throttled preview ring-buffer, and native OS media pipelines for KoeStream.

pub mod audio;
pub mod color;
pub mod error;
pub mod ingress;
pub mod mpegts;
pub mod platform;
pub mod preview;
pub mod rtp;
pub mod types;

pub use audio::{
    compute_vu_rms, le_bytes_to_pcm_i16, pcm_i16_to_le_bytes, AudioDecoder, AudioEncoder,
    OpusDecoderWrapper, OpusEncoderWrapper, MAX_OPUS_PACKET_BYTES,
};
pub use color::{
    downscale_rgba_nearest, nv12_to_rgba_scalar, nv12_to_rgba_simd, rgba_to_nv12_simd,
    rgba_to_yuyv_simd, transform_rgba,
};
pub use error::MediaError;
pub use ingress::{
    clear_media_ingress_sink, dispatch_audio_pcm, dispatch_video_nalu, set_media_ingress_sink,
    MediaIngressSink,
};
pub use mpegts::{
    mpeg2_crc32, DemuxedPacket, MpegTsDemuxer, MpegTsMuxer, PID_AUDIO, PID_PAT, PID_PMT, PID_VIDEO,
    TS_PACKET_SIZE, TS_SYNC_BYTE,
};
pub use platform::{
    AudioOutputDevice, AudioOutputSink, NullMediaSinks, VideoDecoderSink, VirtualCameraBackend,
    VirtualCameraSink,
};
pub use preview::PreviewRingBuffer;
pub use rtp::{
    is_h264_keyframe, is_h265_keyframe, split_annex_b_nalus, strip_annex_b_start_code,
    video_packetizer, AssembledVideoFrame, Av1Packetizer, H264Packetizer, H265Packetizer,
    OpusPacketizer, PcmRtpPacketizer, RtpPacket, RtpPacketizer, RtpVideoAssembler, RTP_HEADER_LEN,
};
pub use types::{
    AudioCodec, AudioConfig, AudioFrameDuration, DecodedVideoFrame, EncodedAudioFrame,
    EncodedVideoFrame, Rotation, VideoCodec,
};
