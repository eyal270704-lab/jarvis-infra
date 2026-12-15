#!/usr/bin/env python3
"""Tests for the version diff in files/jarvis-secrets.py (why it makes ~0 KMS calls).

No AWS, no root: a fake SSM client records every call, so the tests can assert that
the listing never decrypts and that only changed parameters are decrypted.
"""
import importlib.util
import os
import sys
import types
import unittest

sys.dont_write_bytecode = True
for name in ("boto3", "botocore", "botocore.exceptions"):  # CI has no boto3
    if name not in sys.modules:
        try:
            __import__(name)
        except ImportError:
            sys.modules[name] = types.ModuleType(name)
if not hasattr(sys.modules["botocore.exceptions"], "BotoCoreError"):
    sys.modules["botocore.exceptions"].BotoCoreError = type("BotoCoreError", (Exception,), {})
    sys.modules["botocore.exceptions"].ClientError = type("ClientError", (Exception,), {})

HERE = os.path.dirname(os.path.abspath(__file__))
spec = importlib.util.spec_from_file_location("jarvis_secrets", os.path.join(HERE, "..", "files", "jarvis-secrets.py"))
sec = importlib.util.module_from_spec(spec)
spec.loader.exec_module(sec)

PREFIX = "/jarvis/app"


class FakeSSM:
    def __init__(self, params):
        self.params = params  # rel name -> (version, value)
        self.calls = []

    def get_paginator(self, op):
        assert op == "get_parameters_by_path"
        outer = self

        class Pager:
            def paginate(self, **kw):
                outer.calls.append(("list", kw["WithDecryption"]))
                items = [{"Name": "%s/%s" % (PREFIX, n), "Version": v} for n, (v, _) in outer.params.items()]
                yield {"Parameters": items[:2]}
                yield {"Parameters": items[2:]}

        return Pager()

    def get_parameters(self, Names, WithDecryption):
        self.calls.append(("get", WithDecryption, len(Names)))
        assert len(Names) <= 10
        return {"Parameters": [{"Name": n, "Value": self.params[n[len(PREFIX) + 1:]][1]} for n in Names],
                "InvalidParameters": []}


PARAMS = {
    "host/tunnel_token": (3, "tok"),
    "host/deploy_key": (1, "key"),
    "env/agent/A": (2, "a"),
    "env/agent/B": (1, "b"),
    "env/dash/C": (5, "c"),
}


class DiffTest(unittest.TestCase):
    def test_listing_never_decrypts(self):
        ssm = FakeSSM(PARAMS)
        v = sec.list_versions(ssm, PREFIX)
        self.assertEqual(v["env/dash/C"], 5)
        self.assertEqual(len(v), 5)
        self.assertEqual(ssm.calls, [("list", False)])

    def test_nothing_changed_fetches_nothing(self):
        v = {n: ver for n, (ver, _) in PARAMS.items()}
        self.assertEqual(sec.plan_fetch(v, dict(v)), [])

    def test_first_run_fetches_everything(self):
        v = {n: ver for n, (ver, _) in PARAMS.items()}
        self.assertEqual(sec.plan_fetch(v, {}), sorted(v))

    def test_changed_host_param_fetches_only_it(self):
        v = {n: ver for n, (ver, _) in PARAMS.items()}
        state = dict(v, **{"host/tunnel_token": 2})
        self.assertEqual(sec.plan_fetch(v, state), ["host/tunnel_token"])

    def test_changed_env_param_fetches_its_whole_group(self):
        v = {n: ver for n, (ver, _) in PARAMS.items()}
        state = dict(v, **{"env/agent/A": 1})
        self.assertEqual(sec.plan_fetch(v, state), ["env/agent/A", "env/agent/B"])

    def test_removed_env_param_refetches_its_group(self):
        v = {n: ver for n, (ver, _) in PARAMS.items()}
        state = dict(v, **{"env/agent/Z": 1})
        self.assertEqual(sec.plan_fetch(v, state), ["env/agent/A", "env/agent/B"])

    def test_force_fetches_everything(self):
        v = {n: ver for n, (ver, _) in PARAMS.items()}
        self.assertEqual(sec.plan_fetch(v, dict(v), force=True), sorted(v))

    def test_fetch_in_batches_of_ten(self):
        many = {"env/g/N%02d" % i: (1, "v%d" % i) for i in range(23)}
        ssm = FakeSSM(many)
        got = sec.fetch_values(ssm, PREFIX, sorted(many))
        self.assertEqual(len(got), 23)
        self.assertEqual([c[2] for c in ssm.calls], [10, 10, 3])
        self.assertTrue(all(c[1] is True for c in ssm.calls))

    def test_vanished_parameter_is_an_error(self):
        ssm = FakeSSM(PARAMS)
        ssm.get_parameters = lambda Names, WithDecryption: {"Parameters": [], "InvalidParameters": Names}
        with self.assertRaises(RuntimeError):
            sec.fetch_values(ssm, PREFIX, ["host/tunnel_token"])

    def test_state_file_missing_or_corrupt_means_empty(self):
        self.assertEqual(sec.load_state("/nonexistent/x.json"), {})
        import tempfile
        with tempfile.NamedTemporaryFile("w", suffix=".json", delete=False) as f:
            f.write("{nope")
        try:
            self.assertEqual(sec.load_state(f.name), {})
        finally:
            os.unlink(f.name)


if __name__ == "__main__":
    unittest.main(verbosity=1)
