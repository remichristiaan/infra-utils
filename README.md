# infra-utils

Reusable shell utilities for infrastructure automation, monitoring, and operational tooling.

---

## Included scripts

### pushover.sh

Helper library for:

- sending Pushover notifications
- logging with timestamps
- capturing stderr
- automatic error alerts via traps

### host-health.sh

Simple disk usage monitoring:

- checks configured filesystem paths
- logs only critical conditions
- sends alerts via pushover
- optional Uptime Kuma integration

---

## Usage

### pushover.sh

```bash
source ./pushover.sh
set -Eeuo pipefail
o11y_capture_stderr
o11y_set_trap
