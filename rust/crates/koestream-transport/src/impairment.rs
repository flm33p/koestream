use std::cmp::Reverse;
use std::collections::BinaryHeap;
use std::net::SocketAddr;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::Arc;
use std::time::{Duration, Instant};

use tokio::net::UdpSocket;
use tokio::sync::{mpsc, oneshot, RwLock};
use tokio::task::JoinHandle;

use crate::error::TransportError;
use crate::types::NetworkImpairment;

/// Sleeps with sub-millisecond accuracy on OSes with coarse timer quanta (e.g. Windows 15.625 ms).
pub async fn precise_sleep(dur: Duration) {
    if dur.is_zero() {
        return;
    }
    let deadline = Instant::now() + dur;
    if dur > Duration::from_millis(20) {
        tokio::time::sleep(dur - Duration::from_millis(16)).await;
    }
    loop {
        let now = Instant::now();
        if now >= deadline {
            break;
        }
        let rem = deadline - now;
        if rem > Duration::from_micros(500) {
            tokio::task::yield_now().await;
        } else {
            std::hint::spin_loop();
        }
    }
}

struct ScheduledUdp {
    deliver_at: Instant,
    seq: u64,
    dest: SocketAddr,
    payload: Vec<u8>,
}

impl PartialEq for ScheduledUdp {
    fn eq(&self, other: &Self) -> bool {
        self.deliver_at == other.deliver_at && self.seq == other.seq
    }
}

impl Eq for ScheduledUdp {}

impl PartialOrd for ScheduledUdp {
    fn partial_cmp(&self, other: &Self) -> Option<std::cmp::Ordering> {
        Some(self.cmp(other))
    }
}

impl Ord for ScheduledUdp {
    fn cmp(&self, other: &Self) -> std::cmp::Ordering {
        self.deliver_at
            .cmp(&other.deliver_at)
            .then_with(|| self.seq.cmp(&other.seq))
    }
}

/// Single-task sub-millisecond priority-queue UDP scheduler for accurate delay/jitter injection.
#[derive(Clone)]
pub struct DelayedUdpSender {
    tx: mpsc::UnboundedSender<(Instant, SocketAddr, Vec<u8>)>,
}

impl DelayedUdpSender {
    pub fn new(socket: Arc<UdpSocket>) -> Self {
        let (tx, mut rx) = mpsc::unbounded_channel::<(Instant, SocketAddr, Vec<u8>)>();
        tokio::spawn(async move {
            let mut heap: BinaryHeap<Reverse<ScheduledUdp>> = BinaryHeap::new();
            let mut seq = 0u64;
            loop {
                if heap.is_empty() {
                    let Some((deliver_at, dest, payload)) = rx.recv().await else {
                        break;
                    };
                    if deliver_at <= Instant::now() {
                        let _ = socket.send_to(&payload, dest).await;
                    } else {
                        seq = seq.wrapping_add(1);
                        heap.push(Reverse(ScheduledUdp {
                            deliver_at,
                            seq,
                            dest,
                            payload,
                        }));
                    }
                    continue;
                }

                // Drain any newly queued packets without blocking.
                while let Ok((deliver_at, dest, payload)) = rx.try_recv() {
                    if deliver_at <= Instant::now() {
                        let _ = socket.send_to(&payload, dest).await;
                    } else {
                        seq = seq.wrapping_add(1);
                        heap.push(Reverse(ScheduledUdp {
                            deliver_at,
                            seq,
                            dest,
                            payload,
                        }));
                    }
                }

                // Flush all due packets in chronological order.
                let now = Instant::now();
                while let Some(top) = heap.peek() {
                    if top.0.deliver_at <= now {
                        if let Some(Reverse(item)) = heap.pop() {
                            let _ = socket.send_to(&item.payload, item.dest).await;
                        }
                    } else {
                        break;
                    }
                }

                let Some(next_at) = heap.peek().map(|t| t.0.deliver_at) else {
                    continue;
                };
                let wait = next_at.saturating_duration_since(Instant::now());
                if wait.is_zero() {
                    continue;
                }
                tokio::select! {
                    maybe_msg = rx.recv() => {
                        match maybe_msg {
                            Some((deliver_at, dest, payload)) => {
                                if deliver_at <= Instant::now() {
                                    let _ = socket.send_to(&payload, dest).await;
                                } else {
                                    seq = seq.wrapping_add(1);
                                    heap.push(Reverse(ScheduledUdp {
                                        deliver_at,
                                        seq,
                                        dest,
                                        payload,
                                    }));
                                }
                            }
                            None => {
                                // Drain remaining queued packets before exiting.
                                while let Some(Reverse(item)) = heap.pop() {
                                    let rem = item.deliver_at.saturating_duration_since(Instant::now());
                                    if !rem.is_zero() {
                                        precise_sleep(rem).await;
                                    }
                                    let _ = socket.send_to(&item.payload, item.dest).await;
                                }
                                break;
                            }
                        }
                    }
                    _ = precise_sleep(wait) => {}
                }
            }
        });
        Self { tx }
    }

    /// Schedules a datagram to be sent after `delay`.
    pub fn send_after(&self, delay: Duration, dest: SocketAddr, payload: Vec<u8>) {
        let deliver_at = Instant::now() + delay;
        let _ = self.tx.send((deliver_at, dest, payload));
    }
}

/// Deterministic SplitMix64-based packet loss, delay, and jitter simulator.
#[derive(Debug, Clone)]
pub struct ImpairmentEngine {
    cfg: NetworkImpairment,
    state: u64,
}

impl ImpairmentEngine {
    pub fn new(cfg: NetworkImpairment) -> Self {
        Self {
            cfg,
            state: cfg.seed.wrapping_add(0x9E37_79B9_7F4A_7C15),
        }
    }

    pub fn config(&self) -> NetworkImpairment {
        self.cfg
    }

    pub fn is_noop(&self) -> bool {
        self.cfg.is_noop()
    }

    fn next_u64(&mut self) -> u64 {
        self.state = self.state.wrapping_add(0x9E37_79B9_7F4A_7C15);
        let mut z = self.state;
        z = (z ^ (z >> 30)).wrapping_mul(0xBF58_476D_1CE4_E5B9);
        z = (z ^ (z >> 27)).wrapping_mul(0x94D0_49BB_1331_11EB);
        z ^ (z >> 31)
    }

    /// Returns `true` if the current packet should be dropped.
    pub fn should_drop(&mut self) -> bool {
        if self.cfg.loss_ppm == 0 {
            return false;
        }
        (self.next_u64() % 1_000_000) < u64::from(self.cfg.loss_ppm)
    }

    /// Returns the base propagation delay without jitter.
    pub fn base_delay(&self) -> Duration {
        Duration::from_micros(u64::from(self.cfg.base_delay_us))
    }

    /// Returns a jittered one-way delay (`base_delay_us ± jitter_us`, clamped >= 0).
    pub fn next_delay(&mut self) -> Duration {
        let base = i64::from(self.cfg.base_delay_us);
        let jitter = i64::from(self.cfg.jitter_us);
        if jitter == 0 {
            return Duration::from_micros(base.max(0) as u64);
        }
        let span = (jitter * 2 + 1) as u64;
        let offset = (self.next_u64() % span) as i64 - jitter;
        Duration::from_micros((base + offset).max(0) as u64)
    }
}

/// Counters reported by [`UdpImpairmentProxy`].
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
pub struct ProxyImpairmentStats {
    pub forwarded_packets: u64,
    pub dropped_packets: u64,
}

/// Bidirectional loopback UDP proxy that injects deterministic packet loss, delay,
/// and jitter on the server-to-client data path using sub-millisecond [`DelayedUdpSender`].
///
/// When `srt_mode` is `true`, only SRT Data packets (header bit 31 == 0) are subjected
/// to loss and jitter, while SRT Control packets (handshake, ACK, NAK) receive only
/// `base_delay` so real `srt-tokio` ARQ recovery operates cleanly under loss.
pub struct UdpImpairmentProxy {
    local_addr: SocketAddr,
    forwarded: Arc<AtomicU64>,
    dropped: Arc<AtomicU64>,
    shutdown_tx: Option<oneshot::Sender<()>>,
    task: Option<JoinHandle<()>>,
}

impl UdpImpairmentProxy {
    pub async fn start(
        target_addr: SocketAddr,
        impairment: NetworkImpairment,
        srt_mode: bool,
    ) -> Result<Self, TransportError> {
        let client_facing = Arc::new(UdpSocket::bind("127.0.0.1:0").await?);
        let server_facing = Arc::new(UdpSocket::bind("127.0.0.1:0").await?);
        let local_addr = client_facing.local_addr()?;

        let to_server = DelayedUdpSender::new(server_facing.clone());
        let to_client = DelayedUdpSender::new(client_facing.clone());

        let forwarded = Arc::new(AtomicU64::new(0));
        let dropped = Arc::new(AtomicU64::new(0));
        let client_peer: Arc<RwLock<Option<SocketAddr>>> = Arc::new(RwLock::new(None));

        let (shutdown_tx, mut shutdown_rx) = oneshot::channel();
        let fwd_c = forwarded.clone();
        let drp_c = dropped.clone();

        let task = tokio::spawn(async move {
            let mut engine = ImpairmentEngine::new(impairment);
            let mut c_buf = vec![0u8; 65536];
            let mut s_buf = vec![0u8; 65536];
            let base_delay = engine.base_delay();

            loop {
                tokio::select! {
                    _ = &mut shutdown_rx => break,
                    recv_c = client_facing.recv_from(&mut c_buf) => {
                        if let Ok((n, src)) = recv_c {
                            {
                                let mut peer = client_peer.write().await;
                                if *peer != Some(src) {
                                    *peer = Some(src);
                                }
                            }
                            if base_delay.is_zero() {
                                let _ = server_facing.send_to(&c_buf[..n], target_addr).await;
                            } else {
                                to_server.send_after(base_delay, target_addr, c_buf[..n].to_vec());
                            }
                        }
                    }
                    recv_s = server_facing.recv_from(&mut s_buf) => {
                        if let Ok((n, _src)) = recv_s {
                            let Some(dest) = *client_peer.read().await else {
                                continue;
                            };
                            let is_data_packet = if srt_mode {
                                n >= 4 && (s_buf[0] & 0x80) == 0
                            } else {
                                true
                            };

                            if is_data_packet && engine.should_drop() {
                                drp_c.fetch_add(1, Ordering::Relaxed);
                                continue;
                            }

                            let delay = if is_data_packet {
                                engine.next_delay()
                            } else {
                                base_delay
                            };
                            fwd_c.fetch_add(1, Ordering::Relaxed);
                            if delay.is_zero() {
                                let _ = client_facing.send_to(&s_buf[..n], dest).await;
                            } else {
                                to_client.send_after(delay, dest, s_buf[..n].to_vec());
                            }
                        }
                    }
                }
            }
        });

        Ok(Self {
            local_addr,
            forwarded,
            dropped,
            shutdown_tx: Some(shutdown_tx),
            task: Some(task),
        })
    }

    pub fn local_addr(&self) -> SocketAddr {
        self.local_addr
    }

    pub fn stats(&self) -> ProxyImpairmentStats {
        ProxyImpairmentStats {
            forwarded_packets: self.forwarded.load(Ordering::Relaxed),
            dropped_packets: self.dropped.load(Ordering::Relaxed),
        }
    }

    pub async fn shutdown(mut self) {
        if let Some(tx) = self.shutdown_tx.take() {
            let _ = tx.send(());
        }
        if let Some(task) = self.task.take() {
            let _ = task.await;
        }
    }
}
