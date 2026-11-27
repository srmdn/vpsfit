#!/usr/bin/env python3
# Seed a Forgejo instance through its API: repositories, issues, and (in the
# shell fixture) git objects. Deterministic names and bodies; no randomness.
import json
import sys
import urllib.error
import urllib.request

port, token, repos, issues, owner = sys.argv[1:6]
repos = int(repos)
issues = int(issues)
base = f"http://127.0.0.1:{port}/api/v1"


def call(method, path, payload=None):
    data = None
    headers = {
        "Authorization": f"token {token}",
        "Accept": "application/json",
    }
    if payload is not None:
        data = json.dumps(payload).encode()
        headers["Content-Type"] = "application/json"
    req = urllib.request.Request(base + path, data=data, headers=headers, method=method)
    try:
        with urllib.request.urlopen(req, timeout=30) as r:
            body = r.read()
            return r.status, json.loads(body) if body else None
    except urllib.error.HTTPError as e:
        body = e.read().decode("utf-8", "replace")[:300]
        raise SystemExit(f"HTTP {e.code} on {method} {path}: {body}")


for i in range(1, repos + 1):
    name = f"fixture-repo-{i:02d}"
    status, _ = call("POST", "/user/repos", {
        "name": name,
        "description": f"Fixture repository {i:02d} for the vpsfit measurement.",
        "private": i > repos - 3,
        "auto_init": False,
        "default_branch": "main",
    })
    if status not in (201, 202):
        raise SystemExit(f"unexpected status {status} creating {name}")

    for n in range(1, issues + 1):
        status, _ = call("POST", f"/repos/{owner}/{name}/issues", {
            "title": f"Fixture issue {i:02d}-{n:02d}",
            "body": f"Seeded issue {n} in repository {i:02d} for the vpsfit measurement.",
        })
        if status not in (201, 202):
            raise SystemExit(f"unexpected status {status} creating issue {name}#{n}")
    print(f"repo {name}: {issues} issues")

repo_list = call("GET", f"/user/repos?limit=100")[1]
issue_total = 0
for repo in repo_list:
    if repo["name"].startswith("fixture-repo-"):
        issue_total += len(call("GET", f"/repos/{owner}/{repo['name']}/issues?state=all&limit=100")[1])
print(f"repos={len(repo_list)} issues={issue_total}")

if len(repo_list) != repos or issue_total != repos * issues:
    raise SystemExit(f"verification failed: expected {repos} repos and {repos * issues} issues")
