//! One worker per unlocked profile. The parent owns both pipes. The first
//! input is a raw seed, never a command line argument or environment variable.
use ed25519_dalek::{SigningKey, VerifyingKey};
use std::{
    io::{self, Read, Write},
    net::Ipv6Addr,
    time::Duration,
};
use tokio::{
    net::{TcpListener, TcpStream},
    sync::oneshot,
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
    reply(&format!("XVEIL1 {hex} {}", Node::address_for(&public)))?;

    // No interface or socket exists until the parent provisions an approved
    // pair. One link per worker in this version. All integers are big-endian.
    let mut record = [0; 37];
    if let Err(e) = input.read_exact(&mut record) {
        return if e.kind() == io::ErrorKind::UnexpectedEof {
            Ok(())
        } else {
            Err(e)
        };
    }
    let peer = record[..32].try_into().unwrap();
    let port = u16::from_be_bytes([record[33], record[34]]);
    let service = u16::from_be_bytes([record[35], record[36]]);
    let dial = match record[32] {
        1 if port >= 1024 => true,
        0 if port == 0 => false,
        _ => return Err(io::ErrorKind::InvalidInput.into()),
    };
    if peer == public
        || VerifyingKey::from_bytes(&peer).is_err()
        || !(1024..65535).contains(&service)
    {
        return Err(io::ErrorKind::InvalidInput.into());
    }
    let (end, stopped) = oneshot::channel();
    std::thread::spawn(move || {
        let _ = input.read(&mut [0]);
        let _ = end.send(());
    });
    let runtime = tokio::runtime::Builder::new_multi_thread()
        .worker_threads(2)
        .enable_all()
        .build()?;
    runtime.block_on(async {
        let mut node = Node::new(key, peer).await;
        let result = tokio::select! {
            biased;
            _ = stopped => Ok(()),
            result = bridge(&mut node, dial, port, service, peer) => result,
        };
        node.close().await.map_err(io::Error::other)?;
        result
    })
}

async fn bridge(
    node: &mut Node,
    dial: bool,
    port: u16,
    service: u16,
    peer: [u8; 32],
) -> io::Result<()> {
    // A stable port inside the userspace IPv6 stack. The local service
    // port comes exclusively from this worker's parent.
    const MESH_PORT: u16 = 9000;
    let host = Ipv6Addr::LOCALHOST;
    let local = TcpListener::bind((host, 0)).await?;
    if dial {
        node.link_local(port).await.map_err(io::Error::other)?;
    } else {
        let port = local.local_addr()?.port();
        drop(local);
        node.listen_local(port).await.map_err(io::Error::other)?;
        reply(&format!("LISTEN {port}"))?;
        loop {
            let result = node
                .pump(TcpStream::connect((host, service)), None, MESH_PORT)
                .await;
            check(result)?;
        }
    }
    let remote = Node::address_for(&peer);
    tokio::time::timeout(Duration::from_secs(8), async {
        while !node.linked().await {
            tokio::time::sleep(Duration::from_millis(20)).await;
        }
    })
    .await
    .map_err(|_| io::ErrorKind::TimedOut)?;
    reply(&format!("DIAL {}", local.local_addr()?.port()))?;
    loop {
        let (client, _) = local.accept().await?;
        check(
            node.pump(async { Ok(client) }, Some(remote), MESH_PORT)
                .await,
        )?;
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
