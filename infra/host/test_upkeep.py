"""Tests for homeops-upkeep: no root, no hardware, commands are faked."""

import importlib.util
import json
import os
import stat
import tempfile
import unittest
from importlib.machinery import SourceFileLoader
from unittest import mock

_path = os.path.join(os.path.dirname(os.path.abspath(__file__)), "homeops-upkeep")
_loader = SourceFileLoader("upkeep", _path)
upkeep = importlib.util.module_from_spec(importlib.util.spec_from_loader("upkeep", _loader))
_loader.exec_module(upkeep)


class Done:
    def __init__(self, stdout="", returncode=0):
        self.stdout, self.returncode, self.stderr = stdout, returncode, ""


def commands(table):
    """A fake `run`: the first entry whose words all appear in the command wins.
    Anything else behaves like a missing tool."""
    def run(*cmd, timeout=30):
        for words, result in table:
            if all(w in cmd for w in words):
                return result if isinstance(result, Done) else Done(result)
        return None
    return run


class Tree(unittest.TestCase):
    """A fake host filesystem and state folder."""

    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = os.path.join(tmp.name, "root")
        self.state = os.path.join(tmp.name, "state")
        os.makedirs(self.root)
        os.makedirs(self.state)
        for patch in (mock.patch.object(upkeep, "ROOT", self.root),
                      mock.patch.object(upkeep, "STATE_DIR", self.state)):
            patch.start()
            self.addCleanup(patch.stop)

    def write(self, name, text, mode=0o644):
        p = upkeep.path(name)
        os.makedirs(os.path.dirname(p), exist_ok=True)
        with open(p, "w") as f:
            f.write(text)
        os.chmod(p, mode)
        return p

    def saved(self, name):
        with open(os.path.join(self.state, name)) as f:
            return json.load(f)


class ReportTest(Tree):
    UNITS = json.dumps([
        {"unit": "web.service", "load": "loaded", "active": "active", "sub": "running",
         "description": "Web server"},
        {"unit": "job.service", "load": "loaded", "active": "failed", "sub": "failed",
         "description": "A job"},
        {"unit": "gone.service", "load": "not-found", "active": "inactive", "sub": "dead",
         "description": "gone.service"},
    ])
    TIMERS = json.dumps([
        {"unit": "a.timer", "activates": "a.service", "last": 1_700_000_000_000_000,
         "next": 1_700_000_600_000_000},
        {"unit": "b.timer", "activates": "b.service", "last": 0, "next": 0},
    ])

    def test_report_fields_and_mode(self):
        self.write("/proc/meminfo", "MemTotal:  2000 kB\nSwapTotal: 1000 kB\n")
        self.write("/proc/cpuinfo", "model name\t: Test CPU @ 2GHz\n")
        self.write("/proc/uptime", "3600.5 10\n")
        self.write("/etc/os-release", 'PRETTY_NAME="Test Linux 1"\n')
        table = commands([
            (["journalctl", "job.service"], "boom line 1\nboom line 2\n"),
            (["systemctl", "list-units"], self.UNITS),
            (["systemctl", "list-timers"], self.TIMERS),
            (["systemctl", "show"], "Id=a.service\nResult=success\n\nId=b.service\nResult=success\n"),
        ])
        with mock.patch.object(upkeep, "run", table):
            upkeep.report()
        j = self.saved("system.json")
        self.assertEqual(j["schema"], 1)
        self.assertEqual(j["specs"]["memory_bytes"], 2000 * 1024)
        self.assertEqual(j["specs"]["cpu"], "Test CPU @ 2GHz")
        self.assertEqual(j["specs"]["os"], "Test Linux 1")
        self.assertEqual(j["specs"]["uptime_s"], 3600)
        names = [s["name"] for s in j["services"]]
        self.assertEqual(names, ["job.service", "web.service"])
        self.assertEqual(j["services"][0]["log"], ["boom line 1", "boom line 2"])
        self.assertEqual(j["services"][1]["log"], [])
        self.assertEqual(j["timers"][0]["result"], "success")
        self.assertIsNone(j["timers"][1]["result"])  # never ran
        self.assertIsNone(j["timers"][1]["last_run"])
        mode = stat.S_IMODE(os.stat(os.path.join(self.state, "system.json")).st_mode)
        self.assertEqual(mode, 0o640)

    def test_missing_tools(self):
        with mock.patch.object(upkeep, "run", commands([])):
            upkeep.report()
        j = self.saved("system.json")
        self.assertEqual((j["services"], j["timers"], j["cron"]), ([], [], []))
        self.assertIsNone(j["specs"]["docker_version"])
        self.assertEqual(j["specs"]["drives"], [])

    def test_cron_looks_past_shell_guards(self):
        for command, name in [
            ("test -e /run/x || SERVICE_MODE=1 /usr/lib/e2/scrub_all -A", "scrub_all"),
            ("[ -x /usr/lib/php/clean ] && if [ ! -d /run/s ]; then /usr/lib/php/clean; fi", "clean"),
            ("if [ -x /usr/sbin/tool ]; then /usr/sbin/tool -q; fi", "tool"),
            ("(cd /srv && ./job.sh)", "job.sh"),
        ]:
            self.assertEqual(upkeep.program(command), name, command)

    def test_cron_keeps_program_names_only(self):
        self.write("/etc/crontab", "SHELL=/bin/sh\n17 * * * * root cd / && run-parts x\n"
                                   "0 2 * * * root /usr/local/bin/backup --key=secret\n")
        self.write("/etc/cron.d/e2", "@reboot nobody TOKEN=abc /opt/x/start.sh -p hunter2\n# no\n")
        self.write("/var/spool/cron/crontabs/sam", "*/5 * * * * cd /srv && ./ping.sh now\n")
        self.write("/etc/cron.daily/logrotate", "#!/bin/sh\n", 0o755)
        self.write("/etc/cron.daily/.placeholder", "x", 0o644)
        got = upkeep.cron()
        self.assertEqual(got, [
            {"schedule": "0 2 * * *", "user": "root", "program": "backup"},
            {"schedule": "@reboot", "user": "nobody", "program": "start.sh"},
            {"schedule": "*/5 * * * *", "user": "sam", "program": "ping.sh"},
            {"schedule": "@daily", "user": "root", "program": "logrotate"},
        ])
        self.assertNotIn("secret", json.dumps(got))


if __name__ == "__main__":
    unittest.main()
