#!/usr/bin/python3 -I
"""Fetch this server's secrets from SSM and put each one where it is used.

Credentials: IAM Roles Anywhere through aws_signing_helper (credential_process
in /etc/jarvis/aws/config), one-hour sessions. The role may read only
SSM_PREFIX/* and only from this server's IPs.

Layout under SSM_PREFIX (the contract with jarvis-brain, docs/app-contract.md):
  host/tunnel_token     -> /etc/cloudflared/tunnel.env (0600 root), restarts cloudflared
  host/client_cert      -> /etc/jarvis/pki/client.crt, once it matches our key (renewals)
  host/deploy_key       -> /run/jarvis/secrets/deploy_key (0400 jarvis-app)
  env/<group>/<NAME>    -> /run/jarvis/env/<group>.env (0600 root), NAME='value'
Plus /etc/jarvis/github_known_hosts copied to /run/jarvis/secrets/github_known_hosts
(0444), so compose can hand it to autosave from the one directory it may mount.

To keep KMS calls near zero, each run first lists the parameters WITHOUT
decryption (no KMS call; it returns each Version) and compares them with
VERSIONS_FILE. Only new or changed parameters are decrypted (get_parameters,
10 at a time); an env/<group> is fetched whole when any member changed or went
away, since its file is rebuilt from all of its values. `--force` decrypts
everything. VERSIONS_FILE lives in /run (tmpfs) like the files it describes,
so a reboot starts from empty and fetches everything.

A value that still starts with "placeholder" is treated as not set yet.
On any AWS error the files already in place stay as they are and the unit
fails, so systemd retries; nothing is half-written (atomic renames).
"""

import argparse
import hashlib
import json
import os
import pwd
import re
import subprocess
import sys
import tempfile

import boto3
from botocore.exceptions import BotoCoreError, ClientError

CONF = "/etc/jarvis/jarvis.conf"
APP_USER = "jarvis-app"
TUNNEL_ENV = "/etc/cloudflared/tunnel.env"
CLIENT_CERT = "/etc/jarvis/pki/client.crt"
CLIENT_KEY = "/etc/jarvis/pki/client.key"
SECRETS_DIR = "/run/jarvis/secrets"
ENV_DIR = "/run/jarvis/env"
FINGERPRINT = "/run/jarvis/secrets.sha256"
VERSIONS_FILE = "/run/jarvis/secrets-versions.json"
KNOWN_HOSTS = "/etc/jarvis/github_known_hosts"

GROUP_RE = re.compile(r"[a-z0-9][a-z0-9_-]*")
NAME_RE = re.compile(r"[A-Za-z_][A-Za-z0-9_]*")
TOKEN_RE = re.compile(r"[A-Za-z0-9+/=_-]+")


def log(msg):
    print("jarvis-secrets: " + msg, flush=True)


def read_conf():
    conf = {}
    with open(CONF, encoding="utf-8") as f:
        for line in f:
            line = line.strip()
            if line and not line.startswith("#") and "=" in line:
                k, v = line.split("=", 1)
                conf[k.strip()] = v.strip()
    return conf


def write_atomic(path, data, mode, uid=0, gid=0):
    """Write data to path unless it is already there. Returns True if it changed."""
    data = data.encode() if isinstance(data, str) else data
    try:
        st = os.stat(path)
        with open(path, "rb") as f:
            if (f.read() == data and (st.st_mode & 0o7777) == mode
                    and st.st_uid == uid and st.st_gid == gid):
                return False
    except FileNotFoundError:
        pass
    fd, tmp = tempfile.mkstemp(dir=os.path.dirname(path), prefix=".tmp-")
    try:
        with os.fdopen(fd, "wb") as f:
            os.fchmod(f.fileno(), mode)
            os.fchown(f.fileno(), uid, gid)
            f.write(data)
            f.flush()
            os.fsync(f.fileno())
        os.rename(tmp, path)
    except BaseException:
        if os.path.exists(tmp):
            os.unlink(tmp)
        raise
    return True


def list_versions(ssm, prefix):
    """{relative name: Version}, without decryption (so no KMS call)."""
    versions = {}
    for page in ssm.get_paginator("get_parameters_by_path").paginate(
            Path=prefix, Recursive=True, WithDecryption=False):
        for p in page["Parameters"]:
            versions[p["Name"][len(prefix) + 1:]] = p["Version"]
    return versions


def load_state(path=None):
    try:
        with open(path or VERSIONS_FILE, encoding="utf-8") as f:
            state = json.load(f)
        return state if isinstance(state, dict) else {}
    except (OSError, ValueError):
        return {}


def env_group(rel):
    parts = rel.split("/")
    return parts[1] if len(parts) == 3 and parts[0] == "env" else None


def plan_fetch(versions, state, force=False):
    """Names to decrypt: new or changed ones, whole env groups that changed."""
    if force:
        return sorted(versions)
    changed = {n for n, v in versions.items() if state.get(n) != v}
    dirty = {env_group(n) for n in changed} | {env_group(n) for n in state if n not in versions}
    dirty.discard(None)
    return sorted(n for n in versions if n in changed or env_group(n) in dirty)


def fetch_values(ssm, prefix, names):
    params = {}
    for i in range(0, len(names), 10):
        batch = names[i:i + 10]
        r = ssm.get_parameters(Names=["%s/%s" % (prefix, n) for n in batch], WithDecryption=True)
        if r.get("InvalidParameters"):
            raise RuntimeError("parameters vanished: " + ", ".join(r["InvalidParameters"]))
        for p in r["Parameters"]:
            params[p["Name"][len(prefix) + 1:]] = p["Value"]
    return params


def is_set(value):
    return bool(value) and not value.startswith("placeholder")


def public_key(args, pem):
    r = subprocess.run(["openssl"] + args, input=pem.encode(), capture_output=True, check=False)
    return r.stdout if r.returncode == 0 else None


def cert_fits(cert_pem):
    """The new cert must carry our key and still be valid for an hour."""
    with open(CLIENT_KEY, encoding="ascii") as f:
        ours = public_key(["pkey", "-pubout"], f.read())
    theirs = public_key(["x509", "-noout", "-pubkey"], cert_pem)
    valid = subprocess.run(["openssl", "x509", "-noout", "-checkend", "3600"],
                           input=cert_pem.encode(), capture_output=True, check=False)
    return ours is not None and ours == theirs and valid.returncode == 0


def env_line(name, value):
    # Compose reads single-quoted .env values literally (no interpolation).
    if "\n" in value or "'" in value:
        return None
    return "%s='%s'\n" % (name, value)


def main(argv=None):
    ap = argparse.ArgumentParser()
    ap.add_argument("--force", action="store_true", help="decrypt every parameter, ignoring the saved versions")
    args = ap.parse_args(argv)
    conf = read_conf()
    prefix = conf["SSM_PREFIX"].rstrip("/")
    try:
        ssm = boto3.Session(region_name=conf["AWS_REGION"]).client("ssm")
        versions = list_versions(ssm, prefix)
        names = plan_fetch(versions, load_state(), args.force)
        params = fetch_values(ssm, prefix, names) if names else {}
        log("%d parameters, %d changed" % (len(versions), len(names)))
    except (BotoCoreError, ClientError, RuntimeError) as e:
        log("can't read %s/* from SSM: %s" % (prefix, e))
        return 1
    app = pwd.getpwnam(APP_USER)
    os.makedirs(SECRETS_DIR, mode=0o711, exist_ok=True)
    os.makedirs(ENV_DIR, mode=0o700, exist_ok=True)
    os.chmod(SECRETS_DIR, 0o711)
    os.chmod(ENV_DIR, 0o700)
    unset = sorted(k for k, v in params.items() if not is_set(v))
    if unset:
        log("not set yet (placeholder): " + ", ".join(unset))

    token = params.get("host/tunnel_token", "")
    if is_set(token):
        if TOKEN_RE.fullmatch(token):
            if write_atomic(TUNNEL_ENV, "TUNNEL_TOKEN=%s\n" % token, 0o600):
                log("tunnel token changed: restarting cloudflared")
                subprocess.run(["systemctl", "restart", "cloudflared.service"], check=False)
        else:
            log("host/tunnel_token is not a tunnel token; left the old one in place")

    cert = params.get("host/client_cert", "")
    if is_set(cert):
        if not cert.endswith("\n"):
            cert += "\n"
        with open(CLIENT_CERT, encoding="ascii") as f:
            current = f.read()
        if cert != current:
            if cert_fits(cert):
                write_atomic(CLIENT_CERT, cert, 0o644)
                log("installed the renewed client certificate")
            else:
                log("host/client_cert doesn't match this server's key or has expired; kept the old one")

    deploy_key = params.get("host/deploy_key", "")
    if is_set(deploy_key):
        if not deploy_key.endswith("\n"):
            deploy_key += "\n"
        write_atomic(os.path.join(SECRETS_DIR, "deploy_key"), deploy_key, 0o400, app.pw_uid, app.pw_gid)
    with open(KNOWN_HOSTS, "rb") as f:
        write_atomic(os.path.join(SECRETS_DIR, "github_known_hosts"), f.read(), 0o444)

    groups = {}
    for rel, value in params.items():
        parts = rel.split("/")
        if len(parts) != 3 or parts[0] != "env":
            continue
        group, name = parts[1], parts[2]
        if not (GROUP_RE.fullmatch(group) and NAME_RE.fullmatch(name)):
            log("skipped %s: group must be [a-z0-9_-], name a shell variable name" % rel)
            continue
        lines = groups.setdefault(group, [])  # a group's file exists once a parameter does
        if is_set(value):
            line = env_line(name, value)
            if line is None:
                log("skipped %s: newlines and single quotes can't go in an env file" % rel)
            else:
                lines.append(line)
    for group, lines in groups.items():
        write_atomic(os.path.join(ENV_DIR, group + ".env"), "".join(sorted(lines)), 0o600)
    live = {env_group(n) for n in versions} - {None}
    for stale in set(os.listdir(ENV_DIR)) - {g + ".env" for g in live}:
        if stale.endswith(".env"):
            os.unlink(os.path.join(ENV_DIR, stale))
            log("removed %s: no parameters under env/%s any more" % (stale, stale[:-4]))

    # jarvis-deploy recreates the containers when this changes.
    h = hashlib.sha256()
    for name in sorted(os.listdir(ENV_DIR)) + ["../secrets/deploy_key"]:
        p = os.path.join(ENV_DIR, name)
        if os.path.isfile(p):
            h.update(name.encode() + b"\0")
            with open(p, "rb") as f:
                h.update(f.read())
    if write_atomic(FINGERPRINT, h.hexdigest() + "\n", 0o644):
        subprocess.run(["systemctl", "start", "--no-block", "jarvis-deploy.service"], check=False)
    # Last, so a failed run is retried in full.
    write_atomic(VERSIONS_FILE, json.dumps(versions, sort_keys=True), 0o600)
    return 0


if __name__ == "__main__":
    sys.exit(main())
