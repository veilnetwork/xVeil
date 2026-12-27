//! One mesh identity with isolated, authorized xVeil TCP sessions.
//! No host-side service lookup, TUN device or operating system routes.
mod policy;
use ed25519_dalek::SigningKey;
use policy::{Session, isolated_config};

use smoltcp::{
    iface::{Config, Interface, PollIngressSingleResult, SocketSet},
    phy::{self, Device, DeviceCapabilities, Medium},
    socket::tcp,
    time::Instant,
    wire::{HardwareAddress, IpAddress, IpCidr},
};
use std::{
    collections::HashMap,
    io,
    net::Ipv6Addr,
    sync::{Arc, Mutex},
    time::Duration,
};

use tokio::{net::TcpStream, sync::mpsc};

use yggdrasil::{address::addr_for_key, core::Core, ipv6rwc::ReadWriteCloser};

#[cfg(feature = "stand-probe")]
#[derive(Default)]
struct PacketCounts {
    submitted: std::sync::atomic::AtomicUsize,
    accepted: std::sync::atomic::AtomicUsize,
}

struct Packets {
    #[cfg(feature = "stand-probe")]
    counts: Arc<PacketCounts>,
    session: Option<Session>,
    incoming: mpsc::Receiver<Vec<u8>>,
    ready: Option<Vec<u8>>,
    outgoing: Vec<Vec<u8>>,
}
struct Packet(Vec<u8>);
struct Queue<'a>(&'a mut Vec<Vec<u8>>);
impl phy::RxToken for Packet {
    fn consume<R, F: FnOnce(&[u8]) -> R>(self, f: F) -> R {
        f(&self.0)
    }
}
impl phy::TxToken for Queue<'_> {
    fn consume<R, F: FnOnce(&mut [u8]) -> R>(self, len: usize, f: F) -> R {
        let mut bytes = vec![0; len];
        let result = f(&mut bytes);
        self.0.push(bytes);
        result
    }
}
impl Device for Packets {
    type RxToken<'a> = Packet;
    type TxToken<'a> = Queue<'a>;
    fn capabilities(&self) -> DeviceCapabilities {
        let mut c = DeviceCapabilities::default();
        c.medium = Medium::Ip;
        c.max_transmission_unit = 4096;
        c
    }
    fn receive(&mut self, _: Instant) -> Option<(Packet, Queue<'_>)> {
        let session = self.session?;
        let packet = self
            .ready
            .take()
            .or_else(|| self.incoming.try_recv().ok())?;
        if !session.permits(&packet, true) {
            return None;
        }
        #[cfg(feature = "stand-probe")]
        self.counts
            .accepted
            .fetch_add(1, std::sync::atomic::Ordering::Relaxed);
        Some((Packet(packet), Queue(&mut self.outgoing)))
    }
    fn transmit(&mut self, _: Instant) -> Option<Queue<'_>> {
        Some(Queue(&mut self.outgoing))
    }
}

// A slow or unreachable neighbour must never stall packet delivery for
// another one. Limit memory and let TCP recover lost packets by retransmission.
pub const MAX_PEERS: usize = 32;

const IDLE_PATH_ATTEMPTS: u8 = 12;
const IDLE_PATH_INTERVAL: Duration = Duration::from_secs(3);

// A passive adapter cannot initiate a new TCP handshake. Keep its early
// checks fast, then spread the remaining budget over a longer peer outage.
fn passive_path_interval(remaining: u8) -> Duration {
    if remaining <= IDLE_PATH_ATTEMPTS / 2 {
        IDLE_PATH_INTERVAL * 2
    } else {
        IDLE_PATH_INTERVAL
    }
}

// Veil 0.12.14 sends one framed hello before waiting for a response.
// veil_proto::header::HEADER_SIZE + veil_session::handshake::MAX_HANDSHAKE_FRAME_BODY.
const MAX_PREFACE: usize = 24 + 64 * 1024;

type Routes = Arc<Mutex<HashMap<Ipv6Addr, mpsc::Sender<Vec<u8>>>>>;

pub struct Node {
    core: Arc<Core>,
    ip: Arc<ReadWriteCloser>,
    routes: Routes,
    #[cfg(feature = "stand-probe")]
    last_path: Mutex<Option<Vec<u64>>>,
    #[cfg(feature = "stand-probe")]
    counts: Arc<PacketCounts>,
    uplink: Option<[u8; 32]>,
    uplink_uri: Option<String>,
    active_pin: Arc<Mutex<Option<[u8; 32]>>>,
    reader: tokio::task::JoinHandle<()>,
}

pub struct Peer {
    peer: Ipv6Addr,
    link_key: [u8; 32],
    routed_pin: Option<Arc<Mutex<Option<[u8; 32]>>>>,
    core: Arc<Core>,
    ip: Arc<ReadWriteCloser>,
    packets: Packets,
    interface: Interface,
    sent: usize,
    // Only an established routed connection can arm idle path recovery.
    recover_path: bool,
    replacement: Option<tcp::Socket<'static>>,
}

impl Node {
    pub async fn new(key: SigningKey) -> Self {
        let core = Core::new(key, isolated_config());
        core.init_links().await;
        core.start().await;
        let ip = ReadWriteCloser::new(core.clone(), core.mtu(), None);
        core.set_path_notify(ip.clone());
        let routes: Routes = Arc::default();
        let table = routes.clone();
        let source = ip.clone();
        let reader = tokio::spawn(async move {
            let mut buf = vec![0; 65536];
            while let Ok(packet) = source.read(&mut buf).await {
                let Ok(ip) = smoltcp::wire::Ipv6Packet::new_checked(packet) else {
                    continue;
                };
                if ip.version() != 6 || packet.len() > 4096 {
                    continue;
                }
                // ReadWriteCloser validates the source against its mesh key.
                // This only selects the queue. Session still checks the exact
                // addresses, direction, protocol and TCP port before smoltcp.
                if let Some(tx) = table.lock().unwrap().get(&ip.src_addr()) {
                    if let Ok(slot) = tx.try_reserve() {
                        slot.send(packet.to_vec());
                    }
                }
            }
        });
        Self {
            core,
            ip,
            routes,
            #[cfg(feature = "stand-probe")]
            last_path: Mutex::default(),
            #[cfg(feature = "stand-probe")]
            counts: Arc::default(),
            reader,
            uplink: None,
            uplink_uri: None,
            active_pin: Arc::default(),
        }
    }

    pub fn address_for(key: &[u8; 32]) -> Ipv6Addr {
        Ipv6Addr::from(addr_for_key(key).0)
    }

    pub fn address(&self) -> Ipv6Addr {
        Ipv6Addr::from(self.core.address().0)
    }

    pub fn authorize(&self, link_key: [u8; 32]) -> io::Result<Peer> {
        let addr = self.address();
        let peer = Self::address_for(&link_key);
        if peer == addr || ed25519_dalek::VerifyingKey::from_bytes(&link_key).is_err() {
            return Err(io::ErrorKind::InvalidInput.into());
        }
        self.reserve(peer, link_key)
    }

    /// BEP 5 advertises an endpoint only. Read a bounded signed greeting
    /// without writing any application data or identity to an unknown host.
    /// The actual link is always a separate normal key-pinned handshake.
    pub async fn announced_key(addr: std::net::SocketAddrV4) -> io::Result<[u8; 32]> {
        use tokio::io::AsyncReadExt;
        let ip = addr.ip();
        if addr.port() < 1024
            || ip.is_private()
            || ip.is_loopback()
            || ip.is_link_local()
            || ip.is_documentation()
            || ip.octets()[0] == 0
            || ip.octets()[0] >= 224
            || matches!(
                ip.octets(),
                [100, 64..=127, _, _] | [198, 18..=19, _, _] | [192, 0, 0, _] | [192, 88, 99, _]
            )
        {
            return Err(io::ErrorKind::InvalidInput.into());
        }
        tokio::time::timeout(Duration::from_secs(3), async {
            let mut socket = TcpStream::connect(addr).await?;
            let mut buf = [0u8; 1024];
            socket.read_exact(&mut buf[..6]).await?;
            let end = 6 + usize::from(u16::from_be_bytes([buf[4], buf[5]]));
            if &buf[..4] != b"meta" || !(70..=buf.len()).contains(&end) {
                return Err(io::ErrorKind::InvalidData.into());
            }
            socket.read_exact(&mut buf[6..end]).await?;
            Self::greeting_key(&buf[..end])
        })
        .await?
    }

    fn greeting_key(mut bytes: &[u8]) -> io::Result<[u8; 32]> {
        let meta = yggdrasil::version::Metadata::decode(&mut bytes, &[])
            .map_err(|_| io::ErrorKind::InvalidData)?;
        if !meta.check() || !bytes.is_empty() {
            return Err(io::ErrorKind::InvalidData.into());
        }
        Ok(meta.public_key)
    }

    /// The uplink is provisioned by the application, never by an offer.
    /// Its key authenticates a routing neighbour, not an xVeil session.
    pub async fn join_uplink(&mut self, spec: &str) -> io::Result<()> {
        let invalid = io::ErrorKind::InvalidInput;
        let (addr, pin) = spec.split_once('#').ok_or(invalid)?;
        let addr = addr
            .parse::<std::net::SocketAddrV4>()
            .map_err(|_| invalid)?;
        if addr.port() == 0
            || addr.ip().is_unspecified()
            || addr.ip().is_multicast()
            || addr.ip().is_broadcast()
            || pin.len() != 64
            || !pin.bytes().all(|b| b.is_ascii_hexdigit())
        {
            return Err(invalid.into());
        }
        let mut key = [0; 32];
        for (i, byte) in key.iter_mut().enumerate() {
            *byte = u8::from_str_radix(&pin[i * 2..i * 2 + 2], 16).map_err(|_| invalid)?;
        }
        let verifying = ed25519_dalek::VerifyingKey::from_bytes(&key).map_err(|_| invalid)?;
        if verifying.is_weak() || Self::address_for(&key) == self.address() {
            return Err(invalid.into());
        }
        if self
            .routes
            .lock()
            .unwrap()
            .contains_key(&Self::address_for(&key))
        {
            return Err(invalid.into());
        }
        let uri = format!("tcp://{addr}?key={pin}&maxbackoff=20s");
        if let Some(old) = &self.uplink_uri {
            if old == &uri {
                return self.retry_uplink().await;
            }
            if self.uplink_connected().await {
                return Err(io::ErrorKind::AlreadyExists.into());
            }
            // Tear down the old reconnect loop before admitting a new neighbour.
            self.core.remove_peer(old).await.map_err(io::Error::other)?;
            self.uplink_uri = None;
            self.uplink = None;
            *self.active_pin.lock().unwrap() = None;
        }
        if !self.core.get_peer_keys().await.is_empty() {
            return Err(io::ErrorKind::WouldBlock.into());
        }
        // The neighbour can recover without a local OS network change.
        // Keep exponential retries, but avoid the upstream 4096 s ceiling
        // for the single pinned uplink while the profile is running.
        self.core.add_peer(&uri).await.map_err(io::Error::other)?;
        self.uplink_uri = Some(uri);
        *self.active_pin.lock().unwrap() = Some(key);
        self.uplink = Some(key);
        Ok(())
    }

    /// Wake the existing pinned neighbour's reconnect loop after a local
    /// network change. Do not add a peer or disturb an established link.
    pub async fn retry_uplink(&self) -> io::Result<()> {
        if self.uplink.is_none() {
            return Err(io::ErrorKind::NotConnected.into());
        }
        self.core.retry_peers_now().await;
        Ok(())
    }

    pub async fn uplink_connected(&self) -> bool {
        let Some(key) = self.uplink else {
            return false;
        };
        self.core.get_peer_keys().await.contains(&key)
    }

    /// Restart stand only. Report aggregate state for its single approved
    /// peer, never keys, packet bytes, addresses or the neighbour's traffic.
    #[cfg(feature = "stand-probe")]
    async fn probe_peer(&self) -> io::Result<(Ipv6Addr, Option<Vec<u64>>)> {
        let addr = {
            let routes = self.routes.lock().map_err(|_| io::ErrorKind::Other)?;
            if routes.len() != 1 {
                return Err(io::ErrorKind::InvalidInput.into());
            }
            *routes.keys().next().unwrap()
        };
        let path = self
            .core
            .get_paths()
            .await
            .into_iter()
            .find(|entry| Self::address_for(&entry.key) == addr)
            .map(|entry| entry.path);
        Ok((addr, path))
    }

    // Both endpoints are leaves of the isolated uplink. Compare against
    // its actual ports, without logging coordinates or changing last_path.
    #[cfg(feature = "stand-probe")]
    pub async fn probe_slots(&self, local: u64, remote: u64) -> io::Result<&'static str> {
        let (_, path) = self.probe_peer().await?;
        if self.core.tree_coordinates().await != [local] {
            return Ok("local-mismatch");
        }
        Ok(match path {
            None => "absent",
            Some(p) if p == [remote] => "match",
            Some(_) => "remote-mismatch",
        })
    }

    #[cfg(feature = "stand-probe")]
    pub async fn probe(&self) -> io::Result<String> {
        let (addr, path) = self.probe_peer().await?;
        let depth = path.as_ref().map_or(0, Vec::len);
        // Inspect local routing state without sending a lookup or warming
        // the route. Report only the count, never the transformed key.
        let target = yggdrasil::address::Address(addr.octets()).get_key();
        let (_, targets) = self.core.count_lookup_targets(target).await;
        // Keep coordinates local. Compare to the last observed route even
        // across a gap in which the path was absent.
        let route = match path {
            None => "absent",
            Some(current) => {
                let mut last = self.last_path.lock().map_err(|_| io::ErrorKind::Other)?;
                let state = match last.as_ref() {
                    None => "first",
                    Some(previous) if previous == &current => "same",
                    Some(_) => "changed",
                };
                *last = Some(current);
                state
            }
        };
        let session = self
            .core
            .get_sessions()
            .await
            .into_iter()
            .find(|entry| Self::address_for(&entry.key) == addr);
        let summary = match session {
            Some(entry) => format!(
                "{route} {:.2} {} {}",
                entry.uptime_seconds, entry.bytes_sent, entry.bytes_recvd
            ),
            None => format!("{route} absent 0 0"),
        };
        use std::sync::atomic::Ordering::Relaxed;
        Ok(format!(
            "{summary} {} {} {targets} {depth}",
            self.counts.submitted.load(Relaxed),
            self.counts.accepted.load(Relaxed)
        ))
    }

    pub fn authorize_mesh(&self, peer: Ipv6Addr) -> io::Result<Peer> {
        let key = self.uplink.ok_or(io::ErrorKind::NotConnected)?;
        if peer.octets()[0] != 2 || peer == self.address() || peer == Self::address_for(&key) {
            return Err(io::ErrorKind::InvalidInput.into());
        }
        self.reserve(peer, key)
    }

    /// The caller must abort and join the corresponding pump first.
    pub fn release_mesh(&self, peer: Ipv6Addr) {
        if self.uplink.is_some() {
            self.routes.lock().unwrap().remove(&peer);
        }
    }

    fn reserve(&self, peer: Ipv6Addr, link_key: [u8; 32]) -> io::Result<Peer> {
        let addr = self.address();
        let (tx, incoming) = mpsc::channel(128);
        let mut routes = self.routes.lock().unwrap();
        if routes.contains_key(&peer) {
            return Err(io::ErrorKind::AlreadyExists.into());
        }
        if routes.len() >= MAX_PEERS {
            return Err(io::ErrorKind::OutOfMemory.into());
        }
        routes.insert(peer, tx);
        drop(routes);
        let mut packets = Packets {
            #[cfg(feature = "stand-probe")]
            counts: self.counts.clone(),
            session: None,
            ready: None,
            incoming,
            outgoing: vec![],
        };
        let mut cfg = Config::new(HardwareAddress::Ip);
        cfg.random_seed = rand::random();
        let mut interface = Interface::new(cfg, &mut packets, Instant::now());
        interface.update_ip_addrs(|ips| ips.push(IpCidr::new(IpAddress::Ipv6(addr), 7)).unwrap());
        Ok(Peer {
            link_key,
            routed_pin: self.uplink.map(|_| self.active_pin.clone()),
            peer,
            core: self.core.clone(),
            ip: self.ip.clone(),
            packets,
            interface,
            sent: 0,
            recover_path: false,
            replacement: None,
        })
    }

    /// Reserve a queue only for the lifetime of an approved link. A failed
    /// dial must not keep retrying or exhaust the node's peer budget.
    pub async fn attach_local(
        &self,
        key: [u8; 32],
        port: u16,
        dial: bool,
        wait: Duration,
    ) -> io::Result<Peer> {
        let link = self.authorize(key)?;
        let result = if dial {
            match link.link_local(port).await {
                Err(e) => Err(io::Error::other(e)),
                Ok(()) => {
                    let connected = tokio::time::timeout(wait, async {
                        while !link.linked().await {
                            tokio::time::sleep(Duration::from_millis(20)).await;
                        }
                    })
                    .await;
                    if connected.is_ok() {
                        Ok(())
                    } else {
                        self.core
                            .remove_peer(&link.local_uri(port))
                            .await
                            .map_err(io::Error::other)?;
                        Err(io::ErrorKind::TimedOut.into())
                    }
                }
            }
        } else {
            link.listen_local(port).await.map_err(io::Error::other)
        };
        if let Err(err) = result {
            self.routes.lock().unwrap().remove(&link.peer);
            return Err(err);
        }
        Ok(link)
    }

    pub async fn close(self) -> Result<(), String> {
        self.reader.abort();
        let _ = self.reader.await;
        self.core.close().await.map_err(|e| e.to_string())
    }
}

// A cached mesh path can survive a change of uplink. Refresh only while
// a handshake or queued TCP data makes no progress, never for idle links.
#[derive(Default)]
struct PathRecovery {
    retry_at: Option<tokio::time::Instant>,
    attempts: u8,
}

impl PathRecovery {
    fn due(&mut self, now: tokio::time::Instant, waiting: bool, advanced: bool) -> bool {
        if !waiting || advanced {
            *self = Self::default();
        }
        if !waiting || self.attempts >= 3 {
            return false;
        }
        let deadline = self.retry_at.get_or_insert(now + Duration::from_secs(2));
        if now < *deadline {
            return false;
        }
        self.attempts += 1;
        *deadline = now + Duration::from_secs(3);
        true
    }
}

impl Peer {
    // Simulate a missed path notification. The node's original adapter
    // still receives all notifications and validates incoming packets.
    #[cfg(feature = "stand-probe")]
    pub fn cold_outbound_map(&mut self) {
        self.ip = ReadWriteCloser::new(self.core.clone(), self.core.mtu(), None);
    }

    pub fn sent(&self) -> usize {
        self.sent
    }

    pub async fn linked(&self) -> bool {
        let key = match &self.routed_pin {
            Some(pin) => *pin.lock().unwrap(),
            None => Some(self.link_key),
        };
        let Some(key) = key else { return false };
        self.core.get_peer_keys().await.contains(&key)
    }

    // Links checks the key= pin during the handshake in BOTH directions.
    // The global allowlist in Core is immutable, so each dynamically added
    // listener pins exactly its one approved key. Never expose a bare listen.
    fn local_uri(&self, port: u16) -> String {
        let pin: String = self.link_key.iter().map(|b| format!("{b:02x}")).collect();
        format!("tcp://[::1]:{port}?key={pin}")
    }

    pub async fn listen_local(&self, port: u16) -> Result<(), String> {
        self.core.listen(&self.local_uri(port)).await
    }

    pub async fn link_local(&self, port: u16) -> Result<(), String> {
        self.core.add_peer(&self.local_uri(port)).await
    }

    // Neither end retransmits while waiting for the next local client or
    // remote SYN. Only query an already authorized peer with a missing path.
    // The owning worker task is cancelled and joined before revocation.
    async fn path_ready_or_request(&self) -> bool {
        if !self.linked().await {
            return false;
        }
        if self
            .core
            .get_paths()
            .await
            .iter()
            .any(|path| Node::address_for(&path.key) == self.peer)
        {
            return true;
        }
        let target = yggdrasil::address::Address(self.peer.octets()).get_key();
        self.core.force_lookup(target).await;
        false
    }

    /// Race the normal accept with bounded recovery after an established
    /// dial. Never initiate a service connection or delay the next client.
    pub async fn accept_local(&mut self, local: &tokio::net::TcpListener) -> io::Result<TcpStream> {
        if std::mem::take(&mut self.recover_path) {
            tokio::select! {
                biased;
                client = local.accept() => return client.map(|(stream, _)| stream),
                _ = async {
                    for _ in 0..IDLE_PATH_ATTEMPTS {
                        tokio::time::sleep(IDLE_PATH_INTERVAL).await;
                        if self.path_ready_or_request().await {
                            break;
                        }
                    }
                } => {}
            }
        }
        local.accept().await.map(|(stream, _)| stream)
    }

    async fn wait_for_packet(&mut self, attempts: &mut u8) -> Option<Vec<u8>> {
        while *attempts > 0 {
            tokio::select! {
                packet = self.packets.incoming.recv() => return packet,
                _ = tokio::time::sleep(passive_path_interval(*attempts)) => {}
            }
            *attempts -= 1;
            if self.path_ready_or_request().await {
                break;
            }
        }
        *attempts = 0;
        self.packets.incoming.recv().await
    }

    fn new_socket() -> tcp::Socket<'static> {
        let buffer = || tcp::SocketBuffer::new(vec![0; 256 * 1024]);
        let mut tcp = tcp::Socket::new(buffer(), buffer());
        // Veil multiplexes small call packets on this stream. Match the
        // loopback socket so a pending ACK cannot hold the next audio frame.
        tcp.set_nagle_enabled(false);
        tcp.set_timeout(Some(smoltcp::time::Duration::from_secs(30)));
        tcp.set_keep_alive(Some(smoltcp::time::Duration::from_secs(8)));
        tcp
    }

    /// Dialers supply an already accepted local socket. For listeners the
    /// host connection is deferred until the authorized mesh TCP handshake.
    pub async fn pump(
        &mut self,
        stream: impl Future<Output = io::Result<TcpStream>>,
        peer: Option<Ipv6Addr>,
        port: u16,
    ) -> io::Result<()> {
        let local = Ipv6Addr::from(self.core.address().0);
        let local_port = if let Some(remote) = peer {
            if remote != self.peer {
                return Err(io::ErrorKind::PermissionDenied.into());
            }
            // A restarted worker must not reuse the previous TCP tuple while
            // the other end still has the old connection open.
            let ephemeral = 49152 | (rand::random::<u16>() & 0x3fff);
            if ephemeral == port {
                ephemeral ^ 1
            } else {
                ephemeral
            }
        } else {
            port
        };
        let session = Session::new(local, self.peer, local_port, peer.map(|_| port))
            .ok_or(io::ErrorKind::InvalidInput)?;
        // A cancelled pump may have been awaiting a write.
        self.packets.outgoing.clear();
        self.packets.session = Some(session);
        let mut pending = Some(stream);
        let mut stream = None;
        let mut preface = Vec::new();
        let mut tcp = match self.replacement.take() {
            Some(socket)
                if peer.is_none() && socket.local_endpoint().is_some_and(|e| e.port == port) =>
            {
                socket
            }
            _ => Self::new_socket(),
        };
        if let Some(remote) = peer {
            tcp.connect(self.interface.context(), (remote, port), local_port)
                .map_err(io::Error::other)?;
            let client = pending.take().unwrap().await?;
            client.set_nodelay(true)?;
            stream = Some(client);
            // Leave room to observe EOF even for the largest valid hello.
            preface.reserve_exact(MAX_PREFACE + 1);
        } else if !tcp.is_open() {
            tcp.listen(port).map_err(io::Error::other)?;
        }
        let mut sockets = SocketSet::new(vec![]);
        let mut handle = sockets.add(tcp);
        let mut candidate = None;
        #[cfg(feature = "stand-probe")]
        let mut reported_idle = false;
        let mut attempts = if std::mem::take(&mut self.recover_path) && peer.is_none() {
            IDLE_PATH_ATTEMPTS
        } else {
            0
        };
        let routed = Node::address_for(&self.link_key) != self.peer;
        let mut recovery = PathRecovery::default();
        let mut next_check = tokio::time::Instant::now() + Duration::from_secs(1);
        loop {
            // A passive listener has no retransmission timers. Sleep until
            // this particular peer has data instead of polling every peer.
            if sockets.get::<tcp::Socket>(handle).state() == tcp::State::Listen {
                self.packets.ready = self.wait_for_packet(&mut attempts).await;
                if self.packets.ready.is_none() {
                    return Ok(());
                }
            }
            if stream.is_some() && tokio::time::Instant::now() >= next_check {
                // A direct mesh link can disappear without a TCP FIN (peer
                // lock or process death). Release only its local Veil stream.
                if !self.linked().await {
                    return Ok(());
                }
                next_check = tokio::time::Instant::now() + Duration::from_secs(1);
            }
            // A local Veil handshake can expire before the mesh connects.
            // Read just the initial bytes so EOF retires that attempt without
            // ever sending its stale hello or blocking the next local client.
            if let Some(client) = &stream
                && peer.is_some()
                && sockets.get::<tcp::Socket>(handle).state() == tcp::State::SynSent
            {
                loop {
                    match client.try_read_buf(&mut preface) {
                        Ok(0) => return Ok(()),
                        // Retire only this local caller. Never forward a
                        // partial oversized preface or stall the next dial.
                        Ok(_) if preface.len() > MAX_PREFACE => return Ok(()),
                        Ok(_) => {}
                        Err(e) if e.kind() == io::ErrorKind::WouldBlock => break,
                        Err(e) => return Err(e),
                    }
                }
            }
            // Leave a SYN queued behind a reset for the next listener.
            // Draining both with the closed socket would reject the retry.
            let queued = sockets.get::<tcp::Socket>(handle).send_queue();
            let now = Instant::now();
            while sockets.get::<tcp::Socket>(handle).is_open() {
                // Only allocate a second socket on a new SYN from this
                // authorized peer. The established socket stays first in
                // dispatch order. smoltcp still validates both handshakes.
                if peer.is_none()
                    && candidate.is_none()
                    && (stream.is_some()
                        || sockets.get::<tcp::Socket>(handle).state() == tcp::State::SynReceived)
                {
                    if self.packets.ready.is_none() {
                        self.packets.ready = self.packets.incoming.try_recv().ok();
                    }
                    let Some(packet) = self.packets.ready.as_deref() else {
                        break;
                    };
                    let active = sockets.get::<tcp::Socket>(handle).remote_endpoint();
                    if active.is_some_and(|e| session.new_syn(packet, e.port)) {
                        let mut listener = Self::new_socket();
                        listener.listen(port).map_err(io::Error::other)?;
                        // Do not pin the only replacement slot indefinitely
                        // if an unfinished attempt disappears as well.
                        candidate = Some((sockets.add(listener), now));
                    }
                }
                if self
                    .interface
                    .poll_ingress_single(now, &mut self.packets, &mut sockets)
                    == PollIngressSingleResult::None
                {
                    break;
                }
                // A local caller can expire before its final ACK. Only
                // retire a half-open handshake once smoltcp has validated
                // a fresh SYN. A live bridge still requires application data.
                if let Some((next, _)) = candidate
                    && stream.is_none()
                    && sockets.get::<tcp::Socket>(handle).state() == tcp::State::SynReceived
                    && sockets.get::<tcp::Socket>(next).state() == tcp::State::SynReceived
                {
                    sockets.remove(handle);
                    handle = next;
                    candidate = None;
                }
                // A cancelled replacement and the next SYN can arrive in
                // one batch. Retire the closed slot before the next packet.
                if let Some((next, _)) = candidate
                    && !sockets.get::<tcp::Socket>(next).is_open()
                {
                    break;
                }
            }
            self.interface
                .poll_egress(now, &mut self.packets, &mut sockets);
            for bytes in self.packets.outgoing.drain(..) {
                if !session.permits(&bytes, false) {
                    continue;
                }
                self.ip.write(&bytes).await.map_err(io::Error::other)?;
                #[cfg(feature = "stand-probe")]
                self.packets
                    .counts
                    .submitted
                    .fetch_add(1, std::sync::atomic::Ordering::Relaxed);
                self.sent += bytes.len();
            }
            if let Some((next, started)) = candidate {
                let socket = sockets.get::<tcp::Socket>(next);
                // A SYN alone cannot evict a live session. Wait for data
                // from the new connection before retiring the old bridge.
                if socket.state() == tcp::State::Established && socket.can_recv() {
                    let smoltcp::socket::Socket::Tcp(socket) = sockets.remove(next);
                    self.replacement = Some(socket);
                    return Ok(());
                }
                #[cfg(feature = "stand-probe")]
                if !reported_idle && socket.state() == tcp::State::Established {
                    eprintln!("REPLACEMENT IDLE");
                    reported_idle = true;
                }
                if now - started >= smoltcp::time::Duration::from_secs(10)
                    || !matches!(
                        socket.state(),
                        tcp::State::SynReceived | tcp::State::Established
                    )
                {
                    sockets.remove(next);
                    candidate = None;
                }
            }
            let tcp = sockets.get_mut::<tcp::Socket>(handle);
            if !tcp.is_open() {
                return Ok(());
            }
            if routed {
                if peer.is_some() && tcp.state() == tcp::State::Established {
                    self.recover_path = true;
                }
                let pending = tcp.send_queue();
                let waiting = pending != 0
                    || matches!(tcp.state(), tcp::State::SynSent | tcp::State::SynReceived);
                if recovery.due(tokio::time::Instant::now(), waiting, pending < queued) {
                    // A route may already exist without a matching IPv6
                    // mapping in the adapter after an uplink restart.
                    if tcp.state() == tcp::State::SynSent
                        && let Some(path) = self
                            .core
                            .get_paths()
                            .await
                            .into_iter()
                            .find(|path| Node::address_for(&path.key) == self.peer)
                    {
                        self.ip.update_key(path.key).await;
                    }
                    // The address comes from the approved peer record. Neither
                    // the local service nor the packet filter changes here.
                    let target = yggdrasil::address::Address(self.peer.octets()).get_key();
                    self.core.force_lookup(target).await;
                }
            }
            // A system peer dials the advertised port over the mesh. Only
            // open the host-side connection after that handshake completes.
            if stream.is_none() && tcp.may_send() {
                match pending.take().ok_or(io::ErrorKind::NotConnected)?.await {
                    Ok(local) => {
                        local.set_nodelay(true)?;
                        self.recover_path = peer.is_none() && routed;
                        stream = Some(local);
                    }
                    Err(e) if e.kind() == io::ErrorKind::ConnectionRefused => {
                        tcp.abort();
                        continue;
                    }
                    Err(e) => return Err(e),
                }
            }
            if tcp.state() == tcp::State::CloseWait && !tcp.may_recv() {
                tcp.abort();
            }
            if tcp.can_send() && !preface.is_empty() {
                let n = tcp.send_slice(&preface).map_err(io::Error::other)?;
                preface.drain(..n);
            }
            if tcp.can_send() && preface.is_empty() {
                if preface.capacity() != 0 {
                    preface = Vec::new();
                }
                let stream = stream.as_ref().ok_or(io::ErrorKind::NotConnected)?;
                let result = tcp
                    .send(|dst| {
                        let r = stream.try_read(dst);
                        (*r.as_ref().unwrap_or(&0), r)
                    })
                    .unwrap();
                match result {
                    Ok(0) => {
                        tcp.abort();
                        continue;
                    }
                    Err(e) if e.kind() != io::ErrorKind::WouldBlock => return Err(e),
                    _ => {}
                }
            }
            if tcp.can_recv() {
                let stream = stream.as_ref().ok_or(io::ErrorKind::NotConnected)?;
                let result = tcp
                    .recv(|src| {
                        let r = stream.try_write(src);
                        (*r.as_ref().unwrap_or(&0), r)
                    })
                    .unwrap();
                if let Err(e) = result
                    && e.kind() != io::ErrorKind::WouldBlock
                {
                    return Err(e);
                }
            }
            tokio::time::sleep(Duration::from_millis(1)).await;
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use rand::rngs::OsRng;
    use tokio::{net::TcpListener, time::timeout};

    #[tokio::test]
    async fn failed_setup_releases_its_queue_without_affecting_other_peers() {
        let node = Node::new(SigningKey::generate(&mut OsRng)).await;
        let key = || SigningKey::generate(&mut OsRng).verifying_key().to_bytes();
        let held = node.authorize(key()).unwrap();
        let retry = key();
        let socket = TcpListener::bind((Ipv6Addr::LOCALHOST, 0)).await.unwrap();
        let port = socket.local_addr().unwrap().port();
        assert!(
            node.attach_local(retry, port, false, Duration::ZERO)
                .await
                .is_err()
        );
        assert!(
            matches!(node.attach_local(retry,port,true,Duration::from_millis(60)).await,
            Err(e) if e.kind()==io::ErrorKind::TimedOut)
        );
        assert_eq!(node.routes.lock().unwrap().len(), 1);
        assert!(node.routes.lock().unwrap().contains_key(&held.peer));
        drop(socket);
        let _listener = node
            .attach_local(retry, port, false, Duration::ZERO)
            .await
            .unwrap();
        let mut others = vec![];
        for _ in 2..MAX_PEERS {
            others.push(node.authorize(key()).unwrap());
        }
        assert!(node.authorize(key()).is_err());
        node.close().await.unwrap();
    }

    #[test]
    fn dht_requires_a_complete_authenticated_yggdrasil_greeting() {
        let key = SigningKey::generate(&mut OsRng);
        let pin = key.verifying_key().to_bytes();
        let mut bytes = yggdrasil::version::Metadata::new(pin, 0).encode(&key, &[]);
        assert_eq!(Node::greeting_key(&bytes).unwrap(), pin);
        bytes.push(0);
        assert!(Node::greeting_key(&bytes).is_err());
        bytes.pop();
        *bytes.last_mut().unwrap() ^= 1;
        assert!(Node::greeting_key(&bytes).is_err());
    }

    #[tokio::test]
    async fn no_private_announced_neighbours() {
        for ip in [
            "127.0.0.1",
            "169.254.169.254",
            "10.0.0.2",
            "100.65.1.1",
            "192.0.2.1",
            "192.168.10.1",
            "224.0.0.1",
        ] {
            let addr = std::net::SocketAddrV4::new(ip.parse().unwrap(), 19999);
            assert_eq!(
                Node::announced_key(addr).await.unwrap_err().kind(),
                io::ErrorKind::InvalidInput
            );
        }
    }

    #[tokio::test]
    async fn routed_peer_tracks_the_new_pin_after_a_failed_uplink() {
        let mut node = Node::new(SigningKey::generate(&mut OsRng)).await;
        let addr = std::net::Ipv4Addr::LOCALHOST;
        let held = TcpListener::bind((addr, 0)).await.unwrap();
        let spec = |key: [u8; 32]| {
            let pin: String = key.iter().map(|b| format!("{b:02x}")).collect();
            format!("{}#{pin}", held.local_addr().unwrap())
        };
        let key = || SigningKey::generate(&mut OsRng).verifying_key().to_bytes();
        let (first, second, contact) = (key(), key(), key());
        node.join_uplink(&spec(first)).await.unwrap();
        let route = node.authorize_mesh(Node::address_for(&contact)).unwrap();
        assert!(node.join_uplink(&spec(contact)).await.is_err());
        assert_eq!(node.uplink, Some(first));
        node.join_uplink(&spec(second)).await.unwrap();
        assert_eq!(
            *route.routed_pin.as_ref().unwrap().lock().unwrap(),
            Some(second)
        );
        assert!(node.authorize_mesh(Node::address_for(&second)).is_err());
        assert_eq!(node.routes.lock().unwrap().len(), 1);
        node.close().await.unwrap();
    }

    #[tokio::test]
    async fn routing_neighbour_gets_no_application_access() {
        let mut node = Node::new(SigningKey::generate(&mut OsRng)).await;
        let key = SigningKey::generate(&mut OsRng).verifying_key().to_bytes();
        let other = "201::2".parse().unwrap();
        assert!(node.authorize_mesh(other).is_err());
        for spec in [
            "127.0.0.1:1234",
            "localhost:1234#pin",
            "127.0.0.1:1234#bad",
            &format!("127.0.0.1:1234#{}", "00".repeat(32)),
        ] {
            assert!(node.join_uplink(spec).await.is_err());
        }
        node.uplink = Some(key);
        for addr in [
            "::1",
            "::ffff:192.168.1.1",
            "fd00::1",
            "fe80::1",
            "300::1",
            "2001:db8::1",
        ] {
            assert!(node.authorize_mesh(addr.parse().unwrap()).is_err());
        }
        assert!(node.authorize_mesh(node.address()).is_err());
        assert!(node.authorize_mesh(Node::address_for(&key)).is_err());
        assert!(node.routes.lock().unwrap().is_empty());
        let _approved = node.authorize_mesh(other).unwrap();
        assert!(node.authorize_mesh(other).is_err());
        node.close().await.unwrap();
    }

    #[tokio::test]
    async fn concurrent_listeners_each_accept_only_their_own_pinned_key() {
        let local = Node::new(SigningKey::generate(&mut OsRng)).await;
        let one = Node::new(SigningKey::generate(&mut OsRng)).await;
        let two = Node::new(SigningKey::generate(&mut OsRng)).await;
        let first = local.authorize(*one.core.public_key()).unwrap();
        let second = local.authorize(*two.core.public_key()).unwrap();
        assert!(local.authorize(*one.core.public_key()).is_err());
        assert!(local.authorize(*local.core.public_key()).is_err());
        let a = one.authorize(*local.core.public_key()).unwrap();
        let b = two.authorize(*local.core.public_key()).unwrap();
        async fn listen(peer: &Peer) -> u16 {
            let socket = TcpListener::bind((Ipv6Addr::LOCALHOST, 0)).await.unwrap();
            let port = socket.local_addr().unwrap().port();
            drop(socket);
            peer.listen_local(port).await.unwrap();
            port
        }
        let left = listen(&first).await;
        let right = listen(&second).await;
        // Both keys are approved on this node, only one per listener.
        b.link_local(left).await.unwrap();
        a.link_local(left).await.unwrap();
        timeout(Duration::from_secs(5), async {
            while !first.linked().await {
                tokio::time::sleep(Duration::from_millis(10)).await;
            }
        })
        .await
        .unwrap();
        tokio::time::sleep(Duration::from_millis(250)).await;
        assert!(!second.linked().await);
        assert!(!b.linked().await);
        two.core.remove_peer(&b.local_uri(left)).await.unwrap();
        b.link_local(right).await.unwrap();
        timeout(Duration::from_secs(5), async {
            while !second.linked().await {
                tokio::time::sleep(Duration::from_millis(10)).await;
            }
        })
        .await
        .unwrap();
        assert!(first.linked().await);
        tokio::try_join!(one.close(), two.close(), local.close()).unwrap();
    }

    #[test]
    fn passive_recovery_spreads_twelve_checks_without_extending_dial_retries() {
        let mut elapsed = Duration::ZERO;
        let checks: Vec<_> = (1..=IDLE_PATH_ATTEMPTS)
            .rev()
            .map(|remaining| {
                elapsed += passive_path_interval(remaining);
                elapsed.as_secs()
            })
            .collect();
        assert_eq!(checks, [3, 6, 9, 12, 15, 18, 24, 30, 36, 42, 48, 54]);
        assert_eq!(
            IDLE_PATH_INTERVAL * u32::from(IDLE_PATH_ATTEMPTS),
            Duration::from_secs(36)
        );
    }

    #[test]
    fn stalled_mesh_path_retries_are_bounded_and_reset_on_ack_or_idle() {
        let start = tokio::time::Instant::now();
        let mut recovery = PathRecovery::default();
        let mut due = |seconds, waiting, advanced| {
            recovery.due(start + Duration::from_secs(seconds), waiting, advanced)
        };
        assert!(!due(0, false, false));
        assert!(!due(10, true, false));
        assert!(!due(11, true, true));
        assert!(!due(12, true, false));
        assert!(due(13, true, false));
        assert!(!due(15, true, false));
        assert!(due(16, true, false));
        assert!(due(19, true, false));
        assert!(!due(30, true, false));
        assert!(!due(31, true, true));
        assert!(due(33, true, false));
        assert!(!due(40, false, false));
        assert!(!due(60, true, false));
        assert!(due(62, true, false));
    }

    #[tokio::test]
    async fn waiting_for_a_missing_path_never_holds_a_local_dial() {
        let node = Node::new(SigningKey::generate(&mut OsRng)).await;
        let remote = SigningKey::generate(&mut OsRng).verifying_key().to_bytes();
        let mut peer = node.authorize(remote).unwrap();
        let listener = TcpListener::bind((Ipv6Addr::LOCALHOST, 0)).await.unwrap();
        peer.recover_path = true;
        let caller = TcpStream::connect(listener.local_addr().unwrap())
            .await
            .unwrap();
        let accepted = timeout(Duration::from_millis(500), peer.accept_local(&listener))
            .await
            .unwrap()
            .unwrap();
        assert_eq!(accepted.peer_addr().unwrap(), caller.local_addr().unwrap());
        assert!(!peer.recover_path);
        assert_eq!(peer.sent(), 0);
        node.close().await.unwrap();
    }

    #[tokio::test]
    async fn unfinished_handshakes_do_not_block_a_fresh_dial() {
        use smoltcp::wire::TcpPacket;
        use tokio::io::{AsyncReadExt, AsyncWriteExt};
        let server = Node::new(SigningKey::generate(&mut OsRng)).await;
        let client = Node::new(SigningKey::generate(&mut OsRng)).await;
        let bind = || TcpListener::bind((Ipv6Addr::LOCALHOST, 0));
        let port = bind().await.unwrap().local_addr().unwrap().port();
        let wait = Duration::from_secs(5);
        let mut inbound = server
            .attach_local(*client.core.public_key(), port, false, wait)
            .await
            .unwrap();
        let mut outbound = client
            .attach_local(*server.core.public_key(), port, true, wait)
            .await
            .unwrap();
        let host = bind().await.unwrap();
        let endpoint = host.local_addr().unwrap();
        let remote = outbound.peer;
        // Let an actual dial reach the listener but lose the caller before
        // it can complete the handshake. Replay two such expired attempts
        // outside the ephemeral range so the next dial cannot collide.
        let _expired = TcpStream::connect(endpoint).await.unwrap();
        let (old, _) = host.accept().await.unwrap();
        let mut syn = tokio::select! {
            result = outbound.pump(async { Ok(old) }, Some(remote), 9000) => panic!("{result:?}"),
            packet = timeout(wait, inbound.packets.incoming.recv()) => packet.unwrap().unwrap(),
        };
        let queue = server.routes.lock().unwrap()[&inbound.peer].clone();
        for port in [40001, 40002] {
            let mut tcp = TcpPacket::new_unchecked(&mut syn[40..]);
            assert!(tcp.syn());
            tcp.set_src_port(port);
            tcp.fill_checksum(&inbound.peer.into(), &remote.into());
            queue.try_send(syn.clone()).unwrap();
        }
        let mut caller = TcpStream::connect(endpoint).await.unwrap();
        let (new, _) = host.accept().await.unwrap();
        caller.write_all(b"fresh").await.unwrap();
        let receive = async {
            let (mut service, _) = host.accept().await.unwrap();
            let mut bytes = [0; 5];
            service.read_exact(&mut bytes).await.unwrap();
            assert_eq!(&bytes, b"fresh");
        };
        tokio::select! {
            result = inbound.pump(TcpStream::connect(endpoint), None, 9000) => panic!("listener stopped: {result:?}"),
            result = outbound.pump(async { Ok(new) }, Some(remote), 9000) => panic!("dial stopped: {result:?}"),
            result = timeout(wait, receive) => result.unwrap(),
        }
        tokio::try_join!(server.close(), client.close()).unwrap();
    }

    #[tokio::test]
    async fn expired_dial_releases_the_next_client_even_with_a_buffered_hello() {
        use tokio::io::AsyncWriteExt;
        let node = Node::new(SigningKey::generate(&mut OsRng)).await;
        let remote = SigningKey::generate(&mut OsRng).verifying_key().to_bytes();
        let mut peer = node.authorize(remote).unwrap();
        let listener = TcpListener::bind((Ipv6Addr::LOCALHOST, 0)).await.unwrap();
        for size in [16 * 1024, MAX_PREFACE, MAX_PREFACE + 1, 5] {
            let mut caller = TcpStream::connect(listener.local_addr().unwrap())
                .await
                .unwrap();
            let (client, _) = listener.accept().await.unwrap();
            let sent = peer.sent();
            {
                let pump = peer.pump(async { Ok(client) }, Some(Node::address_for(&remote)), 9000);
                tokio::pin!(pump);
                let hello = vec![1; size];
                let write = caller.write_all(&hello);
                if size > MAX_PREFACE {
                    let (result, _) = timeout(Duration::from_secs(2), async {
                        tokio::join!(&mut pump, write)
                    })
                    .await
                    .unwrap();
                    result.unwrap();
                    continue;
                }
                tokio::select! {
                    result = write => result.unwrap(),
                    result = &mut pump => panic!("premature close: {result:?}"),
                }
                assert!(timeout(Duration::from_millis(40), &mut pump).await.is_err());
                caller.shutdown().await.unwrap();
                timeout(Duration::from_millis(500), pump)
                    .await
                    .unwrap()
                    .unwrap();
            }
            assert!(peer.sent() > sent);
        }
        node.close().await.unwrap();
    }

    #[tokio::test]
    async fn only_an_authorized_session_can_request_a_stream_and_close_releases_listener() {
        let local = SigningKey::generate(&mut OsRng);
        let remote = SigningKey::generate(&mut OsRng).verifying_key().to_bytes();
        let node = Node::new(local).await;
        let mut peer = node.authorize(remote).unwrap();
        let reserved = TcpListener::bind((Ipv6Addr::LOCALHOST, 0)).await.unwrap();
        let endpoint = reserved.local_addr().unwrap();
        drop(reserved);
        peer.listen_local(endpoint.port()).await.unwrap();
        assert!(TcpListener::bind(endpoint).await.is_err());
        let forbidden = || async { panic!("host stream requested without mesh handshake") };
        let err = peer
            .pump(forbidden(), Some(Ipv6Addr::LOCALHOST), 7001)
            .await
            .unwrap_err();
        assert_eq!(err.kind(), io::ErrorKind::PermissionDenied);
        assert!(
            timeout(
                Duration::from_millis(40),
                peer.pump(forbidden(), None, 7001)
            )
            .await
            .is_err()
        );
        assert_eq!(peer.sent(), 0);
        timeout(Duration::from_secs(3), node.close())
            .await
            .unwrap()
            .unwrap();
        timeout(Duration::from_secs(1), async {
            while TcpListener::bind(endpoint).await.is_err() {
                tokio::time::sleep(Duration::from_millis(10)).await;
            }
        })
        .await
        .expect("mesh listener still active");
    }
}
