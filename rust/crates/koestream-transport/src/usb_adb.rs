use std::path::{Path, PathBuf};

use serde::{Deserialize, Serialize};
use tokio::process::Command;

use crate::error::TransportError;

/// Information about a physical USB-connected Android device discovered via `adb`.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct AdbDeviceInfo {
    pub serial: String,
    pub model: String,
    pub product: String,
    pub state: String,
    pub is_authorized: bool,
}

impl AdbDeviceInfo {
    /// Human-friendly display name matching the desktop USB card.
    pub fn friendly_name(&self) -> String {
        let clean = self.model.replace('_', " ").trim().to_string();
        if !clean.is_empty() {
            clean
        } else {
            format!("Android USB ({})", self.serial)
        }
    }
}

/// Parses stdout from `adb devices -l`, filtering out network ADB (`ip:port`) endpoints.
pub fn parse_adb_devices_output(stdout: &str) -> Vec<AdbDeviceInfo> {
    let mut devices = Vec::new();
    for raw in stdout.lines().skip(1) {
        let line = raw.trim();
        if line.is_empty() || line.starts_with('*') {
            continue;
        }
        let mut parts = line.split_whitespace();
        let Some(serial) = parts.next() else {
            continue;
        };
        let Some(state) = parts.next() else {
            continue;
        };
        // Skip wireless/network ADB endpoints (e.g. 192.168.1.50:5555).
        if serial.contains(':') {
            continue;
        }

        let mut model = String::new();
        let mut product = String::new();
        for token in parts {
            if let Some(m) = token.strip_prefix("model:") {
                model = m.to_string();
            } else if let Some(p) = token.strip_prefix("product:") {
                product = p.to_string();
            }
        }

        devices.push(AdbDeviceInfo {
            serial: serial.to_string(),
            model: if model.is_empty() {
                "Android USB".to_string()
            } else {
                model
            },
            product,
            state: state.to_string(),
            is_authorized: state == "device",
        });
    }
    devices
}

/// USB Cable ADB Tunnel Manager (Desktop side).
///
/// Establishes zero-jitter TCP port forwarding (`adb forward` for control & RTSP
/// interleaved ports, plus `adb reverse` for bidirectional mobile->PC file/clipboard transfer).
#[derive(Debug, Clone)]
pub struct UsbAdbManager {
    adb_executable: PathBuf,
}

impl UsbAdbManager {
    pub fn new(workspace_root: Option<&Path>) -> Self {
        let adb_executable = resolve_adb_executable(workspace_root);
        Self { adb_executable }
    }

    pub fn adb_executable(&self) -> &Path {
        &self.adb_executable
    }

    /// Lists connected physical USB Android devices via `adb devices -l`.
    pub async fn list_devices(&self) -> Result<Vec<AdbDeviceInfo>, TransportError> {
        let mut cmd = Command::new(&self.adb_executable);
        cmd.args(["devices", "-l"]);
        apply_windows_env(&mut cmd);
        let output = cmd
            .output()
            .await
            .map_err(|e| TransportError::Adb(format!("failed to invoke adb: {e}")))?;
        if !output.status.success() {
            let stderr = String::from_utf8_lossy(&output.stderr);
            return Err(TransportError::Adb(format!(
                "adb devices -l failed: {stderr}"
            )));
        }
        let stdout = String::from_utf8_lossy(&output.stdout);
        Ok(parse_adb_devices_output(&stdout))
    }

    /// Enables TCP tunnels for control (`control_port`), RTSP interleaved (`rtsp_port`),
    /// and best-effort reverse signaling (`reverse_signaling_port`).
    pub async fn enable_tunnel(
        &self,
        serial: Option<&str>,
        control_port: u16,
        rtsp_port: u16,
        reverse_signaling_port: u16,
    ) -> Result<(), TransportError> {
        let base_args = target_args(serial);

        // Forward control port (TLS 1.3 PQC).
        let mut args = base_args.clone();
        args.extend([
            "forward".to_string(),
            format!("tcp:{control_port}"),
            format!("tcp:{control_port}"),
        ]);
        self.run_adb(&args).await?;

        // Forward RTSP TCP interleaved port.
        let mut rtsp_args = base_args.clone();
        rtsp_args.extend([
            "forward".to_string(),
            format!("tcp:{rtsp_port}"),
            format!("tcp:{rtsp_port}"),
        ]);
        self.run_adb(&rtsp_args).await?;

        // Best-effort reverse tunnel for mobile->PC file & clipboard transfer.
        let mut rev_args = base_args;
        rev_args.extend([
            "reverse".to_string(),
            format!("tcp:{reverse_signaling_port}"),
            format!("tcp:{reverse_signaling_port}"),
        ]);
        let _ = self.run_adb(&rev_args).await;

        Ok(())
    }

    /// Removes previously configured `adb forward` tunnels.
    pub async fn remove_tunnels(
        &self,
        serial: Option<&str>,
        control_port: u16,
        rtsp_port: u16,
    ) -> Result<(), TransportError> {
        let base_args = target_args(serial);
        for port in [control_port, rtsp_port] {
            let mut args = base_args.clone();
            args.extend([
                "forward".to_string(),
                "--remove".to_string(),
                format!("tcp:{port}"),
            ]);
            let _ = self.run_adb(&args).await;
        }
        Ok(())
    }

    async fn run_adb(&self, args: &[String]) -> Result<String, TransportError> {
        let mut cmd = Command::new(&self.adb_executable);
        cmd.args(args);
        apply_windows_env(&mut cmd);
        let output = cmd
            .output()
            .await
            .map_err(|e| TransportError::Adb(format!("failed to invoke adb: {e}")))?;
        if !output.status.success() {
            let stderr = String::from_utf8_lossy(&output.stderr).trim().to_string();
            let stdout = String::from_utf8_lossy(&output.stdout).trim().to_string();
            return Err(TransportError::Adb(format!(
                "adb {} failed: {stderr} {stdout}",
                args.join(" ")
            )));
        }
        Ok(String::from_utf8_lossy(&output.stdout).to_string())
    }
}

fn target_args(serial: Option<&str>) -> Vec<String> {
    if let Some(s) = serial.filter(|s| !s.trim().is_empty()) {
        vec!["-s".to_string(), s.trim().to_string()]
    } else {
        vec!["-d".to_string()]
    }
}

fn resolve_adb_executable(workspace_root: Option<&Path>) -> PathBuf {
    #[cfg(target_os = "windows")]
    {
        let mut candidates = Vec::new();
        if let Some(root) = workspace_root {
            candidates.push(root.join("tools").join("adb").join("adb.exe"));
        }
        candidates.push(PathBuf::from("tools").join("adb").join("adb.exe"));
        if let Ok(exe) = std::env::current_exe() {
            if let Some(dir) = exe.parent() {
                candidates.push(dir.join("tools").join("adb").join("adb.exe"));
                candidates.push(dir.join("adb.exe"));
            }
        }
        for var in ["ANDROID_HOME", "ANDROID_SDK_ROOT"] {
            if let Ok(val) = std::env::var(var) {
                if !val.trim().is_empty() {
                    candidates.push(PathBuf::from(val).join("platform-tools").join("adb.exe"));
                }
            }
        }
        if let Ok(local) = std::env::var("LOCALAPPDATA") {
            candidates.push(
                PathBuf::from(local)
                    .join("Android")
                    .join("Sdk")
                    .join("platform-tools")
                    .join("adb.exe"),
            );
        }
        if let Ok(profile) = std::env::var("USERPROFILE") {
            candidates.push(
                PathBuf::from(profile)
                    .join("AppData")
                    .join("Local")
                    .join("Android")
                    .join("Sdk")
                    .join("platform-tools")
                    .join("adb.exe"),
            );
        }
        candidates.push(PathBuf::from(r"C:\Android\Sdk\platform-tools\adb.exe"));
        candidates.push(PathBuf::from(r"C:\platform-tools\adb.exe"));
        for c in candidates {
            if c.is_file() {
                return c;
            }
        }
        PathBuf::from("adb.exe")
    }
    #[cfg(not(target_os = "windows"))]
    {
        let mut candidates = Vec::new();
        if let Some(root) = workspace_root {
            candidates.push(root.join("tools").join("adb").join("adb"));
        }
        candidates.push(PathBuf::from("tools").join("adb").join("adb"));
        if let Ok(exe) = std::env::current_exe() {
            if let Some(dir) = exe.parent() {
                candidates.push(dir.join("tools").join("adb").join("adb"));
                candidates.push(dir.join("adb"));
            }
        }
        for var in ["ANDROID_HOME", "ANDROID_SDK_ROOT"] {
            if let Ok(val) = std::env::var(var) {
                if !val.trim().is_empty() {
                    candidates.push(PathBuf::from(val).join("platform-tools").join("adb"));
                }
            }
        }
        if let Ok(home) = std::env::var("HOME") {
            candidates.push(
                PathBuf::from(&home)
                    .join("Android")
                    .join("Sdk")
                    .join("platform-tools")
                    .join("adb"),
            );
            candidates.push(
                PathBuf::from(home)
                    .join("Library")
                    .join("Android")
                    .join("sdk")
                    .join("platform-tools")
                    .join("adb"),
            );
        }
        for c in candidates {
            if c.is_file() {
                return c;
            }
        }
        PathBuf::from("adb")
    }
}

fn apply_windows_env(_cmd: &mut Command) {
    #[cfg(target_os = "windows")]
    {
        const CREATE_NO_WINDOW: u32 = 0x0800_0000;
        _cmd.creation_flags(CREATE_NO_WINDOW);
        if let Ok(profile) = std::env::var("USERPROFILE") {
            _cmd.env("ANDROID_USER_HOME", profile);
        }
    }
}
