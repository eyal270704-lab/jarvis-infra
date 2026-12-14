#!/usr/bin/env python3
"""Host side of jarvis-brain's scripts/dock.py (ps, logs, restart; no Docker socket in any
container). Run as root by jarvis-dock.path and jarvis-dock.timer. Contract and threat
model: docs/app-contract.md, "Docker control". Requests are untrusted: as in jarvis-deploy,
root never opens a file in the checkout; APP_HELPER does that as the app user.
"""
import json
import os
import re
import subprocess
import sys
import time

CONF = "/etc/jarvis/jarvis.conf"
STATE = "/var/lib/jarvis-dock"
APP_USER = "jarvis-app"
PROJECT = "jarvis"
# = SERVICES in jarvis-brain scripts/dock.py. Never claude-rc, wa-pill or tech-services.
SERVICES = ("claude-jobs", "dashboard", "loops", "pcbridge", "agentbridge", "ntfy")
ACTIONS = ("ps", "logs", "restart")
TAIL_CAP = 500
ID_RE = re.compile(r"^[0-9]{8}-[0-9]{6}-[0-9a-f]{8}$")
MAX_REQ = 4096          # bytes in one request file
MAX_AGE = 120           # seconds; older requests are dropped unanswered
MAX_PER_RUN = 20        # requests handled per pass
RESTART_GAP = 120       # seconds between restarts of one service
LOG_CAP = 256 * 1024    # bytes of log in one answer

# Runs as the app user. take: claim pending requests (rename to .taken-, so a withdrawn
# one is never acted on), print [{id, body} | {id, skip}]. put <id>: stdin to res/<id>.json.
APP_HELPER = r'''
import json, os, stat, sys, tempfile, time
MAX_REQ, MAX_AGE, MAX_PER_RUN = %d, %d, %d
ID_RE = __import__("re").compile(%r)
cmd, base = sys.argv[1], sys.argv[2]
req, res = os.path.join(base, "req"), os.path.join(base, "res")
for p in (base, req, res):  # a container could point these elsewhere
    if os.path.islink(p):
        sys.exit("symlink: " + p)
if cmd == "take":
    out = []
    try:
        names = sorted(os.listdir(req))
    except FileNotFoundError:
        names = []
    for n in names:
        if len(out) >= MAX_PER_RUN:
            break
        if not n.endswith(".json") or not ID_RE.match(n[:-5]):
            continue
        rid, taken = n[:-5], os.path.join(req, ".taken-" + n)
        try:
            os.rename(os.path.join(req, n), taken)
        except OSError:
            continue  # withdrawn just now, or not ours to move
        try:
            fd = os.open(taken, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
            try:
                st = os.fstat(fd)
                if not stat.S_ISREG(st.st_mode):
                    out.append({"id": rid, "skip": "not a plain file"})
                elif st.st_size > MAX_REQ:
                    out.append({"id": rid, "skip": "over %%d bytes" %% MAX_REQ})
                elif time.time() - st.st_mtime > MAX_AGE:
                    out.append({"id": rid, "skip": "older than %%d s" %% MAX_AGE})
                else:
                    out.append({"id": rid, "body": os.read(fd, MAX_REQ + 1).decode("utf-8", "replace")})
            finally:
                os.close(fd)
        except OSError as e:
            out.append({"id": rid, "skip": "unreadable (%%s)" %% e.__class__.__name__})
        try:
            os.unlink(taken)
        except OSError:
            pass
    try:  # answers nobody picked up (the app stopped waiting)
        for n in os.listdir(res):
            p = os.path.join(res, n)
            if n.endswith(".json") and ID_RE.match(n[:-5]) and time.time() - os.lstat(p).st_mtime > 600:
                os.unlink(p)
    except OSError:
        pass
    json.dump(out, sys.stdout)
elif cmd == "put":
    rid = sys.argv[3]
    if not ID_RE.match(rid):
        sys.exit(2)
    os.makedirs(res, exist_ok=True)
    fd, tmp = tempfile.mkstemp(dir=res, prefix=".res.")
    try:
        with os.fdopen(fd, "wb") as f:
            f.write(sys.stdin.buffer.read())
        os.chmod(tmp, 0o644)
        os.replace(tmp, os.path.join(res, rid + ".json"))
    except BaseException:
        os.unlink(tmp)
        raise
''' % (MAX_REQ, MAX_AGE, MAX_PER_RUN, ID_RE.pattern)


def log(msg):
    print("jarvis-dock: " + msg, flush=True)


def clean(s, n=60):
    """A string from a request, safe to log."""
    return re.sub(r"[^A-Za-z0-9 ._:/=()-]", "?", str(s))[:n]


def app_dir(conf=CONF):
    with open(conf, encoding="utf-8") as f:
        for line in f:
            k, _, v = line.strip().partition("=")
            if k == "APP_DIR":
                return v.strip().strip('"')
    raise SystemExit("jarvis-dock: no APP_DIR in " + conf)


class Host:
    """What the handler needs from the machine. Tests swap as_app (run as self) and docker (a fake)."""

    def __init__(self, base, as_app=None, docker=("docker",), state=STATE, clock=time.time):
        self.base = base
        self.as_app = list(as_app if as_app is not None else ["runuser", "-u", APP_USER, "--", "env", "HOME=/var/lib/jarvis-app"])
        self.docker = list(docker)
        self.state = state
        self.clock = clock

    def helper(self, *args, data=None, timeout=10):
        cmd = self.as_app + ["timeout", str(timeout), sys.executable or "python3", "-I", "-S", "-c", APP_HELPER, *args]
        return subprocess.run(cmd, input=data, capture_output=True, timeout=timeout + 5)

    def take(self):
        try:
            p = self.helper("take", self.base)
        except subprocess.TimeoutExpired:
            log("reading requests timed out")
            return []
        if p.returncode != 0:
            log("could not read requests: %s" % clean(p.stderr.decode("utf-8", "replace")[-200:], 200))
            return []
        try:
            out = json.loads(p.stdout[: MAX_PER_RUN * (6 * MAX_REQ + 200)].decode("utf-8"))
        except ValueError:
            log("request list was not JSON")
            return []
        return out if isinstance(out, list) else []

    def put(self, rid, answer):
        data = json.dumps(answer).encode("utf-8")
        try:
            p = self.helper("put", self.base, rid, data=data)
        except subprocess.TimeoutExpired:
            log("%s: writing the answer timed out" % rid)
            return
        if p.returncode != 0:
            log("%s: could not write the answer" % rid)

    def run_docker(self, args, timeout):
        return subprocess.run(self.docker + args, capture_output=True, timeout=timeout)

    def containers(self, service=None):
        """[(service, state, status, id)] of project jarvis, from the compose labels."""
        args = ["ps", "--all", "--no-trunc", "--filter", "label=com.docker.compose.project=" + PROJECT]
        if service:
            args += ["--filter", "label=com.docker.compose.service=" + service]
        args += ["--format", '{{.Label "com.docker.compose.service"}}\t{{.State}}\t{{.Status}}\t{{.ID}}']
        p = self.run_docker(args, 20)
        if p.returncode != 0:
            raise RuntimeError("docker ps failed")
        rows = []
        for line in p.stdout.decode("utf-8", "replace").splitlines():
            parts = line.split("\t")
            if len(parts) == 4 and (service is None or parts[0] == service):
                rows.append(tuple(parts))
        return rows

    def last_restart(self, service):
        try:
            return os.stat(os.path.join(self.state, "restart-" + service)).st_mtime
        except FileNotFoundError:
            return 0.0

    def mark_restart(self, service):
        os.makedirs(self.state, mode=0o700, exist_ok=True)
        path = os.path.join(self.state, "restart-" + service)
        with open(path, "w", encoding="utf-8"):
            pass
        now = self.clock()
        os.utime(path, (now, now))


def validate(rid, body):
    """(request dict, None) or (None, error)."""
    try:
        req = json.loads(body)
    except (ValueError, RecursionError):
        return None, "not JSON"
    if not isinstance(req, dict):
        return None, "not a JSON object"
    if req.get("id") != rid:
        return None, "id doesn't match the file name"
    action = req.get("action")
    if action not in ACTIONS:
        return None, "unknown action"
    service = req.get("service")
    if action == "ps":
        service = None
    elif service not in SERVICES:
        return None, "service not allowed"
    tail = req.get("tail", 100)
    if isinstance(tail, bool) or not isinstance(tail, int):
        return None, "tail is not an integer"
    return {"action": action, "service": service, "tail": max(1, min(tail, TAIL_CAP)),
            "by": clean(req.get("by", "?"), 40)}, None


def handle(host, rid, req):
    """The answer for one valid request."""
    action, service = req["action"], req["service"]
    if action == "ps":
        found = {}
        for svc, state, status, _ in host.containers():
            if svc in SERVICES:
                found.setdefault(svc, {"service": svc, "state": state, "status": status})
        rows = [found.get(s, {"service": s, "state": "absent", "status": ""}) for s in SERVICES]
        return {"id": rid, "ok": True, "services": rows}
    rows = host.containers(service)
    if not rows:
        return {"id": rid, "ok": False, "error": "no container for %s" % service}
    if action == "logs":
        p = host.run_docker(["logs", "--tail", str(req["tail"]), "--timestamps", rows[0][3]], 20)
        out = (p.stdout + p.stderr)[-LOG_CAP:]
        if p.returncode != 0:
            return {"id": rid, "ok": False, "error": "docker logs failed"}
        return {"id": rid, "ok": True, "log": out.decode("utf-8", "replace")}
    wait = RESTART_GAP - (host.clock() - host.last_restart(service))
    if wait > 0:
        return {"id": rid, "ok": False, "error": "%s was restarted less than %d s ago; try in %d s" % (service, RESTART_GAP, int(wait) + 1)}
    host.mark_restart(service)
    ids = [r[3] for r in rows]
    p = host.run_docker(["restart", "-t", "10", *ids], 90)
    if p.returncode != 0:
        return {"id": rid, "ok": False, "error": "docker restart failed"}
    return {"id": rid, "ok": True, "restarted": service}


def run_once(host):
    """Handle every pending request once. Returns how many were taken."""
    taken = host.take()
    for item in taken:
        rid = item.get("id") if isinstance(item, dict) else None
        if not isinstance(rid, str) or not ID_RE.match(rid):
            continue
        if "skip" in item:
            log("%s: dropped, %s" % (rid, clean(item["skip"])))
            continue
        req, err = validate(rid, item.get("body", ""))
        if err:
            answer = {"id": rid, "ok": False, "error": err}
            log("%s: refused, %s" % (rid, err))
        else:
            try:
                answer = handle(host, rid, req)
            except (RuntimeError, subprocess.TimeoutExpired, OSError) as e:
                answer = {"id": rid, "ok": False, "error": "host error: %s" % e.__class__.__name__}
            log("%s: %s %s by %s -> %s" % (rid, req["action"], req["service"] or "", req["by"],
                                           "ok" if answer.get("ok") else clean(answer.get("error"), 120)))
        host.put(rid, answer)
    return len(taken)


def main():
    base = os.path.join(app_dir(), ".jarvis", "dock")
    host = Host(base)
    for _ in range(3):  # requests that arrive while this runs; the timer catches the rest
        if not run_once(host):
            break
    return 0


if __name__ == "__main__":
    sys.exit(main())
