#!/bin/bash
#
# Periodic maintenance loop for pretalx, replacing the cron jobs from the
# official installation guide:
#
#   */10 * * * *  python -m pretalx runperiodic   (recurring tasks)
#   monthly       python -m pretalx clearsessions  (prune expired sessions)
#
# Supervisord keeps this script running; it loops internally rather than
# relying on a cron daemon inside the container.

set -uo pipefail

# runperiodic every 10 minutes; clearsessions once every 24h (every 144th tick).
INTERVAL="${PRETALX_RUNPERIODIC_INTERVAL:-600}"
tick=0

# Give the rest of the stack (redis, migrations) a moment to settle on boot.
sleep 30

while true; do
    echo "[periodic] Running pretalx runperiodic"
    python -m pretalx runperiodic || echo "[periodic] runperiodic failed (will retry next cycle)"

    if [ "$((tick % 144))" -eq 0 ]; then
        echo "[periodic] Running pretalx clearsessions"
        python -m pretalx clearsessions || echo "[periodic] clearsessions failed"
    fi

    tick=$((tick + 1))
    sleep "${INTERVAL}"
done
