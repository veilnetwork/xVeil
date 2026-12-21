//! Local xVeil fixture. Either two userspace stacks or one userspace
//! listener peered with an isolated system Yggdrasil node.
use ed25519_dalek::SigningKey;
use rand::rngs::OsRng;
use std::{io, net::Ipv6Addr, time::Duration};
use tokio::{
    io::AsyncReadExt,
    net::{TcpListener, TcpStream},
};
use xveil_yggdrasil::Node;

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
    let addr = Node::address;
    let link = TcpListener::bind((host, 0)).await.unwrap();
    let link_port = link.local_addr().unwrap().port();
    drop(link);
    b.listen_local(link_port).await.unwrap();
    a.link_local(link_port).await.unwrap();
    tokio::time::timeout(Duration::from_secs(10), async {
        while !a.linked().await || !b.linked().await {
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
            result = a.pump(async { Ok(client) }, Some(remote), port) => result,
            result = b.pump(async { Ok(server) }, None, port) => result,
        };
        check_connection(result);
    }
    println!("SENT {} {}", a.sent(), b.sent());
    tokio::try_join!(a.close(), b.close()).unwrap();
}

async fn system_peer(port: u16, public: &str) {
    assert_eq!(public.len(), 64);
    let key = std::array::from_fn(|i| u8::from_str_radix(&public[i * 2..i * 2 + 2], 16).unwrap());
    let mut node = Node::new(SigningKey::generate(&mut OsRng), key).await;
    let link = TcpListener::bind((Ipv6Addr::LOCALHOST, 0)).await.unwrap();
    let addr = link.local_addr().unwrap();
    drop(link);
    node.listen_local(addr.port()).await.unwrap();
    println!("LINK {}", addr.port());
    tokio::time::timeout(Duration::from_secs(15), async {
        while !node.linked().await {
            tokio::time::sleep(Duration::from_millis(25)).await;
        }
    })
    .await
    .expect("system peer did not connect");
    println!("READY {}", node.address());
    let mut stop = tokio::io::stdin();
    let mut byte = [0];
    loop {
        tokio::select! {
            _ = stop.read(&mut byte) => break,
            result = node.pump(TcpStream::connect((Ipv6Addr::LOCALHOST, port)), None, port) => check_connection(result),
        }
    }
    println!("SENT {}", node.sent());
    node.close().await.unwrap();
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
