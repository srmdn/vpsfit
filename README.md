# vpsfit

A public reference for one question:

> Does this self-hosted app actually fit on a small VPS, and what breaks when it upgrades?

There is no dataset yet. This repository starts empty and gains its value from
repeated measurement runs, one per month.

## Shape

```
apps.yaml        curated list of apps and what they depend on
data/            one JSON file per run, plus raw logs
harness/         (not written yet) Go runner that measures and writes data/
web/             (not written yet) static page that renders data/
```

Nothing here is installed by readers. The harness only ever runs on a throwaway
machine; the deliverable is the table and the dataset behind it.

## Method (planned, not yet validated)

- Fresh machine per run, no other workloads, swap off.
- RAM read from cgroup memory counters per container, never from `free`.
- Idle = steady state after 10 minutes. Peak = 100 sequential requests.
- Image pull time recorded separately from install time.
- OOM is a result, not an error.
- Every number carries a date, an image digest, and a host profile.

## Status

Pre-spike. The first task is to prove the instrument: measure one app twice in a
1 GB cgroup and confirm the numbers agree. If they do not, this project stops
before any harness is written.
