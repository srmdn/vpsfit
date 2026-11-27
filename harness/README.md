# harness

Go runner that executes the calibrated measurement procedure on an existing
throwaway VPS and writes one record per run.

It does **not** provision or destroy instances. The measurement provider has
no public provisioning API, and billing stops only on destroy, so those stay
manual.

## What a run does

1. Uploads the measurement scripts to `/opt/vpsfit`.
2. Bootstraps the host: cgroup v2 check, swap off, Docker, 1 GB limit self-test.
3. Starts the app in its documented fixture state.
4. Soaks, samples idle across five 60-second windows, sends 100 sequential
   requests, records disk, then removes the container and prunes images.
5. Downloads the raw run directory and writes `data/<run-id>.json`.

The scripts under `scripts/` are the calibrated implementation. They are a copy
of the frozen calibration scripts in the local, untracked calibration directory;
the copy here is the one that evolves with the harness.

## Usage

```bash
go run . run \
  -host 203.0.113.10 \
  -key ~/.ssh/id_ed25519 \
  -app uptime-kuma \
  -run-id 2026-11-27-uptime-kuma-1gb \
  -tier 1gb \
  -provider example -plan example-1gb
```

Flags:

| Flag | Default | Meaning |
| --- | --- | --- |
| `-host` | required | existing VPS address |
| `-key` | required | SSH private key |
| `-user` | `root` | SSH user |
| `-port` | `22` | SSH port |
| `-app` | required | see `go run . apps` |
| `-run-id` | timestamp + app | record id |
| `-tier` | `1gb` | published tier label |
| `-provider` | `unknown` | provider label |
| `-plan` | `unknown` | plan label |
| `-out` | `data` | local data directory |
| `-soak` | app default | override soak |
| `-idle` | app default | override idle window |
| `-requests` | `100` | sequential requests |
| `-skip-bootstrap` | `false` | skip package install |
| `-dry-run` | `false` | print the plan and exit |

## Output

```
data/<run-id>.json          validated record
data/raw/<run-id>/          raw samples, requests, memory events, logs
```

The record is validated before writing: `run_id` must match, the cgroup limit
must be exactly 1 GiB, and `metrics.oom` must exist. Raw files are copied
unchanged so every number can be audited.

## Scope

- Supported apps today: `uptime-kuma`, `nginx`, `linkding`, `vaultwarden`,
  `forgejo`.
- `linkding` runs in its documented representative state: 1,000 REST-API-seeded
  bookmarks across 8 tags, 10% archived, 20% unread, seeded with request
  scraping disabled so the fixture makes no outbound HTTP calls.
- `vaultwarden` runs in SQLite mode with 3 users, 50 items each (logins, notes,
  cards, identities) and one 1 MiB attachment per user. Accounts and ciphers are
  seeded through the REST API; the fixture makes no outbound HTTP calls.
- `forgejo` runs in SQLite mode with 3 users, 10 repositories (3 private),
  50 issues and 100 commits pushed over HTTP, so the volume holds real git
  objects rather than only database rows.
- The 2 GB and 4 GB tiers need a host large enough for the cgroup limit to bind.
- A real 1 GB VPS run is a separate stage; the harness does not distinguish it
  from a lab run beyond `-plan` and `-provider`.
