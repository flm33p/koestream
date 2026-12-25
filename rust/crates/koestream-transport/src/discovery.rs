use std::collections::HashMap;
use std::net::{IpAddr, Ipv4Addr, SocketAddr};
use std::sync::Arc;
use std::time::{Duration, SystemTime, UNIX_EPOCH};

use koestream_crypto::SecurityMode;
use mdns_sd::{ServiceDaemon, ServiceEvent, ServiceInfo};
use serde::{Deserialize, Serialize};
use socket2::{Domain, Protocol, Socket, Type};
use tokio::net::{TcpStream, UdpSocket};
use tokio::sync::{oneshot, watch, RwLock, Semaphore};
use tokio::task::JoinHandle;
use tracing::{debug, warn};

use crate::control::ControlClient;
use crate::error::TransportError;
use crate::types::StreamingProtocol;

/// Default UDP beacon port.
pub const DEFAULT_UDP_BEACON_PORT: u16 = 8766;
/// Default mDNS service type.
pub const MDNS_SERVICE_TYPE: &str = "_koestream._tcp.local.";
/// Beacon magic marker.
pub const BEACON_MAGIC: &str = "KOESTREAM_V2";
/// Default stale device timeout.
pub const DEFAULT_STALE_TIMEOUT: Duration = Duration::from_secs(12);

/// Discovery source that located a peer.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum DiscoverySource {
    Mdns,
    UdpBeacon,
    SubnetScan,
    UsbAdb,
}

/// Discovered KoeStream node on LAN or USB.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct DiscoveredDevice {
    pub device_id: String,
    pub display_name: String,
    pub ip: String,
    pub control_port: u16,
    pub protocol: StreamingProtocol,
    pub security_mode: SecurityMode,
    pub ping_ms: u32,
    pub source: DiscoverySource,
    pub last_seen_epoch_ms: u64,
    pub x25519_pub_hex: String,
    pub mlkem768_commit_hex: String,
}

/// JSON payload sent via UDP broadcast beacons every 2 seconds.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct BeaconPayload {
    pub magic: String,
    pub device_id: String,
    pub display_name: String,
    pub control_port: u16,
    pub protocol: StreamingProtocol,
    pub security_mode: SecurityMode,
    pub x25519_pub_hex: String,
    pub mlkem768_commit_hex: String,
}

impl BeaconPayload {
    pub fn new(
        device_id: impl Into<String>,
        display_name: impl Into<String>,
        control_port: u16,
        protocol: StreamingProtocol,
        security_mode: SecurityMode,
        x25519_pub_hex: impl Into<String>,
        mlkem768_commit_hex: impl Into<String>,
    ) -> Self {
        Self {
            magic: BEACON_MAGIC.to_string(),
            device_id: device_id.into(),
            display_name: display_name.into(),
            control_port,
            protocol,
            security_mode,
            x25519_pub_hex: x25519_pub_hex.into(),
            mlkem768_commit_hex: mlkem768_commit_hex.into(),
        }
    }
}

/// Enumerates non-loopback, non-virtual IPv4 LAN addresses.
pub fn get_local_lan_ips() -> Vec<String> {
    let mut ips = Vec::new();
    if let Ok(ifaces) = if_addrs::get_if_addrs() {
        for iface in ifaces {
            let name = iface.name.to_ascii_lowercase();
            if name.contains("docker")
                || name.contains("vethernet")
                || name.contains("wsl")
                || name.contains("vmware")
                || name.contains("virtualbox")
                || name.contains("tailscale")
                || name.contains("utun")
            {
                continue;
            }
            if let IpAddr::V4(v4) = iface.ip() {
                if !v4.is_loopback() && !v4.is_link_local() {
                    ips.push(v4.to_string());
                }
            }
        }
    }
    if ips.is_empty() {
        ips.push("127.0.0.1".to_string());
    }
    ips
}

fn now_epoch_ms() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_millis() as u64)
        .unwrap_or(0)
}

/// Triple-layer discovery service (mDNS + UDP broadcast beacons + bounded async subnet scan).
pub struct DiscoveryService {
    devices: Arc<RwLock<HashMap<String, DiscoveredDevice>>>,
    watch_tx: watch::Sender<Vec<DiscoveredDevice>>,
    watch_rx: watch::Receiver<Vec<DiscoveredDevice>>,
    mdns: Option<ServiceDaemon>,
    tasks: Vec<JoinHandle<()>>,
    shutdown_txs: Vec<oneshot::Sender<()>>,
}

impl Default for DiscoveryService {
    fn default() -> Self {
        Self::new()
    }
}

impl DiscoveryService {
    pub fn new() -> Self {
        let (watch_tx, watch_rx) = watch::channel(Vec::new());
        Self {
            devices: Arc::new(RwLock::new(HashMap::new())),
            watch_tx,
            watch_rx,
            mdns: None,
            tasks: Vec::new(),
            shutdown_txs: Vec::new(),
        }
    }

    /// Subscribes to live sorted snapshots of discovered devices.
    pub fn subscribe(&self) -> watch::Receiver<Vec<DiscoveredDevice>> {
        self.watch_rx.clone()
    }

    /// Returns the current discovered devices sorted by ping latency.
    pub async fn snapshot(&self) -> Vec<DiscoveredDevice> {
        let mut list: Vec<_> = self.devices.read().await.values().cloned().collect();
        list.sort_by_key(|d| d.ping_ms);
        list
    }

    /// Inserts or updates a device record (e.g., from USB ADB or manual probe).
    pub async fn upsert_device(&self, device: DiscoveredDevice) {
        self.devices
            .write()
            .await
            .insert(device.device_id.clone(), device);
        self.emit_snapshot().await;
    }

    async fn emit_snapshot(&self) {
        let list = self.snapshot().await;
        let _ = self.watch_tx.send(list);
    }

    /// Layer 1 (mDNS): announces this server node on `_koestream._tcp.local.`.
    /// Gracefully degrades with a warning if multicast is unavailable.
    pub fn announce_mdns(&mut self, beacon: &BeaconPayload, advertised_ip: &str) {
        let daemon = match self.mdns.as_ref() {
            Some(d) => d.clone(),
            None => match ServiceDaemon::new() {
                Ok(d) => {
                    self.mdns = Some(d.clone());
                    d
                }
                Err(e) => {
                    warn!("mDNS daemon unavailable (continuing without mDNS): {e}");
                    return;
                }
            },
        };

        let host_name = format!("{}.local.", beacon.device_id.replace(' ', "-"));
        let properties = [
            ("device_id", beacon.device_id.as_str()),
            ("display_name", beacon.display_name.as_str()),
            ("x25519_pub", beacon.x25519_pub_hex.as_str()),
            ("mlkem_commit", beacon.mlkem768_commit_hex.as_str()),
            (
                "protocol",
                match beacon.protocol {
                    StreamingProtocol::WebRtc => "webrtc",
                    StreamingProtocol::Rtsp => "rtsp",
                    StreamingProtocol::Srt => "srt",
                },
            ),
            (
                "security_mode",
                match beacon.security_mode {
                    SecurityMode::Open => "open",
                    SecurityMode::ZeroTrustPqc => "zero_trust_pqc",
                },
            ),
        ];

        match ServiceInfo::new(
            MDNS_SERVICE_TYPE,
            &beacon.device_id,
            &host_name,
            advertised_ip,
            beacon.control_port,
            &properties[..],
        ) {
            Ok(info) => {
                if let Err(e) = daemon.register(info) {
                    warn!("mDNS register failed: {e}");
                }
            }
            Err(e) => warn!("invalid mDNS ServiceInfo: {e}"),
        }
    }

    /// Layer 1 (mDNS): starts browsing for `_koestream._tcp.local.` peers.
    pub fn start_mdns_browser(&mut self) {
        let daemon = match self.mdns.as_ref() {
            Some(d) => d.clone(),
            None => match ServiceDaemon::new() {
                Ok(d) => {
                    self.mdns = Some(d.clone());
                    d
                }
                Err(e) => {
                    warn!("mDNS browser unavailable: {e}");
                    return;
                }
            },
        };

        let Ok(rx) = daemon.browse(MDNS_SERVICE_TYPE) else {
            warn!("mDNS browse failed");
            return;
        };
        let devices = self.devices.clone();
        let watch_tx = self.watch_tx.clone();
        let (shutdown_tx, mut shutdown_rx) = oneshot::channel();
        let task = tokio::spawn(async move {
            loop {
                tokio::select! {
                    _ = &mut shutdown_rx => break,
                    event = rx.recv_async() => {
                        match event {
                            Ok(ServiceEvent::ServiceResolved(info)) => {
                                let ip = info
                                    .get_addresses_v4()
                                    .into_iter()
                                    .next()
                                    .map(|a| a.to_string())
                                    .unwrap_or_default();
                                if ip.is_empty() {
                                    continue;
                                }
                                let get_prop = |k: &str| {
                                    info.get_property_val_str(k).unwrap_or_default().to_string()
                                };
                                let device_id = {
                                    let p = get_prop("device_id");
                                    if p.is_empty() { info.get_fullname().to_string() } else { p }
                                };
                                let protocol = match get_prop("protocol").as_str() {
                                    "webrtc" => StreamingProtocol::WebRtc,
                                    "srt" => StreamingProtocol::Srt,
                                    _ => StreamingProtocol::Rtsp,
                                };
                                let security_mode = match get_prop("security_mode").as_str() {
                                    "open" => SecurityMode::Open,
                                    _ => SecurityMode::ZeroTrustPqc,
                                };
                                let dev = DiscoveredDevice {
                                    device_id: device_id.clone(),
                                    display_name: {
                                        let n = get_prop("display_name");
                                        if n.is_empty() { device_id.clone() } else { n }
                                    },
                                    ip,
                                    control_port: info.get_port(),
                                    protocol,
                                    security_mode,
                                    ping_ms: 1,
                                    source: DiscoverySource::Mdns,
                                    last_seen_epoch_ms: now_epoch_ms(),
                                    x25519_pub_hex: get_prop("x25519_pub"),
                                    mlkem768_commit_hex: get_prop("mlkem_commit"),
                                };
                                devices.write().await.insert(device_id, dev);
                                let mut list: Vec<_> = devices.read().await.values().cloned().collect();
                                list.sort_by_key(|d| d.ping_ms);
                                let _ = watch_tx.send(list);
                            }
                            Ok(_) => {}
                            Err(_) => break,
                        }
                    }
                }
            }
        });
        self.shutdown_txs.push(shutdown_tx);
        self.tasks.push(task);
    }

    /// Layer 2 (UDP Beacons): broadcasts `beacon` every `interval` to `target_addr`
    /// (typically `255.255.255.255:8766` on LAN or `127.0.0.1:<port>` in tests).
    pub async fn start_udp_broadcaster(
        &mut self,
        beacon: BeaconPayload,
        target_addr: SocketAddr,
        interval: Duration,
    ) -> Result<(), TransportError> {
        let sock = UdpSocket::bind("0.0.0.0:0").await?;
        sock.set_broadcast(true)?;
        let payload = serde_json::to_vec(&beacon)
            .map_err(|e| TransportError::Discovery(format!("beacon serialize failed: {e}")))?;

        let (shutdown_tx, mut shutdown_rx) = oneshot::channel();
        let task = tokio::spawn(async move {
            let mut ticker = tokio::time::interval(interval);
            loop {
                tokio::select! {
                    _ = &mut shutdown_rx => break,
                    _ = ticker.tick() => {
                        if let Err(e) = sock.send_to(&payload, target_addr).await {
                            debug!("UDP beacon send error: {e}");
                        }
                    }
                }
            }
        });
        self.shutdown_txs.push(shutdown_tx);
        self.tasks.push(task);
        Ok(())
    }

    /// Layer 2 (UDP Beacons): listens on `bind_addr` (use port `0` in tests) and returns actual bound addr.
    pub async fn start_udp_listener(
        &mut self,
        bind_addr: SocketAddr,
    ) -> Result<SocketAddr, TransportError> {
        let raw_sock = Socket::new(Domain::IPV4, Type::DGRAM, Some(Protocol::UDP))?;
        raw_sock.set_reuse_address(true)?;
        raw_sock.set_broadcast(true)?;
        raw_sock.set_nonblocking(true)?;
        raw_sock.bind(&bind_addr.into())?;
        let std_sock: std::net::UdpSocket = raw_sock.into();
        let sock = UdpSocket::from_std(std_sock)?;
        let local_addr = sock.local_addr()?;

        let devices = self.devices.clone();
        let watch_tx = self.watch_tx.clone();
        let (shutdown_tx, mut shutdown_rx) = oneshot::channel();
        let task = tokio::spawn(async move {
            let mut buf = vec![0u8; 4096];
            loop {
                tokio::select! {
                    _ = &mut shutdown_rx => break,
                    recv = sock.recv_from(&mut buf) => {
                        let Ok((n, src)) = recv else { continue; };
                        let Ok(beacon) = serde_json::from_slice::<BeaconPayload>(&buf[..n]) else {
                            continue;
                        };
                        if beacon.magic != BEACON_MAGIC {
                            continue;
                        }
                        let dev = DiscoveredDevice {
                            device_id: beacon.device_id.clone(),
                            display_name: beacon.display_name,
                            ip: src.ip().to_string(),
                            control_port: beacon.control_port,
                            protocol: beacon.protocol,
                            security_mode: beacon.security_mode,
                            ping_ms: 1,
                            source: DiscoverySource::UdpBeacon,
                            last_seen_epoch_ms: now_epoch_ms(),
                            x25519_pub_hex: beacon.x25519_pub_hex,
                            mlkem768_commit_hex: beacon.mlkem768_commit_hex,
                        };
                        devices.write().await.insert(beacon.device_id, dev);
                        let mut list: Vec<_> = devices.read().await.values().cloned().collect();
                        list.sort_by_key(|d| d.ping_ms);
                        let _ = watch_tx.send(list);
                    }
                }
            }
        });
        self.shutdown_txs.push(shutdown_tx);
        self.tasks.push(task);
        Ok(local_addr)
    }

    /// Layer 3 (Bounded Subnet Scan): scans `/24` LAN subnets concurrently (max 32 probes, 350ms timeout)
    /// and queries `/api/info` on responsive hosts.
    pub async fn scan_subnets(&self, control_port: u16) -> Vec<DiscoveredDevice> {
        let sem = Arc::new(Semaphore::new(32));
        let mut handles = Vec::new();
        let local_ips = get_local_lan_ips();

        for ip_str in local_ips {
            let Ok(v4) = ip_str.parse::<Ipv4Addr>() else {
                continue;
            };
            if v4.is_loopback() {
                continue;
            }
            let octets = v4.octets();
            for host in 1u8..=254 {
                if host == octets[3] {
                    continue;
                }
                let target = SocketAddr::new(
                    IpAddr::V4(Ipv4Addr::new(octets[0], octets[1], octets[2], host)),
                    control_port,
                );
                let sem = sem.clone();
                handles.push(tokio::spawn(async move {
                    let Ok(_permit) = sem.acquire().await else {
                        return None;
                    };
                    let start = std::time::Instant::now();
                    let tcp = tokio::time::timeout(
                        Duration::from_millis(350),
                        TcpStream::connect(target),
                    )
                    .await
                    .ok()?
                    .ok()?;
                    drop(tcp);
                    let ping_ms = start.elapsed().as_millis().max(1) as u32;
                    let client = ControlClient::new(target, None);
                    let info =
                        tokio::time::timeout(Duration::from_millis(1200), client.fetch_info())
                            .await
                            .ok()?
                            .ok()?;
                    Some(DiscoveredDevice {
                        device_id: info.peer_id,
                        display_name: info.display_name,
                        ip: target.ip().to_string(),
                        control_port: info.control_port,
                        protocol: info.protocol,
                        security_mode: info.security_mode,
                        ping_ms,
                        source: DiscoverySource::SubnetScan,
                        last_seen_epoch_ms: now_epoch_ms(),
                        x25519_pub_hex: info.x25519_pub_hex,
                        mlkem768_commit_hex: info.mlkem768_commit_hex,
                    })
                }));
            }
        }

        let mut found = Vec::new();
        for h in handles {
            if let Ok(Some(dev)) = h.await {
                self.devices
                    .write()
                    .await
                    .insert(dev.device_id.clone(), dev.clone());
                found.push(dev);
            }
        }
        if !found.is_empty() {
            self.emit_snapshot().await;
        }
        found
    }

    /// Starts a periodic stale-device sweeper removing entries unseen for `max_age`.
    pub fn start_stale_sweeper(&mut self, max_age: Duration) {
        let devices = self.devices.clone();
        let watch_tx = self.watch_tx.clone();
        let (shutdown_tx, mut shutdown_rx) = oneshot::channel();
        let max_age_ms = max_age.as_millis() as u64;
        let task = tokio::spawn(async move {
            let mut ticker = tokio::time::interval(Duration::from_secs(3));
            loop {
                tokio::select! {
                    _ = &mut shutdown_rx => break,
                    _ = ticker.tick() => {
                        let cutoff = now_epoch_ms().saturating_sub(max_age_ms);
                        let mut map = devices.write().await;
                        let before = map.len();
                        map.retain(|_, d| d.last_seen_epoch_ms >= cutoff);
                        if map.len() != before {
                            let mut list: Vec<_> = map.values().cloned().collect();
                            list.sort_by_key(|d| d.ping_ms);
                            drop(map);
                            let _ = watch_tx.send(list);
                        }
                    }
                }
            }
        });
        self.shutdown_txs.push(shutdown_tx);
        self.tasks.push(task);
    }

    /// Stops all discovery background tasks and shuts down mDNS.
    pub async fn shutdown(&mut self) {
        for tx in self.shutdown_txs.drain(..) {
            let _ = tx.send(());
        }
        for task in self.tasks.drain(..) {
            let _ = task.await;
        }
        if let Some(daemon) = self.mdns.take() {
            let _ = daemon.shutdown();
        }
    }
}
