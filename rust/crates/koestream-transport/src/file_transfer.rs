use std::collections::HashMap;
use std::future::Future;
use std::path::{Component, Path, PathBuf};
use std::pin::Pin;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;
use std::time::{Duration, Instant};

use koestream_crypto::{
    decrypt_clipboard_text, decrypt_generic_payload, encrypt_clipboard_text,
    encrypt_generic_payload,
};
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use tokio::fs::{self, File};
use tokio::io::{AsyncReadExt, AsyncWriteExt};
use tokio::sync::{broadcast, watch, Mutex};

use crate::control::{
    ActiveSession, ControlClient, FileControlHandler, HttpRequest, HttpResponse,
    SESSION_TOKEN_HEADER,
};
use crate::error::TransportError;

/// Default streaming encryption chunk size (64 KB).
pub const DEFAULT_CHUNK_SIZE: usize = 64 * 1024;
/// Maximum idle lifetime for an incomplete incoming `.part` transfer before automatic cleanup.
const STALE_TRANSFER_TTL: Duration = Duration::from_secs(300);

/// Validates a `transfer_id` so it cannot escape the downloads directory.
pub fn sanitize_transfer_id(raw: &str) -> Result<String, TransportError> {
    let trimmed = raw.trim();
    if trimmed.is_empty() || trimmed.len() > 64 {
        return Err(TransportError::FileTransfer(
            "transfer_id must be 1..=64 ASCII characters".into(),
        ));
    }
    if !trimmed
        .chars()
        .all(|c| c.is_ascii_alphanumeric() || c == '-' || c == '_')
    {
        return Err(TransportError::FileTransfer(format!(
            "invalid transfer_id characters: {raw}"
        )));
    }
    Ok(trimmed.to_string())
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum TransferDirection {
    Sending,
    Receiving,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum TransferState {
    Idle,
    AwaitingConfirmation,
    InProgress,
    Completed,
    Cancelled,
    Error,
}

/// Live state of the currently active file/folder transfer batch.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ActiveTransferProgress {
    pub transfer_id: String,
    pub direction: TransferDirection,
    pub peer_name: String,
    pub current_file_name: String,
    pub relative_path: String,
    pub current_file_index: usize,
    pub total_files_count: usize,
    pub transferred_bytes: u64,
    pub total_bytes: u64,
    pub speed_bytes_per_sec: f64,
    pub state: TransferState,
    pub saved_file_path: Option<String>,
    pub error_message: Option<String>,
}

/// Ephemeral completion event emitted when a transfer finishes.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct TransferCompletionNotice {
    pub peer_name: String,
    pub direction: TransferDirection,
    pub files_count: usize,
    pub primary_file_name: String,
    pub destination_directory: String,
    pub last_saved_file_path: Option<String>,
}

/// Ephemeral event emitted when an E2EE clipboard payload arrives.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ClipboardReceivedNotice {
    pub peer_id: String,
    pub peer_name: String,
    pub text: String,
}

/// Request passed to the optional confirmation callback on the receiver.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct IncomingTransferRequest {
    pub transfer_id: String,
    pub peer_id: String,
    pub peer_name: String,
    pub file_name: String,
    pub total_bytes: u64,
    pub total_files_count: usize,
}

pub type ConfirmTransferCallback = Arc<
    dyn Fn(IncomingTransferRequest) -> Pin<Box<dyn Future<Output = bool> + Send>> + Send + Sync,
>;

#[derive(Debug, Clone, Serialize, Deserialize)]
struct FileInitRequest {
    transfer_id: String,
    peer_id: String,
    peer_name: String,
    file_name: String,
    relative_path: String,
    total_bytes: u64,
    expected_sha256: String,
    file_index: usize,
    total_files_count: usize,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
struct FileCompleteRequest {
    transfer_id: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
struct FileCancelRequest {
    transfer_id: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
struct ClipboardRequest {
    peer_id: String,
    peer_name: String,
    cipher_hex: String,
}

/// Validates and sanitizes a relative path, rejecting absolute paths, drive letters, and `..`.
pub fn sanitize_relative_path(raw: &str) -> Result<PathBuf, TransportError> {
    let trimmed = raw.trim().replace('\\', "/");
    if trimmed.is_empty() {
        return Err(TransportError::FileTransfer(
            "relative path cannot be empty".into(),
        ));
    }
    let path = Path::new(&trimmed);
    if path.is_absolute() || trimmed.starts_with('/') {
        return Err(TransportError::FileTransfer(format!(
            "absolute path rejected: {raw}"
        )));
    }
    let mut clean = PathBuf::new();
    for comp in path.components() {
        match comp {
            Component::Normal(seg) => {
                let s = seg.to_string_lossy();
                if s.contains(':') {
                    return Err(TransportError::FileTransfer(format!(
                        "drive-prefixed path rejected: {raw}"
                    )));
                }
                clean.push(seg);
            }
            Component::CurDir => {}
            Component::ParentDir | Component::RootDir | Component::Prefix(_) => {
                return Err(TransportError::FileTransfer(format!(
                    "path traversal rejected: {raw}"
                )));
            }
        }
    }
    if clean.as_os_str().is_empty() {
        return Err(TransportError::FileTransfer(format!(
            "empty sanitized path: {raw}"
        )));
    }
    Ok(clean)
}

/// Resolves a collision-safe target path (`name.ext` -> `name (1).ext`, `name (2).ext`, ...).
pub fn resolve_collision_safe_path(base_dir: &Path, relative_path: &Path) -> PathBuf {
    let candidate = base_dir.join(relative_path);
    if !candidate.exists() {
        return candidate;
    }

    let parent = candidate.parent().unwrap_or(base_dir);
    let stem = candidate
        .file_stem()
        .map(|s| s.to_string_lossy().to_string())
        .unwrap_or_else(|| "file".to_string());
    let ext = candidate
        .extension()
        .map(|e| format!(".{}", e.to_string_lossy()))
        .unwrap_or_default();

    for idx in 1..10_000u32 {
        let next = parent.join(format!("{stem} ({idx}){ext}"));
        if !next.exists() {
            return next;
        }
    }
    parent.join(format!("{stem} ({}){ext}", rand::random::<u32>()))
}

struct ReceivingContext {
    peer_name: String,
    file_name: String,
    relative_path: PathBuf,
    total_bytes: u64,
    expected_sha256: String,
    file_index: usize,
    total_files_count: usize,
    temp_path: PathBuf,
    file: File,
    hasher: Sha256,
    received_bytes: u64,
    started_at: Instant,
    last_activity: Instant,
}

struct ReceiverInner {
    downloads_dir: PathBuf,
    require_confirmation: AtomicBool,
    confirm_cb: Option<ConfirmTransferCallback>,
    active: Mutex<HashMap<String, ReceivingContext>>,
    progress_tx: watch::Sender<Option<ActiveTransferProgress>>,
    completion_tx: broadcast::Sender<TransferCompletionNotice>,
    clipboard_tx: broadcast::Sender<ClipboardReceivedNotice>,
}

impl Drop for ReceiverInner {
    fn drop(&mut self) {
        if let Ok(mut map) = self.active.try_lock() {
            for (_, ctx) in map.drain() {
                drop(ctx.file);
                let _ = std::fs::remove_file(&ctx.temp_path);
            }
        }
    }
}

async fn sweep_stale_transfers(inner: &ReceiverInner) {
    let mut stale_paths = Vec::new();
    {
        let mut map = inner.active.lock().await;
        map.retain(|_, ctx| {
            if ctx.last_activity.elapsed() > STALE_TRANSFER_TTL {
                stale_paths.push(ctx.temp_path.clone());
                false
            } else {
                true
            }
        });
    }
    for path in stale_paths {
        let _ = fs::remove_file(&path).await;
    }
}

/// Always-on Zero-Trust E2EE file & clipboard receiver mounted on [`crate::PqcControlServer`].
pub struct FileTransferReceiver {
    inner: Arc<ReceiverInner>,
    progress_rx: watch::Receiver<Option<ActiveTransferProgress>>,
}

impl FileTransferReceiver {
    pub fn new(
        downloads_dir: PathBuf,
        require_confirmation: bool,
        confirm_cb: Option<ConfirmTransferCallback>,
    ) -> Self {
        let (progress_tx, progress_rx) = watch::channel(None);
        let (completion_tx, _) = broadcast::channel(32);
        let (clipboard_tx, _) = broadcast::channel(32);
        Self {
            inner: Arc::new(ReceiverInner {
                downloads_dir,
                require_confirmation: AtomicBool::new(require_confirmation),
                confirm_cb,
                active: Mutex::new(HashMap::new()),
                progress_tx,
                completion_tx,
                clipboard_tx,
            }),
            progress_rx,
        }
    }

    pub fn set_require_confirmation(&self, enabled: bool) {
        self.inner
            .require_confirmation
            .store(enabled, Ordering::Relaxed);
    }

    pub fn subscribe_progress(&self) -> watch::Receiver<Option<ActiveTransferProgress>> {
        self.progress_rx.clone()
    }

    pub fn subscribe_completions(&self) -> broadcast::Receiver<TransferCompletionNotice> {
        self.inner.completion_tx.subscribe()
    }

    pub fn subscribe_clipboard(&self) -> broadcast::Receiver<ClipboardReceivedNotice> {
        self.inner.clipboard_tx.subscribe()
    }

    /// Returns a [`FileControlHandler`] to attach to [`crate::PqcControlServer`].
    pub fn control_handler(&self) -> FileControlHandler {
        let inner = self.inner.clone();
        Arc::new(move |req: HttpRequest, session: ActiveSession| {
            let inner = inner.clone();
            Box::pin(async move { handle_file_request(inner, req, session).await })
        })
    }
}

async fn handle_file_request(
    inner: Arc<ReceiverInner>,
    req: HttpRequest,
    session: ActiveSession,
) -> HttpResponse {
    let path = req.path.split('?').next().unwrap_or(req.path.as_str());
    match path {
        "/api/file/init" => {
            sweep_stale_transfers(&inner).await;
            let init: FileInitRequest = match serde_json::from_slice(&req.body) {
                Ok(i) => i,
                Err(e) => return HttpResponse::error(400, "Bad Request", &e.to_string()),
            };
            let transfer_id = match sanitize_transfer_id(&init.transfer_id) {
                Ok(id) => id,
                Err(e) => return HttpResponse::error(400, "Bad Request", &e.to_string()),
            };
            let rel_path = match sanitize_relative_path(if init.relative_path.is_empty() {
                &init.file_name
            } else {
                &init.relative_path
            }) {
                Ok(p) => p,
                Err(e) => return HttpResponse::error(400, "Bad Request", &e.to_string()),
            };
            if inner.active.lock().await.contains_key(&transfer_id) {
                return HttpResponse::error(409, "Conflict", "transfer_id already active");
            }

            if inner.require_confirmation.load(Ordering::Relaxed) {
                let Some(cb) = &inner.confirm_cb else {
                    return HttpResponse::error(403, "Forbidden", "transfer rejected by policy");
                };
                let _ = inner.progress_tx.send(Some(ActiveTransferProgress {
                    transfer_id: transfer_id.clone(),
                    direction: TransferDirection::Receiving,
                    peer_name: init.peer_name.clone(),
                    current_file_name: init.file_name.clone(),
                    relative_path: rel_path.to_string_lossy().to_string(),
                    current_file_index: init.file_index,
                    total_files_count: init.total_files_count,
                    transferred_bytes: 0,
                    total_bytes: init.total_bytes,
                    speed_bytes_per_sec: 0.0,
                    state: TransferState::AwaitingConfirmation,
                    saved_file_path: None,
                    error_message: None,
                }));
                let accepted = cb(IncomingTransferRequest {
                    transfer_id: transfer_id.clone(),
                    peer_id: init.peer_id.clone(),
                    peer_name: init.peer_name.clone(),
                    file_name: init.file_name.clone(),
                    total_bytes: init.total_bytes,
                    total_files_count: init.total_files_count,
                })
                .await;
                if !accepted {
                    let _ = inner.progress_tx.send(None);
                    return HttpResponse::error(403, "Forbidden", "transfer declined by user");
                }
            }

            if let Err(e) = fs::create_dir_all(&inner.downloads_dir).await {
                return HttpResponse::error(500, "Internal Server Error", &e.to_string());
            }
            let temp_path = inner
                .downloads_dir
                .join(format!(".koestream-{transfer_id}.part"));
            let file = match File::create(&temp_path).await {
                Ok(f) => f,
                Err(e) => return HttpResponse::error(500, "Internal Server Error", &e.to_string()),
            };

            let _ = inner.progress_tx.send(Some(ActiveTransferProgress {
                transfer_id: transfer_id.clone(),
                direction: TransferDirection::Receiving,
                peer_name: init.peer_name.clone(),
                current_file_name: init.file_name.clone(),
                relative_path: rel_path.to_string_lossy().to_string(),
                current_file_index: init.file_index,
                total_files_count: init.total_files_count,
                transferred_bytes: 0,
                total_bytes: init.total_bytes,
                speed_bytes_per_sec: 0.0,
                state: TransferState::InProgress,
                saved_file_path: None,
                error_message: None,
            }));

            let now = Instant::now();
            inner.active.lock().await.insert(
                transfer_id,
                ReceivingContext {
                    peer_name: init.peer_name,
                    file_name: init.file_name,
                    relative_path: rel_path,
                    total_bytes: init.total_bytes,
                    expected_sha256: init.expected_sha256.to_ascii_lowercase(),
                    file_index: init.file_index,
                    total_files_count: init.total_files_count,
                    temp_path,
                    file,
                    hasher: Sha256::new(),
                    received_bytes: 0,
                    started_at: now,
                    last_activity: now,
                },
            );
            HttpResponse::json(200, "OK", &serde_json::json!({ "ok": true }))
        }
        "/api/file/chunk" => {
            let Some(raw_transfer_id) = req.header("x-transfer-id") else {
                return HttpResponse::error(400, "Bad Request", "missing X-Transfer-Id header");
            };
            let transfer_id = match sanitize_transfer_id(raw_transfer_id) {
                Ok(id) => id,
                Err(e) => return HttpResponse::error(400, "Bad Request", &e.to_string()),
            };
            let plain = match decrypt_generic_payload(&session.keys.control_key, &req.body) {
                Ok(p) => p,
                Err(e) => return HttpResponse::error(403, "Forbidden", &e.to_string()),
            };

            let mut map = inner.active.lock().await;
            let Some(ctx) = map.get_mut(&transfer_id) else {
                return HttpResponse::error(404, "Not Found", "unknown transfer_id");
            };
            let next_bytes = ctx.received_bytes.saturating_add(plain.len() as u64);
            if next_bytes > ctx.total_bytes {
                if let Some(removed) = map.remove(&transfer_id) {
                    drop(removed.file);
                    let _ = fs::remove_file(&removed.temp_path).await;
                }
                let _ = inner.progress_tx.send(None);
                return HttpResponse::error(
                    413,
                    "Payload Too Large",
                    "transfer exceeded declared total_bytes",
                );
            }
            if let Err(e) = ctx.file.write_all(&plain).await {
                return HttpResponse::error(500, "Internal Server Error", &e.to_string());
            }
            ctx.hasher.update(&plain);
            ctx.received_bytes = next_bytes;
            ctx.last_activity = Instant::now();
            let elapsed = ctx.started_at.elapsed().as_secs_f64().max(0.001);
            let _ = inner.progress_tx.send(Some(ActiveTransferProgress {
                transfer_id,
                direction: TransferDirection::Receiving,
                peer_name: ctx.peer_name.clone(),
                current_file_name: ctx.file_name.clone(),
                relative_path: ctx.relative_path.to_string_lossy().to_string(),
                current_file_index: ctx.file_index,
                total_files_count: ctx.total_files_count,
                transferred_bytes: ctx.received_bytes,
                total_bytes: ctx.total_bytes,
                speed_bytes_per_sec: ctx.received_bytes as f64 / elapsed,
                state: TransferState::InProgress,
                saved_file_path: None,
                error_message: None,
            }));
            HttpResponse::json(200, "OK", &serde_json::json!({ "ok": true }))
        }
        "/api/file/complete" => {
            let comp: FileCompleteRequest = match serde_json::from_slice(&req.body) {
                Ok(c) => c,
                Err(e) => return HttpResponse::error(400, "Bad Request", &e.to_string()),
            };
            let transfer_id = match sanitize_transfer_id(&comp.transfer_id) {
                Ok(id) => id,
                Err(e) => return HttpResponse::error(400, "Bad Request", &e.to_string()),
            };
            let Some(mut ctx) = inner.active.lock().await.remove(&transfer_id) else {
                return HttpResponse::error(404, "Not Found", "unknown transfer_id");
            };
            if let Err(e) = ctx.file.flush().await {
                let _ = fs::remove_file(&ctx.temp_path).await;
                return HttpResponse::error(500, "Internal Server Error", &e.to_string());
            }
            drop(ctx.file);

            let actual_sha256 = hex::encode(ctx.hasher.finalize());
            if !ctx.expected_sha256.is_empty() && actual_sha256 != ctx.expected_sha256 {
                let _ = fs::remove_file(&ctx.temp_path).await;
                let _ = inner.progress_tx.send(None);
                return HttpResponse::error(
                    422,
                    "Unprocessable Entity",
                    "SHA-256 verification failed",
                );
            }

            let final_path = resolve_collision_safe_path(&inner.downloads_dir, &ctx.relative_path);
            if let Some(parent) = final_path.parent() {
                if let Err(e) = fs::create_dir_all(parent).await {
                    let _ = fs::remove_file(&ctx.temp_path).await;
                    return HttpResponse::error(500, "Internal Server Error", &e.to_string());
                }
            }
            if let Err(e) = fs::rename(&ctx.temp_path, &final_path).await {
                let _ = fs::remove_file(&ctx.temp_path).await;
                return HttpResponse::error(500, "Internal Server Error", &e.to_string());
            }

            let final_str = final_path.to_string_lossy().to_string();
            let elapsed = ctx.started_at.elapsed().as_secs_f64().max(0.001);
            let _ = inner.progress_tx.send(Some(ActiveTransferProgress {
                transfer_id,
                direction: TransferDirection::Receiving,
                peer_name: ctx.peer_name.clone(),
                current_file_name: ctx.file_name.clone(),
                relative_path: ctx.relative_path.to_string_lossy().to_string(),
                current_file_index: ctx.file_index,
                total_files_count: ctx.total_files_count,
                transferred_bytes: ctx.total_bytes,
                total_bytes: ctx.total_bytes,
                speed_bytes_per_sec: ctx.total_bytes as f64 / elapsed,
                state: TransferState::Completed,
                saved_file_path: Some(final_str.clone()),
                error_message: None,
            }));
            let _ = inner.completion_tx.send(TransferCompletionNotice {
                peer_name: ctx.peer_name,
                direction: TransferDirection::Receiving,
                files_count: ctx.total_files_count,
                primary_file_name: ctx.file_name,
                destination_directory: inner.downloads_dir.to_string_lossy().to_string(),
                last_saved_file_path: Some(final_str.clone()),
            });

            HttpResponse::json(
                200,
                "OK",
                &serde_json::json!({
                    "ok": true,
                    "saved_path": final_str,
                    "sha256": actual_sha256,
                }),
            )
        }
        "/api/file/cancel" => {
            let cancel: FileCancelRequest = match serde_json::from_slice(&req.body) {
                Ok(c) => c,
                Err(e) => return HttpResponse::error(400, "Bad Request", &e.to_string()),
            };
            let transfer_id = match sanitize_transfer_id(&cancel.transfer_id) {
                Ok(id) => id,
                Err(e) => return HttpResponse::error(400, "Bad Request", &e.to_string()),
            };
            if let Some(ctx) = inner.active.lock().await.remove(&transfer_id) {
                drop(ctx.file);
                let _ = fs::remove_file(&ctx.temp_path).await;
            }
            let _ = inner.progress_tx.send(None);
            HttpResponse::json(200, "OK", &serde_json::json!({ "ok": true }))
        }
        "/api/clipboard" => {
            let cb_req: ClipboardRequest = match serde_json::from_slice(&req.body) {
                Ok(c) => c,
                Err(e) => return HttpResponse::error(400, "Bad Request", &e.to_string()),
            };
            let text = match decrypt_clipboard_text(&session.keys.control_key, &cb_req.cipher_hex) {
                Ok(t) => t,
                Err(e) => return HttpResponse::error(403, "Forbidden", &e.to_string()),
            };
            let _ = inner.clipboard_tx.send(ClipboardReceivedNotice {
                peer_id: cb_req.peer_id,
                peer_name: cb_req.peer_name,
                text,
            });
            HttpResponse::json(200, "OK", &serde_json::json!({ "ok": true }))
        }
        _ => HttpResponse::error(404, "Not Found", "unknown file transfer endpoint"),
    }
}

/// Client for streaming E2EE files and clipboard text over TLS 1.3 PQC.
#[derive(Debug, Clone)]
pub struct FileTransferClient {
    control: ControlClient,
    session_token: String,
    control_key: [u8; 32],
    peer_id: String,
    peer_name: String,
    chunk_size: usize,
    pacing_delay: Duration,
}

impl FileTransferClient {
    pub fn new(
        control: ControlClient,
        session_token: impl Into<String>,
        control_key: [u8; 32],
        peer_id: impl Into<String>,
        peer_name: impl Into<String>,
    ) -> Self {
        Self {
            control,
            session_token: session_token.into(),
            control_key,
            peer_id: peer_id.into(),
            peer_name: peer_name.into(),
            chunk_size: DEFAULT_CHUNK_SIZE,
            pacing_delay: Duration::ZERO,
        }
    }

    pub fn with_pacing(mut self, pacing_delay: Duration) -> Self {
        self.pacing_delay = pacing_delay;
        self
    }

    /// Streams a file from disk in 64 KB E2EE chunks with SHA-256 verification.
    pub async fn send_file(
        &self,
        source_path: &Path,
        relative_path: &str,
        cancel: Option<&AtomicBool>,
    ) -> Result<String, TransportError> {
        self.send_file_with_progress(source_path, relative_path, cancel, |_, _, _| {})
            .await
    }

    /// Streams a file from disk in 64 KB E2EE chunks with SHA-256 verification
    /// and live chunk-by-chunk progress callbacks `(sent_bytes, total_bytes, speed_bps)`.
    pub async fn send_file_with_progress<F>(
        &self,
        source_path: &Path,
        relative_path: &str,
        cancel: Option<&AtomicBool>,
        mut on_progress: F,
    ) -> Result<String, TransportError>
    where
        F: FnMut(u64, u64, f64),
    {
        let safe_rel = sanitize_relative_path(relative_path)?;
        let file_name = source_path
            .file_name()
            .map(|s| s.to_string_lossy().to_string())
            .unwrap_or_else(|| "file.bin".to_string());
        let meta = fs::metadata(source_path).await?;
        let total_bytes = meta.len();

        // Streaming SHA-256 calculation (zero full-file RAM buffering).
        let mut sha_reader = File::open(source_path).await?;
        let mut hasher = Sha256::new();
        let mut buf = vec![0u8; self.chunk_size];
        loop {
            let n = sha_reader.read(&mut buf).await?;
            if n == 0 {
                break;
            }
            hasher.update(&buf[..n]);
        }
        let expected_sha256 = hex::encode(hasher.finalize());
        drop(sha_reader);

        let transfer_id = format!("{:016x}", rand::random::<u64>() & 0x7FFF_FFFF_FFFF_FFFF);
        let init_req = FileInitRequest {
            transfer_id: transfer_id.clone(),
            peer_id: self.peer_id.clone(),
            peer_name: self.peer_name.clone(),
            file_name,
            relative_path: safe_rel.to_string_lossy().to_string(),
            total_bytes,
            expected_sha256: expected_sha256.clone(),
            file_index: 1,
            total_files_count: 1,
        };
        let init_body = serde_json::to_vec(&init_req)
            .map_err(|e| TransportError::FileTransfer(e.to_string()))?;
        let init_resp = self
            .control
            .send_request(
                "POST",
                "/api/file/init",
                &[
                    ("Content-Type", "application/json"),
                    (SESSION_TOKEN_HEADER, &self.session_token),
                ],
                &init_body,
            )
            .await?;
        if init_resp.status == 403 {
            return Err(TransportError::Forbidden(
                "file transfer init rejected".into(),
            ));
        }
        if init_resp.status != 200 {
            return Err(TransportError::FileTransfer(format!(
                "file init failed with HTTP {}",
                init_resp.status
            )));
        }

        // Stream encrypted 64 KB chunks.
        let mut reader = File::open(source_path).await?;
        let mut chunk_idx = 0u64;
        let mut sent_bytes = 0u64;
        let started_at = Instant::now();
        on_progress(0, total_bytes, 0.0);
        loop {
            if cancel.is_some_and(|c| c.load(Ordering::Relaxed)) {
                let cancel_body = serde_json::to_vec(&FileCancelRequest {
                    transfer_id: transfer_id.clone(),
                })
                .unwrap_or_default();
                let _ = self
                    .control
                    .send_request(
                        "POST",
                        "/api/file/cancel",
                        &[
                            ("Content-Type", "application/json"),
                            (SESSION_TOKEN_HEADER, &self.session_token),
                        ],
                        &cancel_body,
                    )
                    .await;
                return Err(TransportError::FileTransfer("transfer cancelled".into()));
            }
            let n = reader.read(&mut buf).await?;
            if n == 0 {
                break;
            }
            let encrypted = encrypt_generic_payload(&self.control_key, &buf[..n])?;
            let idx_str = chunk_idx.to_string();
            let resp = self
                .control
                .send_request(
                    "POST",
                    "/api/file/chunk",
                    &[
                        ("Content-Type", "application/octet-stream"),
                        (SESSION_TOKEN_HEADER, &self.session_token),
                        ("X-Transfer-Id", &transfer_id),
                        ("X-Chunk-Index", &idx_str),
                    ],
                    &encrypted,
                )
                .await?;
            if resp.status != 200 {
                return Err(TransportError::FileTransfer(format!(
                    "chunk {chunk_idx} failed with HTTP {}",
                    resp.status
                )));
            }
            sent_bytes += n as u64;
            let elapsed = started_at.elapsed().as_secs_f64().max(0.001);
            on_progress(sent_bytes, total_bytes, sent_bytes as f64 / elapsed);
            chunk_idx += 1;
            if !self.pacing_delay.is_zero() {
                tokio::time::sleep(self.pacing_delay).await;
            }
        }

        let complete_body = serde_json::to_vec(&FileCompleteRequest { transfer_id })
            .map_err(|e| TransportError::FileTransfer(e.to_string()))?;
        let comp_resp = self
            .control
            .send_request(
                "POST",
                "/api/file/complete",
                &[
                    ("Content-Type", "application/json"),
                    (SESSION_TOKEN_HEADER, &self.session_token),
                ],
                &complete_body,
            )
            .await?;
        if comp_resp.status != 200 {
            return Err(TransportError::FileTransfer(format!(
                "file complete failed with HTTP {}",
                comp_resp.status
            )));
        }
        Ok(expected_sha256)
    }

    /// Sends E2EE clipboard text over the TLS 1.3 PQC control channel.
    pub async fn send_clipboard(&self, text: &str) -> Result<(), TransportError> {
        let cipher_hex = encrypt_clipboard_text(&self.control_key, text)?;
        let req = ClipboardRequest {
            peer_id: self.peer_id.clone(),
            peer_name: self.peer_name.clone(),
            cipher_hex,
        };
        let body =
            serde_json::to_vec(&req).map_err(|e| TransportError::FileTransfer(e.to_string()))?;
        let resp = self
            .control
            .send_request(
                "POST",
                "/api/clipboard",
                &[
                    ("Content-Type", "application/json"),
                    (SESSION_TOKEN_HEADER, &self.session_token),
                ],
                &body,
            )
            .await?;
        if resp.status != 200 {
            return Err(TransportError::FileTransfer(format!(
                "clipboard send failed with HTTP {}",
                resp.status
            )));
        }
        Ok(())
    }
}
