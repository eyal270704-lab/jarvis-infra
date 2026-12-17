"""Unit tests for the watchdog Lambdas. No AWS calls, no network: every client is a fake."""

import json
import os
import sys
import unittest
import urllib.error
from unittest import mock

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))

import notifier  # noqa: E402
import prober  # noqa: E402

ENV_P = {
    "ACCESS_ID_PARAM": "/jarvis/watchdog/access_client_id",
    "ACCESS_SECRET_PARAM": "/jarvis/watchdog/access_client_secret",
    "DASHBOARD_URL": "https://dash.example/healthz",
    "NTFY_URL": "https://ntfy.example/v1/health",
}
ENV_N = {"NTFY_TOPIC_PARAM": "/jarvis/watchdog/ntfy_sh_topic", "NTFY_BASE_URL": "https://ntfy.sh"}
SECRET = "s3cr3t-value-xyz"
TOPIC = "topic-abc-123"


class FakeSsm:
    def __init__(self, values):
        self.values = values

    def get_parameters(self, Names, WithDecryption):
        assert WithDecryption is True
        return {"Parameters": [{"Name": n, "Value": self.values[n]} for n in Names if n in self.values]}

    def get_parameter(self, Name, WithDecryption):
        return {"Parameter": {"Value": self.values[Name]}}


class FakeCw:
    def __init__(self, alarms=None):
        self.alarms = alarms or {}
        self.put = []

    def put_metric_data(self, Namespace, MetricData):
        self.put.append((Namespace, MetricData))

    def describe_alarms(self, **kw):
        assert kw["AlarmNamePrefix"] == "jarvis-watchdog-"
        return {"MetricAlarms": [{"AlarmName": "jarvis-watchdog-" + k, "StateValue": v} for k, v in self.alarms.items()]}


def fetcher(dash=(200, "ok", ""), ntfy=(200, '{"healthy":true}', "")):
    calls = []

    def f(url, headers=None, timeout=5):
        calls.append((url, dict(headers or {})))
        return dash if "dash" in url else ntfy

    f.calls = calls
    return f


def metrics(cw):
    ns, data = cw.put[0]
    assert ns == "Jarvis/Probe"
    return {m["MetricName"]: m["Value"] for m in data}


class ProberTests(unittest.TestCase):
    def ssm(self, cid="id-1", sec=SECRET):
        return FakeSsm({ENV_P["ACCESS_ID_PARAM"]: cid, ENV_P["ACCESS_SECRET_PARAM"]: sec})

    def test_all_ok_sends_service_token_headers(self):
        cw, f = FakeCw(), fetcher()
        out = prober.run(ENV_P, self.ssm(), cw, f)
        m = metrics(cw)
        self.assertEqual((m["DashboardOk"], m["NtfyOk"]), (1.0, 1.0))
        self.assertIn("ProbeMs", m)
        dash_headers = f.calls[0][1]
        self.assertEqual(dash_headers["CF-Access-Client-Id"], "id-1")
        self.assertEqual(dash_headers["CF-Access-Client-Secret"], SECRET)
        self.assertNotIn("CF-Access-Client-Secret", f.calls[1][1])  # ntfy gets no token
        self.assertEqual(out["dashboard"], "ok")

    def test_dashboard_redirect_to_login_is_a_miss(self):
        cw = FakeCw()
        out = prober.run(ENV_P, self.ssm(), cw, fetcher(dash=(0, "", "http 302")))
        self.assertEqual(metrics(cw)["DashboardOk"], 0.0)
        self.assertEqual(metrics(cw)["NtfyOk"], 1.0)
        self.assertEqual(out["dashboard"], "http 302")

    def test_dashboard_non_200_is_a_miss(self):
        cw = FakeCw()
        prober.run(ENV_P, self.ssm(), cw, fetcher(dash=(503, "", "http 503")))
        self.assertEqual(metrics(cw)["DashboardOk"], 0.0)

    def test_ntfy_unhealthy_body_is_a_miss(self):
        cw = FakeCw()
        prober.run(ENV_P, self.ssm(), cw, fetcher(ntfy=(200, '{"healthy":false}', "")))
        self.assertEqual(metrics(cw)["NtfyOk"], 0.0)
        self.assertEqual(metrics(cw)["DashboardOk"], 1.0)

    def test_ntfy_garbage_body_is_a_miss(self):
        self.assertEqual(prober.check_ntfy("u", lambda *a, **k: (200, "<html>", "")), (False, "bad body"))

    def test_ntfy_timeout_is_a_miss(self):
        self.assertEqual(prober.check_ntfy("u", lambda *a, **k: (0, "", "timeout")), (False, "timeout"))

    def test_placeholder_token_is_a_miss_and_makes_no_request_to_dashboard(self):
        cw, f = FakeCw(), fetcher()
        out = prober.run(ENV_P, self.ssm(cid="placeholder: set it", sec="placeholder: set it"), cw, f)
        self.assertEqual(metrics(cw)["DashboardOk"], 0.0)
        self.assertEqual(out["dashboard"], "access token not set")
        self.assertTrue(all("dash" not in c[0] for c in f.calls))

    def test_missing_parameters_are_a_miss(self):
        cw = FakeCw()
        prober.run(ENV_P, FakeSsm({}), cw, fetcher())
        self.assertEqual(metrics(cw)["DashboardOk"], 0.0)

    def test_secret_never_printed(self):
        with mock.patch("builtins.print") as p:
            prober.run(ENV_P, self.ssm(), FakeCw(), fetcher())
        self.assertNotIn(SECRET, " ".join(str(c) for c in p.call_args_list))

    def test_fetch_maps_errors_without_leaking_headers(self):
        class Opener:
            def open(self, req, timeout):
                raise urllib.error.HTTPError(req.full_url, 403, "no", {}, None)

        with mock.patch("urllib.request.build_opener", return_value=Opener()):
            status, _body, reason = prober.fetch("https://x.example/", {"CF-Access-Client-Secret": SECRET})
        self.assertEqual((status, reason), (403, "http 403"))
        self.assertNotIn(SECRET, reason)

        class Slow:
            def open(self, req, timeout):
                raise TimeoutError()

        with mock.patch("urllib.request.build_opener", return_value=Slow()):
            self.assertEqual(prober.fetch("https://x.example/")[2], "timeout")

    def test_redirect_handler_refuses_to_follow(self):
        self.assertIsNone(prober._NoRedirect().redirect_request(None, None, 302, "", {}, "https://login"))


def sns(name, new, old="OK"):
    msg = {"AlarmName": "jarvis-watchdog-" + name, "NewStateValue": new, "OldStateValue": old, "AlarmDescription": "SECRET VAULT TEXT"}
    return {"Records": [{"Sns": {"Message": json.dumps(msg)}}]}


class NotifierTests(unittest.TestCase):
    def go(self, event, alarms, topic=TOPIC):
        sent = []
        ssm = FakeSsm({ENV_N["NTFY_TOPIC_PARAM"]: topic})
        out = notifier.run(ENV_N, event, ssm, FakeCw(alarms), lambda *a: sent.append(a))
        return out, sent

    def body(self, sent):
        return [s[3] for s in sent]

    def test_triage_row_vps_down(self):
        _, sent = self.go(sns("beat-missing", "ALARM"), {"beat-missing": "ALARM", "dashboard-down": "ALARM", "ntfy-down": "OK"})
        self.assertEqual(self.body(sent), ["VPS looks down: no heartbeat, dashboard unreachable"])

    def test_triage_row_pcbridge_stopped_site_up(self):
        _, sent = self.go(sns("beat-missing", "ALARM"), {"beat-missing": "OK", "dashboard-down": "OK"})
        self.assertEqual(self.body(sent), ["pcbridge or Docker metrics stopped; the site is up"])

    def test_triage_row_tunnel_or_access(self):
        _, sent = self.go(sns("dashboard-down", "ALARM"), {"beat-missing": "OK", "dashboard-down": "OK"})
        self.assertEqual(self.body(sent), ["Tunnel or Access broken; server is alive"])

    def test_triage_row_ntfy_down(self):
        _, sent = self.go(sns("ntfy-down", "ALARM"), {"beat-missing": "OK", "dashboard-down": "OK", "ntfy-down": "OK"})
        self.assertEqual(self.body(sent), ["ntfy is down: Jarvis pushes are not arriving"])

    def test_event_state_beats_stale_describe(self):
        # DescribeAlarms still shows OK for the alarm that just fired.
        _, sent = self.go(sns("beat-missing", "ALARM"), {"beat-missing": "OK", "dashboard-down": "ALARM"})
        self.assertEqual(self.body(sent), ["VPS looks down: no heartbeat, dashboard unreachable"])

    def test_ok_says_recovered(self):
        _, sent = self.go(sns("beat-missing", "OK", "ALARM"), {"beat-missing": "OK"})
        self.assertEqual(self.body(sent), ["Recovered: heartbeat is back"])
        self.assertEqual(sent[0][4], "3")

    def test_simple_alarms(self):
        for name, text in notifier.SUBJECTS.items():
            _, sent = self.go(sns(name, "ALARM"), {name: "ALARM"})
            self.assertEqual(self.body(sent), [text])
            _, sent = self.go(sns(name, "OK", "ALARM"), {name: "OK"})
            self.assertTrue(self.body(sent)[0].startswith("Recovered: "))

    def test_alarm_priority_is_high(self):
        _, sent = self.go(sns("disk-high", "ALARM"), {"disk-high": "ALARM"})
        self.assertEqual(sent[0][4], "4")

    def test_insufficient_data_says_nothing(self):
        out, sent = self.go(sns("disk-high", "INSUFFICIENT_DATA"), {})
        self.assertEqual((out["sent"], sent), (0, []))

    def test_alert_text_carries_nothing_from_the_payload(self):
        evil = {"AlarmName": "jarvis-watchdog-x; vault: my secret note", "NewStateValue": "ALARM", "AlarmDescription": "VAULT TEXT", "NewStateReason": "VAULT TEXT"}
        ev = {"Records": [{"Sns": {"Message": json.dumps(evil)}}]}
        _, sent = self.go(ev, {})
        text = " ".join(" ".join(s[2:4]) for s in sent)
        self.assertNotIn("VAULT", text)
        self.assertNotIn("secret", text)
        self.assertNotIn(";", text)

    def test_garbage_event_says_nothing(self):
        for ev in ({}, {"Records": [{"Sns": {"Message": "not json"}}]}, {"Records": [{"Sns": {"Message": "{}"}}]}):
            out, sent = self.go(ev, {})
            self.assertEqual(out["sent"], 0)
            self.assertEqual(sent, [])

    def test_reminder_repeats_only_what_is_in_alarm(self):
        _, sent = self.go({"reminder": True}, {"beat-missing": "ALARM", "dashboard-down": "OK", "disk-high": "ALARM", "token-failing": "OK"})
        self.assertEqual(
            self.body(sent),
            ["Still: pcbridge or Docker metrics stopped; the site is up", "Still: The server's disk is nearly full"],
        )

    def test_reminder_with_nothing_wrong_sends_nothing(self):
        out, sent = self.go({"reminder": True}, {"beat-missing": "OK", "disk-high": "OK"})
        self.assertEqual((out["sent"], sent), (0, []))

    def test_unset_topic_is_skipped_not_an_error(self):
        out, sent = self.go(sns("disk-high", "ALARM"), {"disk-high": "ALARM"}, topic="placeholder: set with aws ssm")
        self.assertEqual(out["skipped"], "topic not set")
        self.assertEqual(sent, [])

    def test_topic_goes_to_the_post_and_never_to_the_log(self):
        with mock.patch("builtins.print") as p:
            _, sent = self.go(sns("disk-high", "ALARM"), {"disk-high": "ALARM"})
        self.assertEqual(sent[0][1], TOPIC)
        self.assertNotIn(TOPIC, " ".join(str(c) for c in p.call_args_list))

    def test_post_failure_propagates_so_sns_retries(self):
        def boom(*a):
            raise urllib.error.URLError("down")

        with self.assertRaises(urllib.error.URLError):
            notifier.run(ENV_N, sns("disk-high", "ALARM"), FakeSsm({ENV_N["NTFY_TOPIC_PARAM"]: TOPIC}), FakeCw({"disk-high": "ALARM"}), boom)

    def test_post_ntfy_builds_the_request(self):
        seen = {}

        class Resp:
            status = 200

            def __enter__(self):
                return self

            def __exit__(self, *a):
                return False

        def fake_open(req, timeout):
            seen["url"], seen["data"], seen["h"] = req.full_url, req.data, dict(req.header_items())
            return Resp()

        with mock.patch("urllib.request.urlopen", fake_open):
            notifier.post_ntfy("https://ntfy.sh/", TOPIC, "Jarvis alert", "hello", "4")
        self.assertEqual(seen["url"], "https://ntfy.sh/" + TOPIC)
        self.assertEqual(seen["data"], b"hello")
        self.assertEqual(seen["h"]["Priority"], "4")

    def test_every_alarm_message_is_ascii(self):
        lines = list(notifier.SUBJECTS.values()) + [notifier.triage({"beat-missing": "ALARM"}), notifier.triage({"ntfy-down": "ALARM"})]
        for line in lines:
            line.encode("ascii")


if __name__ == "__main__":
    unittest.main()
