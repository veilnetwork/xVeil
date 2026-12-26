//! An isolated endpoint for a single authorized xVeil TCP session.
//! The mesh link and application peer are separate trust decisions.
use smoltcp::wire::{IpProtocol, Ipv6Packet, TcpPacket};
use std::net::Ipv6Addr;
use yggdrasil::config::{Config, FirewallConfig};

pub(crate) fn isolated_config() -> Config {
    Config {
        listen: vec![],
        peers: vec![],
        admin_listen: String::new(),
        if_name: "none".into(),
        multicast_interfaces: vec![],
        node_info_privacy: true,
        // No default listeners. Peer::local_uri pins one key per link.
        allowed_public_keys: vec![],
        // Exhaustive on purpose. Enabling the dependency's CKR feature
        // adds tunnel_routing and must fail compilation until reviewed.
        private_key: String::new(),
        if_mtu: 4096,
        if_dns_servers: vec![],
        node_info: Config::default().node_info,
        group_password: String::new(),
        firewall: FirewallConfig {
            enable: true,
            open_tcp: vec![],
            open_udp: vec![],
            open_all_for: vec![],
            allow_icmp_echo: false,
        },
    }
}

#[derive(Clone, Copy)]
pub(crate) struct Session {
    local: Ipv6Addr,
    peer: Ipv6Addr,
    port: u16,
    remote_port: Option<u16>,
}

impl Session {
    pub fn new(
        local: Ipv6Addr,
        peer: Ipv6Addr,
        port: u16,
        remote_port: Option<u16>,
    ) -> Option<Self> {
        if local.octets()[0] != 2
            || peer.octets()[0] != 2
            || local == peer
            || port == 0
            || remote_port == Some(0)
        {
            return None;
        }
        Some(Self {
            local,
            peer,
            port,
            remote_port,
        })
    }

    pub fn new_syn(&self, bytes: &[u8], current_port: u16) -> bool {
        // Plain IPv6 has a fixed 40-byte header. Reject ordinary traffic
        // before parsing it a second time on the established connection.
        if bytes.get(53).is_none_or(|flags| flags & 2 == 0) || !self.permits(bytes, true) {
            return false;
        }
        let tcp = TcpPacket::new_unchecked(&bytes[40..]);
        tcp.src_port() != current_port && !tcp.ack() && !tcp.fin() && !tcp.rst()
    }

    // Only plain IPv6/TCP. Keep extension headers, fragments, routed /64s
    // and non-mesh addresses out of both the socket stack and the mesh.
    // smoltcp checks checksums and binds the accepted socket to its peer port.
    pub fn permits(&self, bytes: &[u8], incoming: bool) -> bool {
        let Ok(ip) = Ipv6Packet::new_checked(bytes) else {
            return false;
        };
        if ip.version() != 6 || ip.total_len() != bytes.len() || ip.next_header() != IpProtocol::Tcp
        {
            return false;
        }
        let Ok(tcp) = TcpPacket::new_checked(ip.payload()) else {
            return false;
        };
        let src = (ip.src_addr(), tcp.src_port());
        let dst = (ip.dst_addr(), tcp.dst_port());
        let (local, remote) = if incoming { (dst, src) } else { (src, dst) };
        local == (self.local, self.port)
            && remote.0 == self.peer
            && remote.1 != 0
            && self.remote_port.is_none_or(|p| p == remote.1)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    const LOCAL: Ipv6Addr = Ipv6Addr::new(0x201, 0, 0, 0, 0, 0, 0, 1);
    const PEER: Ipv6Addr = Ipv6Addr::new(0x202, 0, 0, 0, 0, 0, 0, 2);

    fn frame(from: Ipv6Addr, to: Ipv6Addr, src: u16, dst: u16) -> [u8; 60] {
        let mut bytes = [0; 60];
        let mut ip = Ipv6Packet::new_unchecked(&mut bytes[..]);
        ip.set_version(6);
        ip.set_payload_len(20);
        ip.set_src_addr(from);
        ip.set_dst_addr(to);
        ip.set_next_header(IpProtocol::Tcp);
        let mut tcp = TcpPacket::new_unchecked(ip.payload_mut());
        tcp.set_header_len(20);
        tcp.set_src_port(src);
        tcp.set_dst_port(dst);
        bytes
    }

    #[test]
    fn no_host_interface_discovery_admin_or_default_listeners() {
        let c = isolated_config();
        assert!(c.listen.is_empty() && c.peers.is_empty() && c.admin_listen.is_empty());
        assert_eq!(c.if_name, "none");
        assert!(c.multicast_interfaces.is_empty() && c.if_dns_servers.is_empty());
        assert!(c.node_info_privacy && c.firewall.enable);
        assert!(c.firewall.open_tcp.is_empty() && c.firewall.open_udp.is_empty());
        assert!(c.firewall.open_all_for.is_empty() && !c.firewall.allow_icmp_echo);
    }

    #[test]
    fn only_a_fresh_syn_on_the_same_authorized_service_can_start_a_replacement() {
        let session = Session::new(LOCAL, PEER, 9000, None).unwrap();
        let mut bytes = frame(PEER, LOCAL, 51001, 9000);
        assert!(!session.new_syn(&bytes, 51000));
        TcpPacket::new_unchecked(&mut bytes[40..]).set_syn(true);
        assert!(session.new_syn(&bytes, 51000));
        assert!(!session.new_syn(&bytes, 51001));
        for n in 0..bytes.len() {
            assert!(!session.new_syn(&bytes[..n], 51000));
        }
        for extra in [1, 4, 16] {
            let mut changed = bytes;
            changed[53] |= extra;
            assert!(!session.new_syn(&changed, 51000));
        }
        let mut wrong = bytes;
        TcpPacket::new_unchecked(&mut wrong[40..]).set_dst_port(9001);
        assert!(!session.new_syn(&wrong, 51000));
        Ipv6Packet::new_unchecked(&mut bytes[..]).set_src_addr(LOCAL);
        assert!(!session.new_syn(&bytes, 51000));
    }

    #[test]
    fn only_the_approved_tcp_session_in_each_direction() {
        let listener = Session::new(LOCAL, PEER, 7001, None).unwrap();
        let caller = Session::new(PEER, LOCAL, 8001, Some(7001)).unwrap();
        let request = frame(PEER, LOCAL, 8001, 7001);
        let reply = frame(LOCAL, PEER, 7001, 8001);
        assert!(listener.permits(&request, true) && caller.permits(&request, false));
        assert!(listener.permits(&reply, false) && caller.permits(&reply, true));
        assert!(!listener.permits(&request, false) && !caller.permits(&request, true));
        for other in [0, 22, 80, 9001, 7002, u16::MAX] {
            let packet = frame(PEER, LOCAL, 8001, other);
            assert!(!listener.permits(&packet, true) && !caller.permits(&packet, false));
        }
    }

    #[test]
    fn rejects_routed_subnets_local_addresses_and_other_mesh_nodes() {
        let s = Session::new(LOCAL, PEER, 7001, None).unwrap();
        for host in [
            "::1",
            "::",
            "::ffff:192.168.1.1",
            "fd00::1",
            "fe80::1",
            "301::1",
            "2001:db8::1",
            "203::3",
        ] {
            let other = host.parse().unwrap();
            assert!(!s.permits(&frame(PEER, other, 8001, 7001), true));
            assert!(!s.permits(&frame(other, LOCAL, 8001, 7001), true));
            assert!(!s.permits(&frame(LOCAL, other, 7001, 8001), false));
            if other.octets()[0] != 2 {
                assert!(Session::new(LOCAL, other, 7001, None).is_none());
            }
        }
    }

    #[test]
    fn no_extensions_fragments_other_protocols_or_truncated_headers() {
        let s = Session::new(LOCAL, PEER, 7001, None).unwrap();
        let bytes = frame(PEER, LOCAL, 8001, 7001);
        for n in 0..bytes.len() {
            assert!(!s.permits(&bytes[..n], true));
        }
        for (index, value) in [
            (0, 0x40),
            (5, 19),
            (6, 0),
            (6, 17),
            (6, 43),
            (6, 44),
            (6, 58),
            (6, 60),
            (52, 0),
        ] {
            let mut changed = bytes;
            changed[index] = value;
            assert!(!s.permits(&changed, true));
        }
    }
}
