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


class MainTest(unittest.TestCase):
    def test_writes_a_readable_report_without_any_hardware(self):
        with tempfile.TemporaryDirectory() as d, \
             mock.patch.object(hostinfo, "STATE_DIR", d), \
             mock.patch.object(hostinfo, "STATUS", os.path.join(d, "status.json")), \
             mock.patch.object(hostinfo, "STATE", os.path.join(d, "state.json")), \
             mock.patch.object(hostinfo, "RAPL", d), \
             mock.patch.object(hostinfo, "run", return_value=None):
            hostinfo.main()
            report = json.load(open(os.path.join(d, "status.json")))
            self.assertEqual(report["drives"], [])
            self.assertEqual(report["remote"], {"state": "not running"})
            self.assertEqual(os.stat(os.path.join(d, "status.json")).st_mode & 0o777, 0o644)


if __name__ == "__main__":
    unittest.main()
