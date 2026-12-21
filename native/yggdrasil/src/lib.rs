//! One authorized xVeil session over an isolated userspace IPv6 stack.
//! No host-side service lookup, TUN device or operating system routes.
mod policy;
use ed25519_dalek::SigningKey;
use policy::{Session, isolated_config};

use smoltcp::{
    iface::{Config, Interface, SocketSet},
    phy::{self, Device, DeviceCapabilities, Medium},
    socket::tcp,
    time::Instant,
    wire::{HardwareAddress, IpAddress, IpCidr},
};
use std::{io, net::Ipv6Addr, sync::Arc, time::Duration};

use tokio::{net::TcpStream, sync::mpsc};

use yggdrasil::{address::addr_for_key, core::Core, ipv6rwc::ReadWriteCloser};

struct Packets {
    session: Option<Session>,
    incoming: mpsc::Receiver<Vec<u8>>,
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
        let packet = self.incoming.try_recv().ok()?;
        if !session.permits(&packet, true) {
            return None;
        }
        Some((Packet(packet), Queue(&mut self.outgoing)))
    }
    fn transmit(&mut self, _: Instant) -> Option<Queue<'_>> {
        Some(Queue(&mut self.outgoing))
    }
}

pub struct Node {
    peer: Ipv6Addr,
    link_key: [u8; 32],
    core: Arc<Core>,
    ip: Arc<ReadWriteCloser>,
    packets: Packets,
    interface: Interface,
    reader: tokio::task::JoinHandle<()>,
    sent: usize,
}

impl Node {
    pub async fn new(key: SigningKey, peer_key: [u8; 32]) -> Self {
        let cfg = isolated_config(peer_key);
        let core = Core::new(key, cfg);
        core.init_links().await;
        core.start().await;
        let ip = ReadWriteCloser::new(core.clone(), core.mtu(), None);
        core.set_path_notify(ip.clone());
        let (tx, incoming) = mpsc::channel(128);
        let source = ip.clone();
        let reader = tokio::spawn(async move {
            let mut buf = vec![0; 65536];
            while let Ok(packet) = source.read(&mut buf).await {
                if tx.send(packet.to_vec()).await.is_err() {
                    break;
                }
            }
        });
        let mut packets = Packets {
            session: None,
            incoming,
            outgoing: vec![],
        };
        let mut cfg = Config::new(HardwareAddress::Ip);
        cfg.random_seed = rand::random();
        let mut interface = Interface::new(cfg, &mut packets, Instant::now());
        let addr = Ipv6Addr::from(core.address().0);
        interface.update_ip_addrs(|ips| ips.push(IpCidr::new(IpAddress::Ipv6(addr), 7)).unwrap());
        Self {
            link_key: peer_key,
            peer: Ipv6Addr::from(addr_for_key(&peer_key).0),
            core,
            ip,
            packets,
            interface,
            reader,
            sent: 0,
        }
    }

    pub fn address_for(key: &[u8; 32]) -> Ipv6Addr {
        Ipv6Addr::from(addr_for_key(key).0)
    }

    pub fn address(&self) -> Ipv6Addr {
        Ipv6Addr::from(self.core.address().0)
    }

    pub fn sent(&self) -> usize {
        self.sent
    }

    pub async fn linked(&self) -> bool {
        self.core.get_peer_keys().await.contains(&self.link_key)
    }

    // Only the local peering adapter can be selected here. The application
    // TCP session never supplies a host address or port to either method.
    pub async fn listen_local(&self, port: u16) -> Result<(), String> {
        self.core.listen(&format!("tcp://[::1]:{port}")).await
    }

    pub async fn link_local(&self, port: u16) -> Result<(), String> {
        let pin: String = self.link_key.iter().map(|b| format!("{b:02x}")).collect();
        self.core
            .add_peer(&format!("tcp://[::1]:{port}?key={pin}"))
            .await
    }

    pub async fn close(self) -> Result<(), String> {
        self.reader.abort();
        let _ = self.reader.await;
        self.core.close().await.map_err(|e| e.to_string())
    }

    /// The caller provides the local stream. The future is polled only
    /// after the authorized mesh TCP handshake completes.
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
            port.checked_add(1).ok_or(io::ErrorKind::InvalidInput)?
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
        let buffer = || tcp::SocketBuffer::new(vec![0; 256 * 1024]);
        let mut tcp = tcp::Socket::new(buffer(), buffer());
        if let Some(remote) = peer {
            tcp.connect(self.interface.context(), (remote, port), local_port)
                .map_err(io::Error::other)?;
        } else {
            tcp.listen(port).map_err(io::Error::other)?;
        }
        let mut sockets = SocketSet::new(vec![]);
        let handle = sockets.add(tcp);
        loop {
            self.interface
                .poll(Instant::now(), &mut self.packets, &mut sockets);
            for bytes in self.packets.outgoing.drain(..) {
                if !session.permits(&bytes, false) {
                    continue;
                }
                self.ip.write(&bytes).await.map_err(io::Error::other)?;
                self.sent += bytes.len();
            }
            let tcp = sockets.get_mut::<tcp::Socket>(handle);
            if !tcp.is_open() {
                return Ok(());
            }
            // A system peer dials the advertised port over the mesh. Only
            // open the host-side connection after that handshake completes.
            if stream.is_none() && tcp.may_send() {
                match pending.take().ok_or(io::ErrorKind::NotConnected)?.await {
                    Ok(local) => {
                        local.set_nodelay(true)?;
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
            if tcp.can_send() {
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
    async fn only_an_authorized_session_can_request_a_stream_and_close_releases_listener() {
        let local = SigningKey::generate(&mut OsRng);
        let remote = SigningKey::generate(&mut OsRng).verifying_key().to_bytes();
        let mut node = Node::new(local, remote).await;
        let reserved = TcpListener::bind((Ipv6Addr::LOCALHOST, 0)).await.unwrap();
        let endpoint = reserved.local_addr().unwrap();
        drop(reserved);
        node.listen_local(endpoint.port()).await.unwrap();
        assert!(TcpListener::bind(endpoint).await.is_err());
        let forbidden = || async { panic!("host stream requested without mesh handshake") };
        let err = node
            .pump(forbidden(), Some(Ipv6Addr::LOCALHOST), 7001)
            .await
            .unwrap_err();
        assert_eq!(err.kind(), io::ErrorKind::PermissionDenied);
        assert!(
            timeout(
                Duration::from_millis(40),
                node.pump(forbidden(), None, 7001)
            )
            .await
            .is_err()
        );
        assert_eq!(node.sent(), 0);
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
