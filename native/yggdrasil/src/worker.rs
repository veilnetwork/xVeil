//! One worker per unlocked profile. The parent owns both pipes. The first
//! input is a raw seed, never a command line argument or environment variable.
use ed25519_dalek::SigningKey;
use std::{
    collections::HashMap,
    io::{self, Read, Write},
    net::Ipv6Addr,
    time::Duration,
};
use tokio::{
    net::{TcpListener, TcpStream},
    sync::{mpsc, oneshot},
    task::JoinHandle,
};
use xveil_yggdrasil::Node;
use zeroize::Zeroizing;

fn reply(line: &str) -> io::Result<()> {
    let mut out = io::stdout().lock();
    writeln!(out, "{line}")?;
    out.flush()
}

fn main() {
    // All errors are deliberately opaque. Never print the provisioning record.
    if run().is_err() {
        std::process::exit(1);
    }
}

fn run() -> io::Result<()> {
    let mut input = io::stdin();
    let mut seed = Zeroizing::new([0u8; 32]);
    input.read_exact(&mut *seed)?;
    let key = SigningKey::from_bytes(&seed);
    drop(seed);
    let public = key.verifying_key().to_bytes();
    let hex: String = public.iter().map(|b| format!("{b:02x}")).collect();
    // Bind the sole host destination before any remote offer can arrive.
    let mut bytes = [0; 2];
    input.read_exact(&mut bytes)?;
    let service = u16::from_be_bytes(bytes);
    let mut args = std::env::args().skip(1);
    let uplink = args.next();
    let dynamic = uplink.as_deref() == Some("auto");
    if !(1024..65535).contains(&service) || args.next().is_some() {
        return Err(io::ErrorKind::InvalidInput.into());
    }
    // Each fixed-size record adds one approved peer. Only the parent
    // writes to this pipe. EOF cancels even a pending mesh handshake.
    let (end, stopped) = oneshot::channel();
    let (send, mut records) = mpsc::channel(2);
    std::thread::spawn(move || {
        let mut record = [0; 35];
        while input.read_exact(&mut record).is_ok() {
            let mut ip = [0; 4];
            if dynamic && matches!(record[32], 8 | 9) && input.read_exact(&mut ip).is_err() {
                break;
            }
            if send.blocking_send((record, ip)).is_err() {
                break;
            }
        }
        let _ = end.send(());
    });
    let runtime = tokio::runtime::Builder::new_multi_thread()
        .worker_threads(2)
        .enable_all()
        .build()?;
    runtime.block_on(async {
        let mut node = Node::new(key).await;
        if let Some(spec) = uplink.as_ref().filter(|_| !dynamic) {
            node.join_uplink(spec).await?;
        }
        reply(&format!("XVEIL4 {hex} {}", node.address()))?;
        let mut workers = HashMap::new();
        let result = tokio::select! {
            biased;
            _ = stopped => Ok(()),
            result = async {
                let mut last = false;
                let mut timer = tokio::time::interval(Duration::from_secs(1));
                loop {
                    tokio::select! {
                        _ = timer.tick(), if uplink.is_some() => {
                            let up = node.uplink_connected().await;
                            if last != up {
                                writeln!(io::stderr(), "UPLINK {}", u8::from(up))?;
                                last = up;
                            }
                        }
                        next = records.recv() => {
                            let Some((record,ip)) = next else {break};
                            if dynamic && record[32] == 9 {
                                let port = u16::from_be_bytes([record[33],record[34]]);
                                let addr = std::net::SocketAddrV4::new(ip.into(),port);
                                match Node::announced_key(addr).await {
                                    Ok(pin)=>{
                                        let key:String=pin.iter().map(|b|format!("{b:02x}")).collect();
                                        reply(&format!("KEY {key}"))?;
                                    }
                                    Err(_)=>reply("REJECT 0")?,
                                }
                            } else if dynamic && record[32] == 8 {
                                let key:String = record[..32].iter().map(|b|format!("{b:02x}")).collect();
                                let port = u16::from_be_bytes([record[33],record[34]]);
                                let addr = std::net::Ipv4Addr::from(ip);
                                let spec = format!("{addr}:{port}#{key}");
                                if node.join_uplink(&spec).await.is_ok() {
                                    reply("PEER 0")?;
                                } else { reply("REJECT 0")?; }
                            } else if attach(&node,service,uplink.is_some(),record,&mut workers).await.is_err() {
                                reply("REJECT 0")?;
                            }
                        }
                    }
                }
                Ok(())
            } => result,
        };
        for (_, task) in workers {
            task.abort();
            let _ = task.await;
        }
        node.close().await.map_err(io::Error::other)?;
        result
    })
}

async fn attach(
    node: &Node,
    service: u16,
    routed: bool,
    record: [u8; 35],
    workers: &mut HashMap<Ipv6Addr, JoinHandle<io::Result<()>>>,
) -> io::Result<()> {
    let peer = record[..32].try_into().unwrap();
    let port = u16::from_be_bytes([record[33], record[34]]);
    const MESH_PORT: u16 = 9000;
    let host = Ipv6Addr::LOCALHOST;
    let command = record[32];
    #[cfg(feature = "stand-probe")]
    let command = if routed && command == 6 { 2 } else { command };
    let (remote, dial) = match (routed, command) {
        #[cfg(feature = "stand-probe")]
        (true, 7) if record[16..32] == [0; 16] && port == 0 => {
            let local = u64::from_be_bytes(record[..8].try_into().unwrap());
            let remote = u64::from_be_bytes(record[8..16].try_into().unwrap());
            return reply(&format!("SLOTS {}", node.probe_slots(local, remote).await?));
        }
        #[cfg(feature = "stand-probe")]
        (true, 5) if peer == [0; 32] && port == 0 => {
            return reply(&format!("STATUS {}", node.probe().await?));
        }
        (true, 4) if port == 0 && peer == [0; 32] => {
            node.retry_uplink().await?;
            return reply("RETRY 0");
        }
        (true, 3) if port == 0 && record[16..32] == [0; 16] => {
            let addr = Ipv6Addr::from(<[u8; 16]>::try_from(&record[..16]).unwrap());
            let task = workers.remove(&addr).ok_or(io::ErrorKind::NotFound)?;
            task.abort();
            let _ = task.await;
            node.release_mesh(addr);
            return reply("CLOSED 0");
        }
        (true, 2) if port == MESH_PORT && record[16..32] == [0; 16] => {
            let addr = Ipv6Addr::from(<[u8; 16]>::try_from(&record[..16]).unwrap());
            (addr, node.address() < addr)
        }
        (false, 1) if port >= 1024 => (Node::address_for(&peer), true),
        (false, 0) if port == 0 => (Node::address_for(&peer), false),
        _ => return Err(io::ErrorKind::InvalidInput.into()),
    };
    if dial {
        let local = TcpListener::bind((host, 0)).await?;
        let adapter = local.local_addr()?.port();
        let mut link = if routed {
            node.authorize_mesh(remote)?
        } else {
            node.attach_local(peer, port, true, Duration::from_secs(8))
                .await?
        };
        #[cfg(feature = "stand-probe")]
        if routed && record[32] == 6 {
            link.cold_outbound_map();
        }
        workers.insert(
            remote,
            tokio::spawn(async move {
                loop {
                    let client = link.accept_local(&local).await?;
                    if routed && !link.linked().await {
                        continue;
                    }
                    check(
                        link.pump(async { Ok(client) }, Some(remote), MESH_PORT)
                            .await,
                    )?;
                }
            }),
        );
        reply(&format!("DIAL {adapter}"))
    } else {
        let (mut link, adapter) = if routed {
            (node.authorize_mesh(remote)?, 0)
        } else {
            let adapter = TcpListener::bind((host, 0)).await?.local_addr()?.port();
            (
                node.attach_local(peer, adapter, false, Duration::ZERO)
                    .await?,
                adapter,
            )
        };
        workers.insert(
            remote,
            tokio::spawn(async move {
                loop {
                    check(
                        link.pump(TcpStream::connect((host, service)), None, MESH_PORT)
                            .await,
                    )?;
                }
            }),
        );
        reply(&format!("LISTEN {adapter}"))
    }
}

fn check(result: io::Result<()>) -> io::Result<()> {
    match result {
        Err(e)
            if matches!(
                e.kind(),
                io::ErrorKind::ConnectionReset | io::ErrorKind::BrokenPipe
            ) =>
        {
            Ok(())
        }
        other => other,
    }
}
