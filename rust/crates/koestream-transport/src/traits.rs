use async_trait::async_trait;
use koestream_media::{EncodedAudioFrame, EncodedVideoFrame};
use tokio::sync::mpsc;

use crate::error::TransportError;
use crate::types::{ReceivedMedia, StreamSessionInfo, TransportStats};

/// Shared interface implemented by WebRTC, RTSP 1.0/2.0, and SRT transports.
#[async_trait]
pub trait MediaTransport: Send + Sync {
    /// Starts the pull-server listener and returns the active wire URI.
    async fn start_server(&mut self) -> Result<String, TransportError>;

    /// Connects as a client/caller to a remote server URI.
    async fn connect_client(
        &mut self,
        target_uri: &str,
        session: Option<StreamSessionInfo>,
    ) -> Result<(), TransportError>;

    /// Sends an encoded video access unit (Annex-B NALUs or AV1 OBUs) to connected clients.
    async fn send_video_nalu(&mut self, frame: &EncodedVideoFrame) -> Result<(), TransportError>;

    /// Sends an encoded audio packet (Opus or uncompressed PCM 48 kHz) to connected clients.
    async fn send_audio_frame(&mut self, frame: &EncodedAudioFrame) -> Result<(), TransportError>;

    /// Returns the currently active URI (reflecting ephemeral ports if bound with port `0`).
    fn active_uri(&self) -> String;

    /// Returns a snapshot of live transport telemetry.
    fn stats(&self) -> TransportStats;

    /// Takes ownership of the bounded receiver for decoded wire media frames (client mode).
    fn take_media_receiver(&mut self) -> Option<mpsc::Receiver<ReceivedMedia>>;

    /// Gracefully stops listeners, background tasks, and active peer sessions.
    async fn shutdown(&mut self) -> Result<(), TransportError>;
}
