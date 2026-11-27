# vpsfit

A public reference for one question:

> Does this self-hosted app actually fit on a small VPS, and what breaks when it upgrades?

There is no dataset yet. This repository starts empty and gains its value from
repeated measurement runs, one per month.

## Shape

```
apps.yaml        curated list of apps and what they depend on
data/            one JSON file per run, plus raw files
harness/         Go runner that measures an app and writes data/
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
  to the app's probe cycle. Soak is per app: 20 minutes for the Node probe
  cycle, 5 for the rest.
- Peak = 100 sequential requests, no keep-alive, no redirects.
- Disk = image size, volume size after a WAL checkpoint, and `docker system df`
  after pruning. Not a single `df` delta.
- Apps are measured in a documented representative state (a fixture), not as an
  empty container.
- Image pull happens before the measurement window, inside the fixture.
- OOM is a result, not an error.
- Every number carries a date, an image digest, and a host profile.

## Status

Instrument validated 2026-11-26. Two apps were measured twice under identical
conditions: nginx (Stage A) within 0.6% and Uptime Kuma with ten monitors
(Stage B) within 1.4% on the metrics above. The stop condition was not triggered.

The harness now runs fixtures for nginx, Uptime Kuma, Linkding, Vaultwarden and
Forgejo. Linkding, Vaultwarden and Forgejo were each measured twice in a 1 GB
cgroup; those are lab measurements, not tier-fit claims. A 1 GB cgroup on a
larger host answers "how much memory", not "survives a 1 GB VPS".

There is still no published dataset and no page. `data/` stays empty until a
validated slice exists.

## License

- Source code and repository metadata are licensed under the MIT License. See
  [LICENSE](LICENSE).
- The dataset under `data/` is licensed under the Creative Commons Attribution
  4.0 International License (CC BY 4.0). See [data/LICENSE](data/LICENSE).

If you reuse the dataset, attribute it to this repository and link back to
<https://github.com/srmdn/vpsfit>.

