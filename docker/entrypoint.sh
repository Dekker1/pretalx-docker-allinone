#!/bin/bash
#
# Container entrypoint for the all-in-one pretalx image.
#
# Runs as root (PID 1). Prepares the persistent /data mount, refreshes the
# collected static files from the image, applies database migrations, and then
# hands off to supervisord which runs redis, gunicorn, celery and the periodic
# task loop. Everything that touches /data is done as the unprivileged pretalx
# user so the SQLite database, media and secret stay writable by the workers.

set -euo pipefail

DATA_DIR="${PRETALX_DATA_DIR:-/data}"

echo "[entrypoint] Preparing data directory at ${DATA_DIR}"
mkdir -p "${DATA_DIR}/media" "${DATA_DIR}/static" "${DATA_DIR}/logs"

# Refresh the collected static files (built into the image) into the persistent
# mount on every start, so the external nginx can serve /static/ from the host
# and the files always match the pretalx version in this image.
echo "[entrypoint] Syncing static files into ${DATA_DIR}/static"
cp -a /pretalx/static-dist/. "${DATA_DIR}/static/"

# Make sure the whole mount is owned by the pretalx user. Newly created bind
# mounts start out owned by root; the app processes run as pretalx.
chown -R pretalx:pretalx "${DATA_DIR}"

# Apply migrations as the pretalx user. This is idempotent and, on first start,
# creates the SQLite database and the /data/.secret signing key. --skip-checks
# avoids the celery/redis system check: migrations only need the database, and
# redis is not up yet (supervisord starts it after this).
echo "[entrypoint] Applying database migrations"
gosu pretalx python -m pretalx migrate --skip-checks

echo "[entrypoint] Starting supervisord"
exec supervisord -c /etc/supervisor/supervisord.conf
