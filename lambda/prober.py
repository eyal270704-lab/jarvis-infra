"""Outside prober for the Jarvis watchdog (M8, task 8.3).

EventBridge Scheduler runs this every 5 minutes. It checks, from AWS:
  - the dashboard's /healthz through Cloudflare Access with a service token
    (the real path a phone takes: DNS, tunnel, Access, container);
  - ntfy's public /v1/health (if ntfy is down, nothing on the server can warn).
It writes DashboardOk, NtfyOk and ProbeMs (dashboard latency, ms) to the
CloudWatch namespace Jarvis/Probe in one PutMetricData call. The alarms
(dashboard-down, ntfy-down) fail only after two misses in a row.

Standard library plus boto3 (already in the Lambda runtime). Nothing secret is
logged: a failure is recorded as a short reason such as "http 403" or "timeout".
"""

import json
import os
import time
import urllib.error
import urllib.request

NAMESPACE = "Jarvis/Probe"
TIMEOUT_S = 5
# Written by bootstrap as "placeholder: ..." until the value is set.
PLACEHOLDER_PREFIX = "placeholder"


class _NoRedirect(urllib.request.HTTPRedirectHandler):
    """Access answers a missing or wrong token with a 302 to its login page:
    that is a failed probe, not something to follow."""

    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None


def fetch(url, headers=None, timeout=TIMEOUT_S):
    """GET url. Returns (status, body_text, reason). status 0 = no answer."""
    req = urllib.request.Request(url, headers=headers or {}, method="GET")
    opener = urllib.request.build_opener(_NoRedirect)
    try:
        with opener.open(req, timeout=timeout) as resp:
            return resp.status, resp.read(4096).decode("utf-8", "replace"), ""
    except urllib.error.HTTPError as e:
        return e.code, "", "http %d" % e.code
    except TimeoutError:
        return 0, "", "timeout"
    except (urllib.error.URLError, OSError) as e:
        reason = getattr(e, "reason", e)
        if isinstance(reason, TimeoutError):
            return 0, "", "timeout"
        return 0, "", "network %s" % type(reason).__name__


def check_dashboard(url, client_id, client_secret, fetch_fn=fetch):
    """(ok, latency_ms, reason). Needs a 200 with the service-token headers."""
    if not client_id or not client_secret or client_id.startswith(PLACEHOLDER_PREFIX) or client_secret.startswith(PLACEHOLDER_PREFIX):
        return False, 0, "access token not set"
    headers = {
        "CF-Access-Client-Id": client_id,
        "CF-Access-Client-Secret": client_secret,
        "User-Agent": "jarvis-watchdog-prober",
    }
    t0 = time.monotonic()
    status, _body, reason = fetch_fn(url, headers)
    ms = int((time.monotonic() - t0) * 1000)
    if status == 200:
        return True, ms, ""
    return False, ms, reason or "http %d" % status


def check_ntfy(url, fetch_fn=fetch):
    """(ok, reason). ntfy answers {"healthy": true} on /v1/health."""
    status, body, reason = fetch_fn(url, {"User-Agent": "jarvis-watchdog-prober"})
    if status != 200:
        return False, reason or "http %d" % status
    try:
        healthy = json.loads(body).get("healthy") is True
    except (ValueError, AttributeError):
        return False, "bad body"
    return (True, "") if healthy else (False, "not healthy")


def metric_data(dashboard_ok, ntfy_ok, probe_ms):
    return [
        {"MetricName": "DashboardOk", "Value": 1.0 if dashboard_ok else 0.0, "Unit": "Count"},
        {"MetricName": "NtfyOk", "Value": 1.0 if ntfy_ok else 0.0, "Unit": "Count"},
        {"MetricName": "ProbeMs", "Value": float(probe_ms), "Unit": "Milliseconds"},
    ]


def read_secrets(ssm, id_param, secret_param):
    resp = ssm.get_parameters(Names=[id_param, secret_param], WithDecryption=True)
    values = {p["Name"]: p["Value"] for p in resp.get("Parameters", [])}
    return values.get(id_param, ""), values.get(secret_param, "")


def run(env, ssm, cloudwatch, fetch_fn=fetch):
    client_id, client_secret = read_secrets(ssm, env["ACCESS_ID_PARAM"], env["ACCESS_SECRET_PARAM"])
    dash_ok, ms, dash_reason = check_dashboard(env["DASHBOARD_URL"], client_id, client_secret, fetch_fn)
    ntfy_ok, ntfy_reason = check_ntfy(env["NTFY_URL"], fetch_fn)
    cloudwatch.put_metric_data(Namespace=NAMESPACE, MetricData=metric_data(dash_ok, ntfy_ok, ms))
    result = {
        "dashboard": "ok" if dash_ok else dash_reason,
        "ntfy": "ok" if ntfy_ok else ntfy_reason,
        "ms": ms,
    }
    print(json.dumps(result))
    return result


def handler(event, context):  # pragma: no cover - thin wiring, run() is tested
    import boto3

    return run(os.environ, boto3.client("ssm"), boto3.client("cloudwatch"))
