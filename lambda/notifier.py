"""Notifier for the Jarvis watchdog (M8, task 8.3).

Two ways in:
  - SNS: a CloudWatch alarm changed state (ALARM or OK);
  - EventBridge Scheduler every 3 hours with {"reminder": true}: repeat what is
    still in ALARM.
It turns the alarm states into ONE plain line (triage: which part broke) and
posts it to a secret topic on public ntfy.sh, so it reaches the phone even when
the VPS, its tunnel or its own ntfy are down.

Alert text is built from fixed strings only. Nothing from the alarm payload, the
vault or the server is copied into it, because ntfy.sh can read what it carries.
The topic name is read from SSM and never logged.
"""

import json
import os
import urllib.error
import urllib.request

PREFIX = "jarvis-watchdog-"
PLACEHOLDER_PREFIX = "placeholder"
TIMEOUT_S = 5

# Alarm name (without the prefix) -> what it means, one fixed line.
SUBJECTS = {
    "rc-offline-or-login": "Claude Remote Control is offline, or its login ends soon",
    "token-failing": "The background-jobs token is failing: jobs can't run",
    "disk-high": "The server's disk is nearly full",
}

TRIAGE_ALARMS = ("beat-missing", "dashboard-down", "ntfy-down")


def short(alarm_name):
    return alarm_name[len(PREFIX):] if alarm_name.startswith(PREFIX) else alarm_name


def is_alarm(states, key):
    return states.get(key) == "ALARM"


def triage(states):
    """One line for the heartbeat/probe family, or None when none of them is in
    ALARM. states maps the short alarm name to ALARM / OK / INSUFFICIENT_DATA."""
    beat = is_alarm(states, "beat-missing")
    dash = is_alarm(states, "dashboard-down")
    ntfy = is_alarm(states, "ntfy-down")
    if beat and dash:
        return "VPS looks down: no heartbeat, dashboard unreachable"
    if beat:
        return "pcbridge or Docker metrics stopped; the site is up"
    if dash:
        return "Tunnel or Access broken; server is alive"
    if ntfy:
        return "ntfy is down: Jarvis pushes are not arriving"
    return None


def subject_for(name, states):
    """The fixed line for one alarm, given every alarm's state."""
    if name in TRIAGE_ALARMS:
        return triage(states) or "Watchdog check %s" % name
    # An alarm this code doesn't know: say so, never echo its name.
    return SUBJECTS.get(name) or "A watchdog alarm fired (see the CloudWatch dashboard jarvis-ops)"


def compose(name, new_state, states):
    """(title, body, priority) for one state change. name is the short name."""
    if new_state == "ALARM":
        return "Jarvis alert", subject_for(name, states), "4"
    if new_state == "OK":
        # Recovered: name the part that came back, from the alarm itself.
        what = {
            "beat-missing": "heartbeat is back",
            "dashboard-down": "dashboard probe is OK again",
            "ntfy-down": "ntfy probe is OK again",
        }.get(name)
        body = "Recovered: " + (what or SUBJECTS.get(name, "a watchdog alarm cleared"))
        return "Jarvis recovered", body, "3"
    return None


def reminders(states):
    """Lines for everything still in ALARM, the triage family counted once."""
    lines = []
    tri = triage(states)
    if tri:
        lines.append(tri)
    for name, state in sorted(states.items()):
        if state == "ALARM" and name in SUBJECTS:
            lines.append(SUBJECTS[name])
    return ["Still: " + line for line in lines]


def get_states(cloudwatch):
    states = {}
    token = None
    while True:
        kwargs = {"AlarmNamePrefix": PREFIX, "AlarmTypes": ["MetricAlarm"], "MaxRecords": 50}
        if token:
            kwargs["NextToken"] = token
        resp = cloudwatch.describe_alarms(**kwargs)
        for a in resp.get("MetricAlarms", []):
            states[short(a["AlarmName"])] = a["StateValue"]
        token = resp.get("NextToken")
        if not token:
            return states


def read_topic(ssm, param):
    value = ssm.get_parameter(Name=param, WithDecryption=True)["Parameter"]["Value"].strip()
    if not value or value.startswith(PLACEHOLDER_PREFIX):
        return ""
    return value


def post_ntfy(base_url, topic, title, body, priority, timeout=TIMEOUT_S):
    req = urllib.request.Request(
        "%s/%s" % (base_url.rstrip("/"), topic),
        data=body.encode("utf-8"),
        headers={"Title": title, "Priority": priority, "User-Agent": "jarvis-watchdog-notifier"},
        method="POST",
    )
    with urllib.request.urlopen(req, timeout=timeout) as resp:
        return resp.status


def messages_for_event(event, states):
    """The (title, body, priority) tuples an incoming event asks for."""
    if event.get("reminder") is True:
        return [("Jarvis alert", line, "3") for line in reminders(states)]
    out = []
    for rec in event.get("Records", []):
        try:
            msg = json.loads(rec["Sns"]["Message"])
            name = short(str(msg["AlarmName"]))
            new_state = str(msg["NewStateValue"])
        except (KeyError, ValueError, TypeError):
            continue  # not a CloudWatch alarm message: say nothing
        # The event's own state is newer than what DescribeAlarms may still show.
        merged = dict(states)
        merged[name] = new_state
        m = compose(name, new_state, merged)
        if m:
            out.append(m)
    return out


def run(env, event, ssm, cloudwatch, post=post_ntfy):
    states = get_states(cloudwatch)
    msgs = messages_for_event(event, states)
    if not msgs:
        print(json.dumps({"sent": 0}))
        return {"sent": 0}
    topic = read_topic(ssm, env["NTFY_TOPIC_PARAM"])
    if not topic:
        # Not set up yet (8.4). Skipping is not a failure: SNS would retry it.
        print(json.dumps({"sent": 0, "skipped": "topic not set"}))
        return {"sent": 0, "skipped": "topic not set"}
    for title, body, priority in msgs:
        post(env["NTFY_BASE_URL"], topic, title, body, priority)
    print(json.dumps({"sent": len(msgs), "lines": [m[1] for m in msgs]}))
    return {"sent": len(msgs)}


def handler(event, context):  # pragma: no cover - thin wiring, run() is tested
    import boto3

    return run(os.environ, event, boto3.client("ssm"), boto3.client("cloudwatch"))
