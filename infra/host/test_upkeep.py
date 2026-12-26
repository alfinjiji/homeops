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


class ScanTest(Tree):
    def scan(self, table):
        with mock.patch.object(upkeep, "run", commands(table)):
            upkeep.scan()
        return self.saved("scan.json")

    def test_categories_add_up_to_used_space(self):
        os.makedirs(upkeep.path("/usr"))
        os.makedirs(upkeep.path("/var/log"))
        swap = self.write("/swap.img", "x" * 4096)
        self.write("/proc/swaps", "Filename Type Size Used Priority\n/swap.img file 4 0 -2\n"
                                  "/dev/sdz1 partition 9999 0 -3\n")
        usr = upkeep.path("/usr")
        with mock.patch.object(upkeep, "drive", return_value={
                "total_bytes": 10**9, "used_bytes": 10**6, "free_bytes": 1}):
            j = self.scan([(["du", usr], f"600000\t{usr}\n")])
        sizes = {c["key"]: c["bytes"] for c in j["drive"]["categories"]}
        self.assertEqual(sum(sizes.values()), 10**6)
        self.assertEqual(sizes["swap"], os.path.getsize(swap))
        self.assertIn("other", sizes)

    def test_never_more_than_used(self):
        with mock.patch.object(upkeep, "du", return_value=300):
            got = upkeep.categories(1000)
        self.assertEqual(sum(c["bytes"] for c in got), 1000)

    def test_cleanup_estimates(self):
        self.write("/var/cache/apt/archives/a.deb", "x" * 1000)
        self.write("/var/log/syslog", "live")
        self.write("/var/log/syslog.1", "x" * 10)
        self.write("/var/log/syslog.2.gz", "x" * 20)
        self.write("/var/lib/snapd/snaps/tool_7.snap", "x" * 30)
        kernel = upkeep.running_kernel()
        j = self.scan([
            (["docker", "-v"], json.dumps({"Images": [
                {"Repository": "<none>", "Tag": "<none>", "Containers": "0", "UniqueSize": "5MB"},
                {"Repository": "app", "Tag": "latest", "Containers": "0", "UniqueSize": "9GB"},
                {"Repository": "<none>", "Tag": "<none>", "Containers": "1", "UniqueSize": "9GB"},
            ]})),
            (["docker", "system", "df"],
             '{"Type":"Images","Reclaimable":"9GB (9%)"}\n'
             '{"Type":"Build Cache","Reclaimable":"1.5GB"}\n'
             '{"Type":"Local Volumes","Reclaimable":"9GB (100%)"}\n'),
            (["apt-get", "-s"], "Remv linux-image-1.2.3-4-generic [1]\n"
                                f"Remv linux-headers-{kernel} [1]\n"
                                "Remv linux-firmware [1]\nRemv libfoo [1]\n"),
            (["dpkg-query"], "linux-image-1.2.3-4-generic\t100\n"),
            (["journalctl", "--disk-usage"],
             "Archived and active journals take up 512.0M in the file system.\n"),
            (["snap", "list"], "Name Version Rev Tracking Publisher Notes\n"
                               "tool 1.0 7 latest acme disabled\n"
                               "tool 1.1 8 latest acme -\n"),
        ])
        got = {c["id"]: c for c in j["cleanup"]}
        self.assertEqual(got["docker_leftovers"]["bytes"], 1_505_000_000)
        self.assertEqual([i["name"] for i in got["packages"]["items"]],
                         ["Downloaded packages", "linux-image-1.2.3-4-generic"])
        self.assertEqual(got["packages"]["bytes"], 1000 + 100 * 1024)
        self.assertEqual(got["logs"]["bytes"], 512 * 1024 * 1024 - 200_000_000 + 30)
        self.assertEqual(got["old_snaps"]["items"], [{"name": "tool (revision 7)", "bytes": 30}])

    def test_tools_that_are_absent(self):
        j = self.scan([])
        self.assertEqual([c["bytes"] for c in j["cleanup"]], [0, 0, 0, 0])
        self.assertEqual(j["advice"], [])

    def test_advice(self):
        self.write("/proc/meminfo", "MemTotal: 2000000 kB\n")
        table = commands([(["findmnt"], "/dev/mapper/vg-root\n"), (["lvs"], "  vg\n"),
                          (["vgs"], f"  {50 * upkeep.GIB}\n")])
        with mock.patch.object(upkeep, "run", table), \
                mock.patch.object(upkeep, "swap_files", return_value=[("/swap.img", 16 * upkeep.GIB)]):
            self.assertEqual([a["key"] for a in upkeep.advice()], ["unallocated", "swap"])


class DockerConfigTest(Tree):
    def test_docker_runs_with_a_writable_config_folder(self):
        seen = {}

        def fake(cmd, **kw):
            seen["env"] = kw["env"]
            return mock.Mock(returncode=0, stdout="", stderr="")

        with mock.patch.dict(os.environ, {"HOME": "/nonexistent-readonly"}, clear=False), \
                mock.patch.dict(os.environ, {}, clear=False), \
                mock.patch.object(upkeep.subprocess, "run", side_effect=fake):
            os.environ.pop("DOCKER_CONFIG", None)
            upkeep.run("docker", "image", "prune", "-f")
        config = seen["env"]["DOCKER_CONFIG"]
        self.assertTrue(os.path.isdir(config))
        self.assertTrue(config.startswith(self.state))

class StepTest(unittest.TestCase):
    def test_a_failed_command_says_why(self):
        failing = Done(returncode=1)
        failing.stderr = "boom"
        with mock.patch.object(upkeep, "run", lambda *c, timeout=30, env=None: failing):
            with self.assertRaisesRegex(upkeep.Failed, "docker failed: boom"):
                upkeep.step("docker", "image", "prune", "-f")


class RunnerTest(Tree):
    ID = "0b1f6a3e-0000-4000-8000-000000000001"

    def setUp(self):
        super().setUp()
        self.requests = os.path.join(self.state, "requests")
        os.makedirs(self.requests)
        self.calls = []
        self.scans = 0

        def fake_run(*cmd, timeout=30, env=None):
            self.calls.append(list(cmd))
            if cmd[:2] == ("apt-get", "-s"):
                return Done("Remv linux-image-1.2.3-4-generic [1]\n"
                            f"Remv linux-image-{upkeep.running_kernel()}-generic [1]\n")
            if cmd[0] == "snap" and cmd[1] == "list":
                return Done("Name Version Rev Tracking Publisher Notes\n"
                            "tool 1.0 7 latest acme disabled\n")
            return Done(self.outputs.get(cmd[0], ""), self.codes.get(cmd[0], 0))

        self.outputs, self.codes = {}, {}
        for patch in (mock.patch.object(upkeep, "run", fake_run),
                      mock.patch.object(upkeep, "SETTLE", 0),
                      mock.patch.object(upkeep, "scan", lambda: setattr(self, "scans", self.scans + 1)),
                      mock.patch.object(upkeep, "free_bytes", side_effect=[100, 350, 350, 350])):
            patch.start()
            self.addCleanup(patch.stop)

    def ask(self, text, name=None):
        with open(os.path.join(self.requests, name or self.ID), "w") as f:
            f.write(text)

    def result(self, name=None):
        with open(os.path.join(self.state, "results", (name or self.ID) + ".json")) as f:
            return json.load(f)

    def leftovers(self):
        return os.listdir(self.requests)

    def test_each_action_runs_its_exact_commands(self):
        expected = {
            "docker_leftovers": [["docker", "builder", "prune", "-af"],
                                 ["docker", "image", "prune", "-f"]],
            "packages": [["apt-get", "-y", "-o", "DPkg::Lock::Timeout=300", "clean"],
                         ["apt-get", "-s", "autoremove"],
                         ["apt-get", "-y", "-o", "DPkg::Lock::Timeout=300", "purge",
                          "linux-image-1.2.3-4-generic"]],
            "logs": [["journalctl", "--rotate"], ["journalctl", "--vacuum-size=200M"]],
            "old_snaps": [["snap", "list", "--all"], ["snap", "remove", "tool", "--revision=7"]],
        }
        for action, commands_ in expected.items():
            self.calls.clear()
            with mock.patch.object(upkeep, "free_bytes", side_effect=[100, 350]):
                self.ask(action)
                upkeep.clean()
            self.assertEqual(self.calls, commands_, action)
            self.assertEqual(self.result()["status"], "succeeded")
            self.assertEqual(self.result()["freed_bytes"], 250)
        self.assertEqual(self.scans, 4)  # started after every cleanup

    def test_the_running_kernel_is_never_purged(self):
        self.ask("packages")
        upkeep.clean()
        purge = [c for c in self.calls if "purge" in c][0]
        self.assertNotIn(f"linux-image-{upkeep.running_kernel()}-generic", purge)

    def test_the_request_is_always_removed(self):
        self.ask("logs")
        upkeep.clean()
        self.assertEqual(self.leftovers(), [])

    def test_refused_requests_run_nothing_and_are_removed(self):
        target = os.path.join(self.state, "precious")
        with open(target, "w") as f:
            f.write("logs")
        os.symlink(target, os.path.join(self.requests, self.ID))
        self.ask("rm -rf /", "0b1f6a3e-0000-4000-8000-000000000002")
        self.ask("x" * 500, "0b1f6a3e-0000-4000-8000-000000000003")
        self.ask("logs", "../escape")
        self.ask("logs", "not-a-uuid")
        self.ask("Logs; docker system prune -a", "0b1f6a3e-0000-4000-8000-000000000004")
        os.mkdir(os.path.join(self.requests, "0b1f6a3e-0000-4000-8000-000000000005"))
        upkeep.clean()
        self.assertEqual(self.calls, [])
        self.assertEqual(self.scans, 0)
        self.assertEqual(self.leftovers(), [])
        self.assertTrue(os.path.exists(target), "a symlink target must survive")
        for i in range(1, 6):
            r = self.result(f"0b1f6a3e-0000-4000-8000-00000000000{i}")
            self.assertEqual((r["status"], r["action"]), ("failed", None))
        self.assertFalse(os.path.exists(os.path.join(self.state, "results", "not-a-uuid.json")))

    def test_a_failing_command_is_reported_and_stops_the_action(self):
        self.codes["docker"] = 1
        self.outputs["docker"] = "cannot connect"
        self.ask("docker_leftovers")
        upkeep.clean()
        self.assertEqual(len(self.calls), 1)
        r = self.result()
        self.assertEqual(r["status"], "failed")
        self.assertIn("cannot connect", r["detail"])

    def test_missing_tool_fails_cleanly(self):
        self.ask("logs")
        with mock.patch.object(upkeep, "run", return_value=None):
            upkeep.clean()
        self.assertIn("missing", self.result()["detail"])

    def test_results_are_group_readable_only_and_pruned(self):
        with mock.patch.object(upkeep, "KEEP_RESULTS", 2):
            for i in range(1, 4):
                self.ask("scan", f"0b1f6a3e-0000-4000-8000-00000000000{i}")
                with mock.patch.object(upkeep, "free_bytes", return_value=0):
                    upkeep.clean()
        names = sorted(os.listdir(os.path.join(self.state, "results")))
        self.assertEqual(len(names), 2)
        mode = stat.S_IMODE(os.stat(os.path.join(self.state, "results", names[0])).st_mode)
        self.assertEqual(mode, 0o640)

    def test_old_kernel_filter(self):
        running = upkeep.running_kernel()
        text = (f"Remv linux-image-{running}-generic [1]\nRemv linux-modules-{running}-generic [1]\n"
                "Remv linux-image-9.9.9-1-generic [1]\nRemv linux-firmware [1]\nRemv libc6 [1]\n")
        with mock.patch.object(upkeep, "output", return_value=text):
            self.assertEqual(upkeep.old_kernels(), ["linux-image-9.9.9-1-generic"])


if __name__ == "__main__":
    unittest.main()
