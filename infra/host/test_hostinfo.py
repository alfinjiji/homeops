"""Tests for homeops-hostinfo: the parts that need no root and no hardware."""

import importlib.util
import json
import os
import tempfile
import unittest
from importlib.machinery import SourceFileLoader
from unittest import mock

_path = os.path.join(os.path.dirname(os.path.abspath(__file__)), "homeops-hostinfo")
_loader = SourceFileLoader("hostinfo", _path)
hostinfo = importlib.util.module_from_spec(importlib.util.spec_from_loader("hostinfo", _loader))
_loader.exec_module(hostinfo)


class Done:
    def __init__(self, stdout, returncode=0):
        self.stdout, self.returncode = stdout, returncode


class PowerTest(unittest.TestCase):
    def reading(self, domains, state, at, boot="a"):
        with mock.patch.object(hostinfo, "rapl_domains", return_value=domains):
            return hostinfo.power(state, boot, at)

    def test_watts_and_running_total(self):
        state = {}
        self.assertEqual(self.reading({"p": (0, 10**12)}, state, 1000), (None, 0))
        watts, wh = self.reading({"p": (600_000_000, 10**12)}, state, 1060)
        self.assertEqual(watts, 10.0)
        self.assertAlmostEqual(wh, 0.167, places=3)

    def test_counter_wrap_is_not_negative(self):
        state = {}
        self.reading({"p": (900_000_000, 1_000_000_000)}, state, 1000)
        watts, _ = self.reading({"p": (100_000_000, 1_000_000_000)}, state, 1020)
        self.assertEqual(watts, 10.0)

    def test_reboot_keeps_the_total(self):
        state = {"energy_wh": 5.0, "boot": "a", "rapl": {"p": 10**9}, "rapl_at": 1000}
        self.assertEqual(self.reading({"p": (5, 10**12)}, state, 1060, boot="b"), (None, 5.0))

    def test_no_sensor(self):
        self.assertEqual(self.reading({}, {}, 1000), (None, None))


class SmartTest(unittest.TestCase):
    def smart(self, report):
        with mock.patch.object(hostinfo, "run", return_value=Done(json.dumps(report))):
            return hostinfo.smart("/dev/sda")

    def test_health_from_smart(self):
        report = {"model_name": "Disk", "smart_status": {"passed": True}}
        self.assertEqual(self.smart(report)["health"], "ok")
        report["ata_smart_attributes"] = {"table": [{"id": 5, "raw": {"value": 8}}]}
        self.assertEqual(self.smart(report)["health"], "warning")
        report["smart_status"] = {"passed": False}
        self.assertEqual(self.smart(report)["health"], "failing")

    def test_sleeping_drive_keeps_its_last_report(self):
        lsblk = Done(json.dumps({"blockdevices": [{"name": "sda", "type": "disk"}]}))
        asleep = {"device": "/dev/sda", "health": "unknown"}
        with mock.patch.object(hostinfo, "run", return_value=lsblk), \
             mock.patch.object(hostinfo, "smart", return_value=asleep):
            self.assertEqual(hostinfo.drives([{"device": "/dev/sda", "health": "ok"}])[0]["health"], "ok")


class SystemdTest(unittest.TestCase):
    def test_timestamps(self):
        self.assertEqual(hostinfo.stamp("@0"), "1970-01-01T00:00:00+00:00")
        self.assertIsNone(hostinfo.stamp(""))
        self.assertIsNone(hostinfo.stamp("n/a"))


def tailscale_json(**over):
    j = {
        "Version": "1.78.1-t1234-g5678",
        "BackendState": "Running",
        "Health": [],
        "CertDomains": ["homelab-01.tail1234.ts.net"],
        "CurrentTailnet": {"Name": "me@example.com", "MagicDNSEnabled": True},
        "Self": {"HostName": "homelab-01", "DNSName": "homelab-01.tail1234.ts.net.",
                 "TailscaleIPs": ["100.64.0.1", "fd7a::1"], "Online": True, "OS": "linux",
                 "KeyExpiry": "2027-06-01T00:00:00Z", "Tags": ["tag:homeops-server"]},
        "Peer": {
            "k1": {"HostName": "pixel", "TailscaleIPs": ["100.64.0.7"], "OS": "android",
                   "Online": True, "CurAddr": "203.0.113.9:41641", "Tags": ["tag:homeops-client"],
                   "LastSeen": "2026-12-22T08:00:00Z"},
            "k2": {"HostName": "laptop", "TailscaleIPs": ["100.64.0.8"], "OS": "linux",
                   "Online": True, "Relay": "blr", "Tags": ["tag:homeops-client"]},
            "k3": {"HostName": "old-phone", "TailscaleIPs": ["100.64.0.9"], "OS": "ios",
                   "Online": False, "Tags": ["tag:homeops-client"],
                   "LastSeen": "0001-01-01T00:00:00Z"},
            "k4": {"HostName": "someone-elses-pc", "TailscaleIPs": ["100.64.0.20"], "Online": True,
                   "CurAddr": "198.51.100.1:1", "Tags": []},
        },
    }
    j.update(over)
    return j


class TailnetTest(unittest.TestCase):
    def test_lists_this_server_and_only_the_paired_devices(self):
        report, since = hostinfo.tailnet(("ok", tailscale_json()), None, 1000)
        self.assertEqual(report["state"], "Running")
        self.assertEqual(report["ips"], ["100.64.0.1", "fd7a::1"])
        self.assertEqual(report["dns_name"], "homelab-01.tail1234.ts.net")
        self.assertEqual(report["version"], "1.78.1")
        self.assertTrue(report["https"])
        self.assertIsNone(since)
        self.assertEqual([(p["name"], p["connection"]) for p in report["peers"]],
                         [("laptop", "relay"), ("pixel", "direct"), ("old-phone", "offline")])
        self.assertIsNone(report["peers"][2]["last_seen"])
        self.assertNotIn("203.0.113.9", json.dumps(report), "a peer's public address stays on the server")

    def test_offline_since_is_kept_until_the_server_is_back(self):
        down = tailscale_json(BackendState="Stopped")
        _, since = hostinfo.tailnet(("ok", down), None, 1000)
        self.assertIsNotNone(since)
        again, kept = hostinfo.tailnet(("ok", down), since, 2000)
        self.assertEqual(kept, since)
        self.assertEqual(again["offline_since"], since)
        back, cleared = hostinfo.tailnet(("ok", tailscale_json()), since, 3000)
        self.assertIsNone(cleared)
        self.assertIsNone(back["offline_since"])

    def test_a_node_that_is_not_online_counts_as_down(self):
        j = tailscale_json()
        j["Self"]["Online"] = False
        self.assertIsNotNone(hostinfo.tailnet(("ok", j), None, 1000)[1])

    def test_no_sidecar_is_not_an_outage_and_a_silent_one_keeps_the_last_reading(self):
        report, since = hostinfo.tailnet(("not running", {}), "2026-12-22T00:00:00+00:00", 1000)
        self.assertEqual((report["state"], since), ("not running", None))
        report, since = hostinfo.tailnet(("unknown", {}), "2026-12-22T00:00:00+00:00", 1000)
        self.assertEqual((report["state"], since), ("unknown", "2026-12-22T00:00:00+00:00"))


class MainTest(unittest.TestCase):
    def test_writes_a_readable_report_without_any_hardware(self):
        with tempfile.TemporaryDirectory() as d, \
             mock.patch.object(hostinfo, "STATE_DIR", d), \
             mock.patch.object(hostinfo, "STATUS", os.path.join(d, "status.json")), \
             mock.patch.object(hostinfo, "STATE", os.path.join(d, "state.json")), \
             mock.patch.object(hostinfo, "TAILNET", os.path.join(d, "tailnet.json")), \
             mock.patch.object(hostinfo, "RAPL", d), \
             mock.patch.object(hostinfo, "run", return_value=None):
            hostinfo.main()
            report = json.load(open(os.path.join(d, "status.json")))
            self.assertEqual(report["drives"], [])
            self.assertEqual(report["remote"], {"state": "not running"})
            tailnet = json.load(open(os.path.join(d, "tailnet.json")))
            self.assertEqual((tailnet["state"], tailnet["peers"]), ("not running", []))
            self.assertEqual(os.stat(os.path.join(d, "status.json")).st_mode & 0o777, 0o644)


if __name__ == "__main__":
    unittest.main()
