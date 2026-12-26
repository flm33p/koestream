#![deny(unsafe_code)]

use crate::frb_generated::StreamSink;
use crate::models::{
    FfiAdbDevice, FfiClipboardNotice, FfiDiscoveredDevice, FfiNodeIdentityInfo, FfiPreviewFrame,
    FfiQrPairingData, FfiStreamConfig, FfiStreamTelemetry, FfiTransferProgress, FfiTrustedPeer,
    FfiVirtualDriverStatus,
};
use crate::runtime::runtime;

/// Initializes the local PQC node identity (`X25519 + ML-KEM-768`).
pub fn init_node(peer_id: String, display_name: String) -> Result<FfiNodeIdentityInfo, String> {
    runtime().init_node(peer_id, display_name)
}

/// Returns non-loopback IPv4 LAN addresses.
pub fn get_local_ips() -> Vec<String> {
    runtime().local_ips()
}

/// Computes the exact active wire URI for the given config and optional IP override.
pub fn compute_active_uri(config: FfiStreamConfig, advertised_ip: Option<String>) -> String {
    runtime().compute_active_uri(&config, advertised_ip.as_deref())
}

/// Generates a compact QR pairing payload embedding X25519 pub + ML-KEM-768 commitment.
pub fn generate_qr_pairing(signaling_port: u16) -> Result<FfiQrPairingData, String> {
    runtime().generate_qr_pairing(signaling_port)
}

/// Parses a `koestream://pair?data=...` QR URI.
pub fn parse_qr_pairing_uri(raw_uri: String) -> Result<FfiQrPairingData, String> {
    runtime().parse_qr_pairing_uri(&raw_uri)
}

/// Authorizes a 6-digit manual OTP pairing PIN.
pub fn authorize_pairing_otp(otp: String) -> Result<(), String> {
    runtime().authorize_pairing_otp(&otp)
}

/// Lists all mutually paired trusted peers.
pub fn list_trusted_peers() -> Vec<FfiTrustedPeer> {
    runtime().list_trusted_peers()
}

/// Revokes a trusted peer by ID.
pub fn revoke_trusted_peer(peer_id: String) -> bool {
    runtime().revoke_trusted_peer(&peer_id)
}

/// Starts the Android pull-server (TLS 1.3 PQC control + selected media transport).
pub fn start_mobile_server(config: FfiStreamConfig) -> Result<String, String> {
    runtime().start_mobile_server(config)
}

/// Stops the mobile server cleanly.
pub fn stop_mobile_server() {
    runtime().stop_mobile_server();
}

/// Updates live server audio/video/transport configuration and returns the updated active URI.
pub fn update_server_config(config: FfiStreamConfig) -> Result<String, String> {
    runtime().update_server_config(config)
}

/// Pairs mutually with a desktop PC from a scanned QR URI.
pub fn pair_with_remote_pc(qr_uri: String) -> Result<FfiTrustedPeer, String> {
    runtime().pair_with_remote_pc(&qr_uri)
}

/// Starts triple-layer LAN discovery (mDNS + UDP beacon listener + stale sweeper).
pub fn start_discovery(beacon_port: u16) -> Result<(), String> {
    runtime().start_discovery(beacon_port)
}

/// Stops LAN discovery listeners.
pub fn stop_discovery() {
    runtime().stop_discovery();
}

/// Triggers an active bounded async subnet scan.
pub fn scan_network(control_port: u16) -> Vec<FfiDiscoveredDevice> {
    runtime().scan_network(control_port)
}

/// Returns the current sorted snapshot of discovered devices.
pub fn list_discovered_devices() -> Vec<FfiDiscoveredDevice> {
    runtime().list_discovered_devices()
}

/// Lists connected physical USB Android devices via `adb devices -l`.
pub fn list_usb_adb_devices() -> Result<Vec<FfiAdbDevice>, String> {
    runtime().list_usb_adb_devices()
}

/// Enables zero-jitter USB ADB TCP port forwarding.
pub fn enable_usb_adb_tunnel(
    serial: Option<String>,
    control_port: u16,
    rtsp_port: u16,
    reverse_signaling_port: u16,
) -> Result<(), String> {
    runtime().enable_usb_adb_tunnel(serial, control_port, rtsp_port, reverse_signaling_port)
}

/// Connects desktop to a remote phone (LAN or USB tunnel).
pub fn connect_to_device(
    ip: String,
    control_port: u16,
    otp_token: Option<String>,
    is_usb: bool,
    require_pqc_over_usb: bool,
) -> Result<String, String> {
    runtime().connect_to_device(ip, control_port, otp_token, is_usb, require_pqc_over_usb)
}

/// Disconnects the active desktop streaming session.
pub fn disconnect_device() {
    runtime().disconnect_device();
}

/// Enables or disables throttled UI preview frames (enabled only while A/V Monitor tab is active).
pub fn set_preview_enabled(enabled: bool) {
    runtime().set_preview_enabled(enabled);
}

/// Configures preview rotation, horizontal mirror, and video freeze.
pub fn set_video_transforms(rotation_quarters: i32, mirror: bool, freeze: bool) {
    runtime().set_video_transforms(rotation_quarters, mirror, freeze);
}

/// Configures audio gain (0-200%), mute, and speaker monitor toggle.
pub fn set_audio_controls(gain_pct: u32, muted: bool, monitor_on_speakers: bool) {
    runtime().set_audio_controls(gain_pct, muted, monitor_on_speakers);
}

/// Probes host OS virtual camera & virtual audio devices.
pub fn get_virtual_driver_status() -> FfiVirtualDriverStatus {
    runtime().virtual_driver_status()
}

/// Restarts the host virtual camera driver.
pub fn restart_virtual_camera() -> Result<(), String> {
    runtime().restart_virtual_camera()
}

/// Streams files to the connected peer over always-on TLS 1.3 PQC E2EE.
pub fn send_files_to_peer(file_paths: Vec<String>) -> Result<u32, String> {
    runtime().send_files_to_peer(file_paths)
}

/// Sends encrypted clipboard text to the connected peer over TLS 1.3 PQC E2EE.
pub fn send_clipboard_to_peer(text: String) -> Result<(), String> {
    runtime().send_clipboard_to_peer(text)
}

/// Cooperatively cancels the active file transfer.
pub fn cancel_active_transfer() {
    runtime().cancel_active_transfer();
}

/// Subscribes to 4 Hz telemetry snapshots.
pub fn subscribe_telemetry(sink: StreamSink<FfiStreamTelemetry>) -> Result<(), String> {
    let mut rx = runtime().subscribe_telemetry();
    std::thread::spawn(move || {
        while let Ok(item) = rx.blocking_recv() {
            if sink.add(item).is_err() {
                break;
            }
        }
    });
    Ok(())
}

/// Subscribes to throttled RGBA preview frames (only emitted while `preview_enabled == true`).
pub fn subscribe_preview_frames(sink: StreamSink<FfiPreviewFrame>) -> Result<(), String> {
    let mut rx = runtime().subscribe_preview_frames();
    std::thread::spawn(move || {
        while let Ok(frame) = rx.blocking_recv() {
            if sink.add(frame).is_err() {
                break;
            }
        }
    });
    Ok(())
}

/// Subscribes to discovered LAN device list updates.
pub fn subscribe_discovered_devices(
    sink: StreamSink<Vec<FfiDiscoveredDevice>>,
) -> Result<(), String> {
    let mut rx = runtime().subscribe_discovered_devices();
    std::thread::spawn(move || {
        while let Ok(list) = rx.blocking_recv() {
            if sink.add(list).is_err() {
                break;
            }
        }
    });
    Ok(())
}

/// Subscribes to active E2EE file transfer progress.
pub fn subscribe_transfer_progress(
    sink: StreamSink<Option<FfiTransferProgress>>,
) -> Result<(), String> {
    let mut rx = runtime().subscribe_transfer_progress();
    std::thread::spawn(move || {
        while let Ok(progress) = rx.blocking_recv() {
            if sink.add(progress).is_err() {
                break;
            }
        }
    });
    Ok(())
}

/// Subscribes to incoming E2EE clipboard notices.
pub fn subscribe_clipboard_notices(sink: StreamSink<FfiClipboardNotice>) -> Result<(), String> {
    let mut rx = runtime().subscribe_clipboard_notices();
    std::thread::spawn(move || {
        while let Ok(notice) = rx.blocking_recv() {
            if sink.add(notice).is_err() {
                break;
            }
        }
    });
    Ok(())
}
