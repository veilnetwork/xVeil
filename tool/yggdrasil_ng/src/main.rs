//! Local xVeil fixture. Either two userspace stacks or one userspace
//! listener peered with an isolated system Yggdrasil node.
use ed25519_dalek::SigningKey;
use rand::rngs::OsRng;
use smoltcp::{
    iface::{Config, Interface, SocketSet},
    phy::{self, Device, DeviceCapabilities, Medium},
    socket::tcp,
    time::Instant,
    wire::{HardwareAddress, IpAddress, IpCidr},
};
use std::{io, net::Ipv6Addr, sync::Arc, time::Duration};
use tokio::io::AsyncReadExt;
use tokio::{
    net::{TcpListener, TcpStream},
    sync::mpsc,
};
use yggdrasil::{config, core::Core, ipv6rwc::ReadWriteCloser};

struct Packets {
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
        Some((
            Packet(self.incoming.try_recv().ok()?),
            Queue(&mut self.outgoing),
        ))
    }
    fn transmit(&mut self, _: Instant) -> Option<Queue<'_>> {
        Some(Queue(&mut self.outgoing))
    }
}

struct Node {
    core: Arc<Core>,
    ip: Arc<ReadWriteCloser>,
    packets: Packets,
    interface: Interface,
    reader: tokio::task::JoinHandle<()>,
    sent: usize,
}

impl Node {
    async fn new(key: SigningKey, peer_key: [u8; 32]) -> Self {
        let cfg = config::Config {
            listen: vec![],
            multicast_interfaces: vec![],
            node_info_privacy: true,
            allowed_public_keys: vec![peer_key.iter().map(|b| format!("{b:02x}")).collect()],
            ..Default::default()
        };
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
            incoming,
            outgoing: vec![],
        };
        let mut cfg = Config::new(HardwareAddress::Ip);
        cfg.random_seed = rand::random();
        let mut interface = Interface::new(cfg, &mut packets, Instant::now());
        let addr = Ipv6Addr::from(core.address().0);
        interface.update_ip_addrs(|ips| ips.push(IpCidr::new(IpAddress::Ipv6(addr), 7)).unwrap());
        Self {
            core,
            ip,
            packets,
            interface,
            reader,
            sent: 0,
        }
    }

    async fn close(self) {
        self.reader.abort();
        let _ = self.reader.await;
        self.core.close().await.unwrap();
    }

    async fn pump(
        &mut self,
        mut stream: Option<TcpStream>,
        peer: Option<Ipv6Addr>,
        port: u16,
    ) -> io::Result<()> {
        if let Some(local) = &stream {
            local.set_nodelay(true)?;
        }
        let buffer = || tcp::SocketBuffer::new(vec![0; 256 * 1024]);
        let mut tcp = tcp::Socket::new(buffer(), buffer());
        if let Some(remote) = peer {
            tcp.connect(self.interface.context(), (remote, port), port + 1)
                .unwrap();
        } else {
            tcp.listen(port).unwrap();
        }
        let mut sockets = SocketSet::new(vec![]);
        let handle = sockets.add(tcp);
        loop {
            self.interface
                .poll(Instant::now(), &mut self.packets, &mut sockets);
            for bytes in self.packets.outgoing.drain(..) {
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
                match TcpStream::connect((Ipv6Addr::LOCALHOST, port)).await {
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
                let stream = stream.as_ref().unwrap();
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
                let stream = stream.as_ref().unwrap();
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

#[tokio::main(worker_threads = 2)]
async fn main() {
    let host = Ipv6Addr::LOCALHOST;
    let destination: u16 = std::env::args().nth(1).unwrap().parse().unwrap();
    if let Some(public) = std::env::args().nth(2) {
        return system_peer(destination, &public).await;
    }
    let left = SigningKey::generate(&mut OsRng);
    let right = SigningKey::generate(&mut OsRng);
    let left_public = left.verifying_key().to_bytes();
    let right_public = right.verifying_key().to_bytes();
    let mut a = Node::new(left, right_public).await;
    let mut b = Node::new(right, left_public).await;
    let addr = |n: &Node| Ipv6Addr::from(n.core.address().0);
    let link = TcpListener::bind((host, 0)).await.unwrap();
    let uri = format!("tcp://{}", link.local_addr().unwrap());
    drop(link);
    b.core.listen(&uri).await.unwrap();
    a.core.add_peer(&uri).await.unwrap();
    tokio::time::timeout(Duration::from_secs(10), async {
        while !a.core.get_peer_keys().await.contains(&right_public)
            || !b.core.get_peer_keys().await.contains(&left_public)
        {
            tokio::time::sleep(Duration::from_millis(20)).await;
        }
    })
    .await
    .expect("local mesh link");
    let listener = TcpListener::bind((host, 0)).await.unwrap();
    println!(
        "READY {} {} {}",
        addr(&a),
        addr(&b),
        listener.local_addr().unwrap().port()
    );
    // One session at a time. A fresh port pair keeps late segments from
    // reaching a new connection after a simulated outage.
    let mut port = 12000u16;
    let mut stop = tokio::io::stdin();
    let mut byte = [0];

    loop {
        let (client, _) = tokio::select! {
            _ = stop.read(&mut byte) => break,
            result = listener.accept() => result.unwrap(),
        };
        let server = match TcpStream::connect((host, destination)).await {
            Ok(server) => server,
            Err(e) if e.kind() == io::ErrorKind::ConnectionRefused => continue,
            Err(e) => panic!("Local xVeil listener failed: {e}"),
        };
        port = port.checked_add(2).unwrap();
        let remote = addr(&b);
        let result = tokio::select! {
            _ = stop.read(&mut byte) => break,
            result = a.pump(Some(client), Some(remote), port) => result,
            result = b.pump(Some(server), None, port) => result,
        };
        check_connection(result);
    }
    println!("SENT {} {}", a.sent, b.sent);
    tokio::join!(a.close(), b.close());
}

async fn system_peer(port: u16, public: &str) {
    assert_eq!(public.len(), 64);
    let key = std::array::from_fn(|i| u8::from_str_radix(&public[i * 2..i * 2 + 2], 16).unwrap());
    let mut node = Node::new(SigningKey::generate(&mut OsRng), key).await;
    let link = TcpListener::bind((Ipv6Addr::LOCALHOST, 0)).await.unwrap();
    let addr = link.local_addr().unwrap();
    drop(link);
    node.core.listen(&format!("tcp://{addr}")).await.unwrap();
    println!("LINK {}", addr.port());
    tokio::time::timeout(Duration::from_secs(15), async {
        while !node.core.get_peer_keys().await.contains(&key) {
            tokio::time::sleep(Duration::from_millis(25)).await;
        }
    })
    .await
    .expect("system peer did not connect");
    println!("READY {}", Ipv6Addr::from(node.core.address().0));
    let mut stop = tokio::io::stdin();
    let mut byte = [0];
    loop {
        tokio::select! {
            _ = stop.read(&mut byte) => break,
            result = node.pump(None, None, port) => check_connection(result),
        }
    }
    println!("SENT {}", node.sent);
    node.close().await;
}

fn check_connection(result: io::Result<()>) {
    if let Err(e) = result {
        // The test can deliberately destroy the local connection.
        assert!(
            matches!(
                e.kind(),
                io::ErrorKind::ConnectionReset | io::ErrorKind::BrokenPipe
            ),
            "Bridge failed: {e}"
        );
    }
}
