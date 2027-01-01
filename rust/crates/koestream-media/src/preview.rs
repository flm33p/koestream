use std::sync::atomic::{AtomicBool, AtomicU32, Ordering};
use std::sync::Mutex;
use std::time::{Duration, Instant};

use crate::color::downscale_rgba_nearest;
use crate::types::DecodedVideoFrame;

/// Throttled latest-frame preview buffer consumed by the Flutter UI.
///
/// When disabled (e.g. A/V Test Monitor tab is hidden), `publish_rgba` returns
/// immediately with zero allocation and zero pixel copying so the Virtual Camera
/// runs unconstrained at up to 60 FPS.
pub struct PreviewRingBuffer {
    enabled: AtomicBool,
    max_fps: AtomicU32,
    max_width: AtomicU32,
    max_height: AtomicU32,
    state: Mutex<PreviewState>,
}

struct PreviewState {
    last_published: Option<Instant>,
    latest: Option<DecodedVideoFrame>,
    scratch: Vec<u8>,
}

impl Default for PreviewRingBuffer {
    fn default() -> Self {
        Self::new(false, 30, 960, 540)
    }
}

impl PreviewRingBuffer {
    pub fn new(enabled: bool, max_fps: u32, max_width: u32, max_height: u32) -> Self {
        Self {
            enabled: AtomicBool::new(enabled),
            max_fps: AtomicU32::new(max_fps.max(1)),
            max_width: AtomicU32::new(max_width.max(1)),
            max_height: AtomicU32::new(max_height.max(1)),
            state: Mutex::new(PreviewState {
                last_published: None,
                latest: None,
                scratch: Vec::new(),
            }),
        }
    }

    pub fn set_enabled(&self, enabled: bool) {
        self.enabled.store(enabled, Ordering::Relaxed);
        if enabled {
            if let Ok(mut state) = self.state.lock() {
                state.last_published = None;
            }
        }
    }

    pub fn is_enabled(&self) -> bool {
        self.enabled.load(Ordering::Relaxed)
    }

    pub fn set_max_fps(&self, fps: u32) {
        self.max_fps.store(fps.max(1), Ordering::Relaxed);
    }

    pub fn set_max_dimensions(&self, max_w: u32, max_h: u32) {
        self.max_width.store(max_w.max(1), Ordering::Relaxed);
        self.max_height.store(max_h.max(1), Ordering::Relaxed);
    }

    /// Attempts to publish a decoded RGBA frame if previews are enabled and outside
    /// the throttle interval. Returns `true` if the frame was accepted.
    pub fn publish_rgba(&self, rgba: &[u8], width: u32, height: u32, pts_us: i64) -> bool {
        if !self.enabled.load(Ordering::Relaxed) {
            return false;
        }
        let min_interval =
            Duration::from_secs_f64(1.0 / self.max_fps.load(Ordering::Relaxed) as f64);
        let max_w = self.max_width.load(Ordering::Relaxed);
        let max_h = self.max_height.load(Ordering::Relaxed);

        let Ok(mut state) = self.state.lock() else {
            return false;
        };

        if let Some(last) = state.last_published {
            if last.elapsed() < min_interval {
                return false;
            }
        }

        let mut buf = std::mem::take(&mut state.scratch);
        let Ok((out_w, out_h)) =
            downscale_rgba_nearest(rgba, width, height, max_w, max_h, &mut buf)
        else {
            state.scratch = buf;
            return false;
        };

        state.last_published = Some(Instant::now());
        if let Some(prev) = state.latest.replace(DecodedVideoFrame {
            width: out_w,
            height: out_h,
            pts_us,
            rgba: buf,
        }) {
            state.scratch = prev.rgba;
        }
        true
    }

    /// Consumes and returns the latest downscaled preview frame, if available.
    pub fn take_latest(&self) -> Option<DecodedVideoFrame> {
        let mut state = self.state.lock().ok()?;
        state.latest.take()
    }
}
