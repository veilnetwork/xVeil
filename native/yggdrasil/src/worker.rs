//! One worker per unlocked profile. The parent owns both pipes. The first
//! input is a raw seed, never a command line argument or environment variable.
use ed25519_dalek::SigningKey;
use std::{
    io::{self, Read, Write},
    net::Ipv6Addr,
    time::Duration,
};
use tokio::{
    net::{TcpListener, TcpStream},
    sync::{mpsc, oneshot},
    task::JoinSet,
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
    reply(&format!("XVEIL2 {hex} {}", Node::address_for(&public)))?;

    // Each fixed-size record adds one approved peer. Only the parent
    // writes to this pipe. EOF cancels even a pending mesh handshake.
    let (end, stopped) = oneshot::channel();
    let (send, mut records) = mpsc::channel(2);
    std::thread::spawn(move || {
        let mut record = [0; 37];
        while input.read_exact(&mut record).is_ok() {
            if send.blocking_send(record).is_err() {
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
        let Some(first) = records.recv().await else {
            return Ok(());
        };
        let node = Node::new(key).await;
        let mut workers = JoinSet::new();
        let result = tokio::select! {
            biased;
            _ = stopped => Ok(()),
            result = async {
                let mut record = first;
                let local_service = &first[35..];
                loop {
                    if &record[35..] != local_service ||
                        attach(&node, record, &mut workers).await.is_err() {
                        reply("REJECT 0")?;
                    }
                    let Some(next) = records.recv().await else { return Ok(()); };
                    record = next;
                }
            } => result,
        };
        workers.shutdown().await;
        node.close().await.map_err(io::Error::other)?;
        result
    })
}

async fn attach(
    node: &Node,
    record: [u8; 37],
    workers: &mut JoinSet<io::Result<()>>,
) -> io::Result<()> {
    let peer = record[..32].try_into().unwrap();
    let port = u16::from_be_bytes([record[33], record[34]]);
    let service = u16::from_be_bytes([record[35], record[36]]);
    let dial = match record[32] {
        1 if port >= 1024 => true,
        0 if port == 0 => false,
        _ => return Err(io::ErrorKind::InvalidInput.into()),
    };
    if !(1024..65535).contains(&service) {
        return Err(io::ErrorKind::InvalidInput.into());
    }
    const MESH_PORT: u16 = 9000;
    let host = Ipv6Addr::LOCALHOST;
    let local = TcpListener::bind((host, 0)).await?;
    let adapter = local.local_addr()?.port();
    if dial {
        let remote = Node::address_for(&peer);
        let mut link = node
            .attach_local(peer, port, true, Duration::from_secs(8))
            .await?;
        workers.spawn(async move {
            loop {
                let (client, _) = local.accept().await?;
                check(
                    link.pump(async { Ok(client) }, Some(remote), MESH_PORT)
                        .await,
                )?;
            }
        });
        reply(&format!("DIAL {adapter}"))
    } else {
        drop(local);
        let mut link = node
            .attach_local(peer, adapter, false, Duration::ZERO)
            .await?;
        workers.spawn(async move {
            loop {
                check(
                    link.pump(TcpStream::connect((host, service)), None, MESH_PORT)
                        .await,
                )?;
            }
        });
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
