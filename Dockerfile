# All-in-one pretalx image: web + celery worker + redis in a single container,
# backed by SQLite, following the official installation guide
# (https://docs.pretalx.org/administrator/installation/).

# The pinned pretalx release. Bump this (and the version in README.md) to
# upgrade. Declared before the first FROM so both stages inherit it as the
# default for their own bare `ARG PRETALX_VERSION`.
ARG PRETALX_VERSION=2026.2.1

# ---------------------------------------------------------------------------
# Stage 1: build the virtualenv with pretalx, compile translations, and build
# the frontend + collect static files. Node/build tooling stays in this stage;
# only the finished venv and static assets are carried into the runtime image.
# ---------------------------------------------------------------------------
FROM python:3.13-slim-bookworm AS builder
ARG PRETALX_VERSION

# Build dependencies from the official installation guide, plus Node/npm to
# build the bundled schedule-editor frontend (pretalx's `rebuild` runs
# `npm ci && npm run build`).
RUN apt-get update && apt-get install -y --no-install-recommends \
        build-essential \
        libssl-dev \
        python3-dev \
        gettext \
        libwebp-dev \
        nodejs \
        npm \
    && rm -rf /var/lib/apt/lists/*

# Self-contained virtualenv we can copy wholesale into the runtime image.
RUN python -m venv /opt/venv
ENV PATH="/opt/venv/bin:$PATH"

RUN pip install --no-cache-dir -U pip setuptools wheel gunicorn

# Install pretalx, pinned. No [postgres] extra -- this image targets small-scale
# SQLite deployments. redis and celery are core dependencies since 2026.2 (the
# old [redis] extra no longer exists), so no extras are needed at all.
RUN pip install --no-cache-dir "pretalx==${PRETALX_VERSION}"

# Compile translations, build the frontend, and collect static files into an
# image-baked staging dir (NOT /data, which is a runtime volume). --skip-checks
# avoids the celery/redis connectivity check (redis isn't running at build).
# node_modules is removed afterwards so it doesn't bloat the copied venv.
RUN set -eux; \
    PRETALX_DATA_DIR=/tmp/pretalx-build \
    PRETALX_FILESYSTEM_STATIC=/pretalx/static-dist \
    python -m pretalx rebuild --skip-checks; \
    rm -rf /tmp/pretalx-build \
           /opt/venv/lib/python3.13/site-packages/pretalx/frontend/schedule-editor/node_modules

# ---------------------------------------------------------------------------
# Stage 2: runtime image.
# ---------------------------------------------------------------------------
FROM python:3.13-slim-bookworm

# Re-declared so it is visible in this stage; records the bundled pretalx
# release in the image metadata (podman/docker inspect).
ARG PRETALX_VERSION
LABEL org.opencontainers.image.version="$PRETALX_VERSION"

# Runtime dependencies: redis + supervisor to run the stack, gosu to drop
# privileges, and the shared libs pretalx needs at runtime (image handling).
RUN apt-get update && apt-get install -y --no-install-recommends \
        redis-server \
        supervisor \
        gosu \
        libwebp7 \
    && rm -rf /var/lib/apt/lists/*

# The built virtualenv (incl. compiled translations) and the collected static
# assets from the builder stage.
COPY --from=builder /opt/venv /opt/venv
COPY --from=builder /pretalx/static-dist /pretalx/static-dist

ENV PATH="/opt/venv/bin:$PATH" \
    PYTHONUNBUFFERED=1 \
    PYTHONDONTWRITEBYTECODE=1 \
    PRETALX_CONFIG_FILE=/etc/pretalx/pretalx.cfg \
    PRETALX_DATA_DIR=/data \
    GUNICORN_WORKERS=3 \
    GUNICORN_MAX_REQUESTS=1200 \
    GUNICORN_MAX_REQUESTS_JITTER=50 \
    GUNICORN_FORWARDED_ALLOW_IPS=*

# Unprivileged user that the app processes run as.
RUN useradd --system --home-dir /var/pretalx --create-home --shell /usr/sbin/nologin pretalx

# Configuration and process/entrypoint scripts.
COPY docker/pretalx.cfg /etc/pretalx/pretalx.cfg
COPY docker/supervisord.conf /etc/supervisor/supervisord.conf
COPY docker/entrypoint.sh /usr/local/bin/entrypoint.sh
COPY docker/periodic.sh /usr/local/bin/periodic.sh
RUN chmod 0644 /etc/pretalx/pretalx.cfg \
    && chmod 0755 /usr/local/bin/entrypoint.sh /usr/local/bin/periodic.sh

EXPOSE 80
VOLUME ["/data"]

# TCP health check: confirms gunicorn is accepting connections on port 80.
HEALTHCHECK --interval=30s --timeout=5s --start-period=90s --retries=3 \
    CMD python -c "import socket,sys; socket.create_connection(('127.0.0.1',80),3).close()" || exit 1

ENTRYPOINT ["/usr/local/bin/entrypoint.sh"]
