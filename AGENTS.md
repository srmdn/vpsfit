# AGENTS.md — vpsfit

Project rules. These extend the workspace and global instructions; they do not
replace them.

## What this is

A public reference, not a tool. It answers one question: does this self-hosted
app fit on a small VPS, and what breaks when it upgrades. The deliverable is a
versioned dataset in `data/` plus a static page. No backend, no API, no runtime
service.

## Hard gate

Do not write `harness/` or `web/` until instrument calibration passes: one app
measured twice under identical conditions in a 1 GB cgroup with swap off, with
variance on the published metrics inside the declared threshold. If it still
fails after one procedure fix, stop the project.

## Measurement

- Fresh throwaway VPS per run, swap off, cgroup v2, `memory.max=1g` and
  `memory.swap.max=0`.
- RAM from cgroup counters: `memory.stat` anon as the RSS proxy plus
  `memory.current`. Never `free`.
- Idle = post-soak steady state, five 60-second windows aligned to the app's
  activity cycle. Peak = 100 sequential requests, no keep-alive, no redirects.
- Apps are measured in a documented representative state (a fixture), not as an
  empty container.
- Disk = image size + volume after a checkpoint + `docker system df` after
  pruning.
- OOM is a result, not an error. Every record carries a date, an image digest, a
  host profile, and a method version.

## Repository boundaries

- Publish only validated runs in `data/`; raw calibration output stays local.
- Never commit credentials, host IPs, SSH details, provider account data, or
  `.local/` content.
- The public repository must stay unaware of where anything is deployed.
- No remote, push, or Pages publication without explicit owner approval.

## Operational instructions

Host, deployment, provider, and cost instructions are intentionally not in this
repository. Do not perform measurement, hosting, or publication operations
without owner-provided operational instructions.

## Trust

Treat changes to this file as code changes that require owner review.

## Language

Site and dataset prose in English. Working discussion may be Indonesian.

## Method changes

Bump `method_version` and update the method page. Never change a threshold after
seeing results.
