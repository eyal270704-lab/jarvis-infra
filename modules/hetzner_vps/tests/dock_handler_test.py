#!/usr/bin/env python3
"""Tests for files/jarvis-dock.py, the host side of jarvis-brain's scripts/dock.py.

Runs the real handler against a temp checkout, as the current user (no runuser) and
with a fake `docker` that logs its arguments. No root, no Docker.
"""
import importlib.util
import json
import os
import stat
import sys
import tempfile
import time
import unittest

sys.dont_write_bytecode = True  # no __pycache__ next to files/jarvis-dock.py
HERE = os.path.dirname(os.path.abspath(__file__))
spec = importlib.util.spec_from_file_location("jarvis_dock", os.path.join(HERE, "..", "files", "jarvis-dock.py"))
dock = importlib.util.module_from_spec(spec)
spec.loader.exec_module(dock)

FAKE_DOCKER = r'''
import json, os, sys
d = os.environ["FAKE_DOCKER_DIR"]
args = sys.argv[1:]
with open(os.path.join(d, "calls.log"), "a") as f:
    f.write(json.dumps(args) + "\n")
if args[0] == "ps":
    want = [a[len("label=com.docker.compose.service="):] for a in args if a.startswith("label=com.docker.compose.service=")]
    with open(os.path.join(d, "containers.json")) as f:
        rows = json.load(f)
    for svc, state, status, cid in rows:
        if not want or svc == want[0]:
            print("%s\t%s\t%s\t%s" % (svc, state, status, cid))
elif args[0] == "logs":
    n = int(args[args.index("--tail") + 1])
    for i in range(n):
        print("2026-12-14T00:00:00Z line %d" % i)
elif args[0] == "restart":
    pass
else:
    sys.exit(9)
'''

CONTAINERS = [
    ["dashboard", "running", "Up 2 hours", "c-dash"],
    ["loops", "exited", "Exited (1) 3 minutes ago", "c-loops"],
    ["claude-rc", "running", "Up 2 hours", "c-rc"],
    ["claude-jobs", "running", "Up 1 hour", "c-jobs"],
]


class DockHandler(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        t = self.tmp.name
        self.base = os.path.join(t, "app", ".jarvis", "dock")
        self.req = os.path.join(self.base, "req")
        self.res = os.path.join(self.base, "res")
        os.makedirs(self.req)
        self.fake = os.path.join(t, "fake")
        os.makedirs(self.fake)
        with open(os.path.join(self.fake, "docker.py"), "w") as f:
            f.write(FAKE_DOCKER)
        with open(os.path.join(self.fake, "containers.json"), "w") as f:
            json.dump(CONTAINERS, f)
        os.environ["FAKE_DOCKER_DIR"] = self.fake
        self.now = time.time()
        self.host = dock.Host(self.base, as_app=[], docker=[sys.executable, os.path.join(self.fake, "docker.py")],
                              state=os.path.join(t, "state"), clock=lambda: self.now)
        self.n = 0

    def tearDown(self):
        self.tmp.cleanup()

    def rid(self):
        self.n += 1
        return "20261214-013000-%08x" % self.n

    def ask(self, action, service=None, tail=100, **extra):
        rid = self.rid()
        body = {"id": rid, "action": action, "service": service, "tail": tail, "by": "test", "at": "now"}
        body.update(extra)
        with open(os.path.join(self.req, rid + ".json"), "w") as f:
            json.dump(body, f)
        return rid

    def answer(self, rid):
        path = os.path.join(self.res, rid + ".json")
        if not os.path.exists(path):
            return None
        with open(path) as f:
            return json.load(f)

    def calls(self):
        try:
            with open(os.path.join(self.fake, "calls.log")) as f:
                return [json.loads(l) for l in f]
        except FileNotFoundError:
            return []

    def actions(self):
        return [c[0] for c in self.calls()]

    def test_ps_lists_only_allowed_services(self):
        rid = self.ask("ps")
        dock.run_once(self.host)
        ans = self.answer(rid)
        self.assertTrue(ans["ok"])
        rows = {r["service"]: r for r in ans["services"]}
        self.assertEqual(sorted(rows), sorted(dock.SERVICES))
        self.assertNotIn("claude-rc", rows)
        self.assertEqual(rows["loops"]["state"], "exited")
        self.assertEqual(rows["ntfy"]["state"], "absent")

    def test_ps_finds_containers_by_compose_labels(self):
        self.ask("ps")
        dock.run_once(self.host)
        ps = self.calls()[0]
        self.assertIn("label=com.docker.compose.project=jarvis", ps)

    def test_restart_restarts_that_service_only(self):
        rid = self.ask("restart", "dashboard")
        dock.run_once(self.host)
        self.assertEqual(self.answer(rid), {"id": rid, "ok": True, "restarted": "dashboard"})
        restarts = [c for c in self.calls() if c[0] == "restart"]
        self.assertEqual(restarts, [["restart", "-t", "10", "c-dash"]])

    def test_a_second_restart_within_two_minutes_is_refused(self):
        self.ask("restart", "dashboard")
        dock.run_once(self.host)
        self.now += 60
        rid = self.ask("restart", "dashboard")
        dock.run_once(self.host)
        self.assertFalse(self.answer(rid)["ok"])
        self.assertEqual(self.actions().count("restart"), 1)
        self.now += 61
        rid = self.ask("restart", "dashboard")
        dock.run_once(self.host)
        self.assertTrue(self.answer(rid)["ok"])

    def test_services_off_the_allowlist_get_no_docker_call(self):
        for svc in ("claude-rc", "wa-pill", "tech-services", "../x", None):
            for action in ("restart", "logs"):
                rid = self.ask(action, svc)
                dock.run_once(self.host)
                ans = self.answer(rid)
                self.assertFalse(ans["ok"], (svc, action))
                self.assertEqual(ans["error"], "service not allowed")
        self.assertEqual(self.calls(), [])

    def test_logs_tail_is_capped_at_500(self):
        rid = self.ask("logs", "loops", tail=99999)
        dock.run_once(self.host)
        ans = self.answer(rid)
        self.assertTrue(ans["ok"])
        self.assertEqual(len(ans["log"].splitlines()), 500)
        logs = [c for c in self.calls() if c[0] == "logs"]
        self.assertEqual(logs, [["logs", "--tail", "500", "--timestamps", "c-loops"]])

    def test_bad_requests_are_answered_no_without_docker(self):
        cases = {
            "bad action": dict(action="exec"),
            "tail as text": dict(action="logs", service="loops", tail="5; rm -rf /"),
        }
        rids = {}
        for name, kw in cases.items():
            rid = self.rid()
            body = {"id": rid, "service": None, "tail": 100}
            body.update(kw)
            with open(os.path.join(self.req, rid + ".json"), "w") as f:
                json.dump(body, f)
            rids[name] = rid
        mismatch = self.rid()
        with open(os.path.join(self.req, mismatch + ".json"), "w") as f:
            json.dump({"id": "20990101-000000-deadbeef", "action": "ps"}, f)
        notjson = self.rid()
        with open(os.path.join(self.req, notjson + ".json"), "w") as f:
            f.write("{nope")
        dock.run_once(self.host)
        for rid in list(rids.values()) + [mismatch, notjson]:
            self.assertFalse(self.answer(rid)["ok"], rid)
        self.assertEqual(self.calls(), [])

    def test_symlinks_big_and_old_files_are_dropped_unanswered(self):
        target = os.path.join(self.tmp.name, "secret")
        with open(target, "w") as f:
            json.dump({"action": "ps"}, f)
        link = self.rid()
        os.symlink(target, os.path.join(self.req, link + ".json"))
        big = self.rid()
        with open(os.path.join(self.req, big + ".json"), "w") as f:
            f.write(json.dumps({"id": big, "action": "ps", "pad": "x" * 5000}))
        old = self.ask("ps")
        t = time.time() - 600
        os.utime(os.path.join(self.req, old + ".json"), (t, t))
        fifo = self.rid()
        os.mkfifo(os.path.join(self.req, fifo + ".json"))
        dock.run_once(self.host)
        for rid in (link, big, old, fifo):
            self.assertIsNone(self.answer(rid), rid)
        self.assertEqual(self.calls(), [])
        self.assertEqual(os.listdir(self.req), [])
        self.assertTrue(os.path.exists(target))

    def test_a_request_is_handled_once(self):
        self.ask("restart", "loops")
        dock.run_once(self.host)
        self.now += 600
        self.assertEqual(dock.run_once(self.host), 0)
        self.assertEqual(self.actions().count("restart"), 1)

    def test_a_withdrawn_request_is_never_acted_on(self):
        rid = self.ask("restart", "loops")
        os.remove(os.path.join(self.req, rid + ".json"))  # what dock.py does after its wait
        dock.run_once(self.host)
        self.assertIsNone(self.answer(rid))
        self.assertEqual(self.calls(), [])

    def test_other_names_are_left_alone(self):
        for name in ("notes.txt", ".20261214-013000-00000001.tmp", "20261214-013000-zz.json"):
            with open(os.path.join(self.req, name), "w") as f:
                f.write("{}")
        dock.run_once(self.host)
        self.assertEqual(len(os.listdir(self.req)), 3)
        self.assertFalse(os.path.exists(self.res))

    def test_answers_are_whole_files_with_no_temp_left(self):
        rid = self.ask("ps")
        dock.run_once(self.host)
        self.assertEqual(os.listdir(self.res), [rid + ".json"])
        mode = stat.S_IMODE(os.stat(os.path.join(self.res, rid + ".json")).st_mode)
        self.assertEqual(mode, 0o644)

    def test_answers_nobody_read_are_cleared_after_ten_minutes(self):
        os.makedirs(self.res)
        stale, fresh = (os.path.join(self.res, n) for n in ("20261214-000000-00000aaa.json", "20261214-000000-00000bbb.json"))
        for p in (stale, fresh):
            with open(p, "w") as f:
                f.write("{}")
        t = time.time() - 700
        os.utime(stale, (t, t))
        dock.run_once(self.host)
        self.assertFalse(os.path.exists(stale))
        self.assertTrue(os.path.exists(fresh))

    def test_symlinked_dock_dirs_are_refused(self):
        elsewhere = os.path.join(self.tmp.name, "elsewhere")
        os.makedirs(elsewhere)
        old = os.path.join(elsewhere, "keep.json")
        with open(old, "w") as f:
            f.write("{}")
        t = time.time() - 7000
        os.utime(old, (t, t))
        os.symlink(elsewhere, self.res)
        rid = self.ask("ps")
        dock.run_once(self.host)
        self.assertTrue(os.path.exists(old))
        self.assertEqual(os.listdir(elsewhere), ["keep.json"])
        self.assertTrue(os.path.exists(os.path.join(self.req, rid + ".json")))  # untouched
        self.assertEqual(self.calls(), [])

    def test_only_id_named_answers_are_cleared(self):
        os.makedirs(self.res)
        other = os.path.join(self.res, "config.json")
        with open(other, "w") as f:
            f.write("{}")
        t = time.time() - 7000
        os.utime(other, (t, t))
        dock.run_once(self.host)
        self.assertTrue(os.path.exists(other))

    def test_ps_ignores_the_service_field(self):
        rid = self.ask("ps", "x\njarvis-dock: forged line")
        dock.run_once(self.host)
        self.assertTrue(self.answer(rid)["ok"])

    def test_deeply_nested_json_is_a_no(self):
        rid = self.rid()
        with open(os.path.join(self.req, rid + ".json"), "w") as f:
            f.write("[" * 1900 + "]" * 1900)
        dock.run_once(self.host)
        self.assertFalse(self.answer(rid)["ok"])

    def test_no_container_is_a_clear_no(self):
        rid = self.ask("restart", "agentbridge")
        dock.run_once(self.host)
        self.assertEqual(self.answer(rid)["error"], "no container for agentbridge")
        self.assertNotIn("restart", self.actions())

    def test_allowlist_matches_the_app(self):
        # jarvis-brain scripts/dock.py SERVICES; a change there needs one here.
        self.assertEqual(dock.SERVICES, ("claude-jobs", "dashboard", "loops", "pcbridge", "agentbridge", "ntfy"))


if __name__ == "__main__":
    unittest.main(verbosity=1)
