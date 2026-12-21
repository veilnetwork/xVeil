"""Route checks for the optional Android Wi-Fi stand, without a phone or Docker."""

import contextlib
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parent))
import android_mesh_stand as stand
import yggdrasil_ng_stand as ng


class WifiStandTest(unittest.TestCase):
    def test_only_direct_wifi(self):
        with patch.object(stand, "output") as output:
            for local in ("0.0.0.0", "127.0.0.1", "224.0.0.1", "203.0.113.1", "::1"):
                with self.assertRaises(ValueError):
                    stand.wifi_route(local)
            output.assert_not_called()
            local = "192.168.1.10"
            for route in ("via 192.168.1.1 dev wlan0", "dev rmnet0", "dev tun0"):
                output.return_value = f"{local} {route} src 192.168.1.20"
                with self.assertRaises(ValueError):
                    stand.wifi_route(local)
            output.return_value = f"{local} dev wlan0 table 1031 src 192.168.1.20 uid 2000"
            wifi = stand.wifi_route(local)
            self.assertEqual((wifi.local, wifi.phone), (local, "192.168.1.20"))

    def test_only_selected_phone_and_separate_host_path(self):
        # Capture the server policies without binding a LAN interface.
        servers = []

        class FakeServer(contextlib.AbstractContextManager):
            def __init__(self, address, handler):
                self.server_address = (address[0], address[1] or 15000 + len(servers))
                servers.append(self)

            def serve_forever(self):
                pass

            def shutdown(self):
                pass

            def __exit__(self, *exc):
                self.closed = True

        wifi = stand.WifiRoute("192.168.1.10", "192.168.1.20")
        with tempfile.TemporaryDirectory() as work, patch.object(
            ng.socketserver, "ThreadingTCPServer", FakeServer
        ), patch.object(ng, "docker", side_effect=["router", '{"key":"pin"}', ""]) as docker:
            pause = Path(work) / "pause"
            with ng.router(pause, wifi=wifi) as neighbour:
                usb, lan, mac = servers
                self.assertEqual(usb.server_address, ("127.0.0.1", wifi.usb_port))
                self.assertEqual(lan.server_address, (wifi.local, wifi.usb_port))
                self.assertTrue(mac.stable)
                self.assertFalse(usb.stable)
                self.assertNotEqual(mac.server_address, usb.server_address)
                self.assertEqual(neighbour, f"127.0.0.1:{mac.server_address[1]}#pin")
                self.assertFalse(lan.verify_request(None, ("192.168.1.30", 1234)))
                pause.touch()
                self.assertFalse(lan.verify_request(None, (wifi.phone, 1234)))
                self.assertFalse(wifi.observed.is_set())
                pause.unlink()
                self.assertTrue(lan.verify_request(None, (wifi.phone, 1234)))
                self.assertTrue(wifi.observed.is_set())
            docker.assert_called_with("rm", "-f", "router")
            self.assertTrue(all(server.closed for server in servers))


if __name__ == "__main__":
    unittest.main()
