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

## Method (calibrated 2026-11-26)

- Fresh throwaway VPS per run, no other workloads, swap off, cgroup v2.
- Container limited to `memory.max=1g` and `memory.swap.max=0`.
- RAM read from cgroup counters: `memory.stat` anon as the RSS proxy, plus
  `memory.current`; never from `free`.
- Idle = steady state after a soak, sampled over five 60-second windows aligned
  to the app's probe cycle. 20 minutes for Node apps, 10 for trivial ones.
- Peak = 100 sequential requests, no keep-alive, no redirects.
- Disk = image size, volume size after a WAL checkpoint, and `docker system df`
  after pruning. Not a single `df` delta.
- Apps are measured in a documented representative state (a fixture), not as an
  empty container.
- Image pull time recorded separately from install time.
- OOM is a result, not an error.
- Every number carries a date, an image digest, and a host profile.

## Status

Instrument validated 2026-11-26. Two apps were measured twice under identical
conditions: nginx (Stage A) within 0.6% and Uptime Kuma with ten monitors
(Stage B) within 1.4% on the metrics above. The stop condition was not triggered.

There is still no dataset, no harness, and no page. The next step is a scope
decision, not a technical one.
