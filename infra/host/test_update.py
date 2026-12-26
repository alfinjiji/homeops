"""Tests for homeops-update: a real git repository, a faked Docker."""

import importlib.util
import json
import os
import subprocess
import tempfile
import unittest
from importlib.machinery import SourceFileLoader
from unittest import mock

_path = os.path.join(os.path.dirname(os.path.abspath(__file__)), "homeops-update")
_loader = SourceFileLoader("update", _path)
update = importlib.util.module_from_spec(importlib.util.spec_from_loader("update", _loader))
_loader.exec_module(update)

REAL_REFRESH_WEB = update.refresh_web
ID = "0b1f6a3e-0000-4000-8000-000000000001"
ID2 = "0b1f6a3e-0000-4000-8000-000000000002"


def git(cwd, *args):
    subprocess.run(["git", "-c", "user.name=t", "-c", "user.email=t@t", *args],
                   cwd=cwd, check=True, capture_output=True)


class Setup(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.tmp = tmp.name
        self.remote = os.path.join(self.tmp, "remote.git")
        self.work = os.path.join(self.tmp, "work")      # someone's pushing clone
        self.repo = os.path.join(self.tmp, "server")    # the server's checkout
        self.state = os.path.join(self.tmp, "state")
        os.makedirs(self.state)
        os.makedirs(os.path.join(self.state, "update-requests"))
        git(self.tmp, "init", "--bare", "-b", "main", self.remote)
        git(self.tmp, "clone", self.remote, self.work)
        self.commit(self.work, "1.0.0+1", "first")
        git(self.work, "push", "origin", "HEAD:main")
        git(self.tmp, "clone", "-b", "main", self.remote, self.repo)
        self.conf = {"repo": self.repo, "branch": "main", "remote": "origin"}
        cfg = os.path.join(self.tmp, "update.json")
        with open(cfg, "w") as f:
            json.dump(self.conf, f)
        for p in (mock.patch.object(update, "STATE_DIR", self.state),
                  mock.patch.object(update, "CONFIG", cfg),
                  mock.patch.object(update, "SETTLE", 0),
                  mock.patch.object(update, "HEALTH_WAIT", 0)):
            p.start()
            self.addCleanup(p.stop)
        self.calls = []
        self.healthy = True
        self.build_fails_for = set()
        self.web = []

        def fake_compose(repo, *args, **kw):
            head = repo.head()
            self.calls.append((args[0], head[:10]))
            if args[0] == "build" and head in self.build_fails_for:
                raise update.Failed("Building the images failed: boom")
            return ""

        for p in (mock.patch.object(update, "compose", fake_compose),
                  mock.patch.object(update, "install_scripts", lambda repo: None),
                  mock.patch.object(update, "refresh_web", self.fake_web),
                  mock.patch.object(update, "wait_healthy", lambda repo, seconds=0: self.healthy)):
            p.start()
            self.addCleanup(p.stop)

    def fake_web(self, repo, status):
        self.web.append(repo.version())
        status.step("web", "done")

    def commit(self, cwd, version, message):
        d = os.path.join(cwd, "apps/homeops")
        os.makedirs(d, exist_ok=True)
        with open(os.path.join(d, "pubspec.yaml"), "w") as f:
            f.write(f"name: homeops\nversion: {version}\n")
        git(cwd, "add", "-A")
        git(cwd, "commit", "-m", message)

    def push(self, version, message):
        self.commit(self.work, version, message)
        git(self.work, "push", "origin", "HEAD:main")

    def status(self):
        return update.load("update-status.json")

    def checked(self):
        return update.load("update-check.json")


class CheckTest(Setup):
    def test_up_to_date(self):
        r = update.check(self.conf)
        self.assertEqual(r["behind"], 0)
        self.assertEqual(r["current"]["version"], "1.0.0+1")
        self.assertIsNone(r["error"])
        self.assertEqual(r["commits"], [])

    def test_behind_lists_the_new_commits_and_version(self):
        self.push("1.1.0+2", "add things")
        self.push("1.1.0+3", "fix things")
        r = update.check(self.conf)
        self.assertEqual(r["behind"], 2)
        self.assertEqual([c["subject"] for c in r["commits"]], ["fix things", "add things"])
        self.assertEqual(r["latest"]["version"], "1.1.0+3")
        self.assertEqual(r["current"]["version"], "1.0.0+1")
        self.assertEqual(update.load("update-check.json")["behind"], 2)

    def test_unreachable_remote_is_reported_not_raised(self):
        git(self.repo, "remote", "set-url", "origin", os.path.join(self.tmp, "gone.git"))
        r = update.check(self.conf)
        self.assertIn("Fetching the latest version", r["error"])


class ApplyTest(Setup):
    def test_up_to_date_changes_nothing(self):
        update.apply(self.conf, ID)
        s = self.status()
        self.assertEqual(s["state"], "succeeded")
        self.assertEqual(s["note"], "Already up to date.")
        self.assertEqual(self.calls, [])
        self.assertEqual([x["state"] for x in s["steps"]],
                         ["done", "done"] + ["skipped"] * 5)

    def test_applies_in_order_and_records_history(self):
        before = subprocess.check_output(["git", "-C", self.repo, "rev-parse", "HEAD"], text=True).strip()
        self.push("1.1.0+2", "ship it")
        update.apply(self.conf, ID)
        s = self.status()
        self.assertEqual(s["state"], "succeeded", s)
        self.assertEqual([x["state"] for x in s["steps"]], ["done"] * 7)
        self.assertEqual([c[0] for c in self.calls], ["build", "up"])
        self.assertEqual(s["from"], before[:10])
        self.assertNotEqual(s["to"], s["from"])
        self.assertEqual(update.Repo(self.conf).version(), "1.1.0+2")
        self.assertEqual(self.web, ["1.1.0+2"])
        history = update.load("update-history.json")
        self.assertEqual(history[0]["id"], ID)

    def test_local_changes_stop_it_before_anything_moves(self):
        self.push("1.1.0+2", "ship it")
        with open(os.path.join(self.repo, "apps/homeops/pubspec.yaml"), "a") as f:
            f.write("# hand edit\n")
        update.apply(self.conf, ID)
        s = self.status()
        self.assertEqual(s["state"], "failed")
        self.assertIn("uncommitted changes", s["error"])
        self.assertEqual(self.calls, [])
        self.assertEqual(update.Repo(self.conf).version(), "1.0.0+1")

    def test_diverged_server_is_not_overwritten(self):
        self.commit(self.repo, "1.0.5+1", "local only")
        self.push("1.1.0+2", "upstream")
        update.apply(self.conf, ID)
        s = self.status()
        self.assertEqual(s["state"], "failed")
        self.assertIn("not on the remote", s["error"])

    def test_failed_build_goes_back_to_the_previous_version(self):
        self.push("1.1.0+2", "bad")
        git(self.repo, "fetch", "origin")
        bad = subprocess.check_output(["git", "-C", self.repo, "rev-parse", "origin/main"], text=True).strip()
        self.build_fails_for = {bad}
        update.apply(self.conf, ID)
        s = self.status()
        self.assertEqual(s["state"], "failed")
        self.assertTrue(s["rolled_back"])
        self.assertIn("Went back", s["note"])
        self.assertEqual(update.Repo(self.conf).version(), "1.0.0+1")
        self.assertEqual(self.calls[-2][0], "build")
        self.assertEqual(self.calls[-1][0], "up")
        self.assertEqual([x["state"] for x in s["steps"]][3], "failed")

    def test_unhealthy_after_restart_goes_back_too(self):
        self.push("1.1.0+2", "bad")
        calls = iter([False, True])
        with mock.patch.object(update, "wait_healthy", lambda repo, seconds=0: next(calls)):
            update.apply(self.conf, ID)
        s = self.status()
        self.assertEqual(s["state"], "failed")
        self.assertTrue(s["rolled_back"])
        self.assertEqual(update.Repo(self.conf).version(), "1.0.0+1")


class WebTest(Setup):
    """refresh_web itself (Setup replaces it for the other tests)."""

    def step(self, fake_run):
        status = update.Status(ID, "apply", update.APPLY_STEPS, None)
        with mock.patch.object(update, "run", fake_run):
            REAL_REFRESH_WEB(update.Repo(self.conf), status)
        return [s for s in status.data["steps"] if s["key"] == "web"][0]

    def test_downloads_the_release_that_matches_this_checkout(self):
        os.makedirs(os.path.join(self.repo, "infra", "web", "dist"))
        seen = []

        def ran(*cmd, **kw):
            seen.append(cmd)
            return mock.Mock(returncode=0, stdout="", stderr="")

        s = self.step(ran)
        self.assertEqual(s["state"], "done")
        self.assertEqual(seen[0][0], "bash")
        self.assertTrue(seen[0][1].endswith("infra/web/fetch-web.sh"))
        self.assertEqual(seen[0][2], "v1.0.0")

    def test_not_installed_is_skipped_quietly(self):
        s = self.step(lambda *a, **k: self.fail("must not download"))
        self.assertEqual(s["state"], "done")
        self.assertIn("not installed", s["detail"])

    def test_a_missing_release_never_fails_the_update(self):
        os.makedirs(os.path.join(self.repo, "infra", "web", "dist"))
        s = self.step(lambda *a, **k: mock.Mock(returncode=22, stdout="", stderr="404"))
        self.assertEqual(s["state"], "done")
        self.assertIn("not available yet", s["detail"])


class RollbackTest(Setup):
    def test_returns_to_where_the_last_update_started(self):
        before = subprocess.check_output(["git", "-C", self.repo, "rev-parse", "HEAD"], text=True).strip()
        self.push("1.1.0+2", "ship it")
        update.apply(self.conf, ID)
        update.rollback(self.conf, ID2)
        s = self.status()
        self.assertEqual(s["state"], "succeeded", s)
        head = subprocess.check_output(["git", "-C", self.repo, "rev-parse", "HEAD"], text=True).strip()
        self.assertEqual(head, before)

    def test_nothing_to_go_back_to(self):
        update.rollback(self.conf, ID)
        self.assertEqual(self.status()["state"], "failed")
        self.assertIn("no earlier version", self.status()["error"])


class RequestTest(Setup):
    def ask(self, name, text):
        with open(os.path.join(self.state, "update-requests", name), "w") as f:
            f.write(text)

    def test_runs_a_check_and_clears_the_request(self):
        self.ask(ID, "check")
        update.handle()
        self.assertEqual(os.listdir(os.path.join(self.state, "update-requests")), [])
        self.assertIsNotNone(self.checked())

    def test_unknown_actions_and_bad_names_do_nothing(self):
        self.ask(ID, "rm -rf /")
        self.ask("not-a-uuid", "apply")
        update.handle()
        self.assertEqual(os.listdir(os.path.join(self.state, "update-requests")), [])
        s = self.status()
        self.assertEqual(s["id"], ID)
        self.assertEqual(s["state"], "failed")
        self.assertEqual(self.calls, [])

    def test_missing_config_is_reported(self):
        os.unlink(update.CONFIG)
        self.ask(ID, "apply")
        update.handle()
        self.assertIn("not set up", self.status()["error"])

    def test_a_cut_off_run_does_not_stay_running(self):
        update.save("update-status.json", {"id": ID, "state": "running", "steps": []})
        update.handle()
        self.assertEqual(self.status()["state"], "failed")


if __name__ == "__main__":
    unittest.main()
