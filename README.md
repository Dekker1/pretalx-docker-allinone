# pretalx — all-in-one Docker image

> ### Bundled pretalx version: **2026.2.1**
>
> The version is pinned via the `PRETALX_VERSION` build arg in the
> [`Dockerfile`](./Dockerfile). To upgrade, bump it there (and this line) and rebuild.

A single, self-contained container image for [pretalx](https://pretalx.org), the
open-source conference call-for-papers and proposal-reviewing tool.

Unlike the community [`pretalx/pretalx-docker`](https://github.com/pretalx/pretalx-docker)
setup (which splits the app, PostgreSQL, redis and the worker across several
containers), this image bundles **everything needed to run pretalx into one
container**:

- the pretalx web application (gunicorn) on port **80**,
- a **celery** worker for background tasks (bulk email, exports, image processing),
- a **redis** server (required by pretalx for caching, locking and sessions),
- the periodic maintenance tasks (`runperiodic` / `clearsessions`).

It targets **small-scale deployments**: it uses **SQLite** instead of PostgreSQL
and stores all state in a single directory you mount from the host, so restarting
or upgrading the container never loses data. The image works with both **Docker**
and **Podman** (including rootless).

The design closely follows the [official installation guide](https://docs.pretalx.org/administrator/installation/):
same `migrate` / `rebuild` steps, same gunicorn + celery processes, and the same
reverse-proxy contract (your nginx serves `/static/` and `/media/` and sets the
`X-Forwarded-*` headers).

## How it works

```
                        ┌──────────────────────────────────────────┐
   host nginx (TLS)     │  container                                │
   ┌───────────────┐    │  ┌───────────┐   ┌────────┐   ┌────────┐  │
   │ /static/  ────┼────┼─▶│ (from the │   │gunicorn│   │ celery │  │
   │ /media/   ────┼─┐  │  │  /data    │   │  :80   │   │ worker │  │
   │ /  ───────────┼─┼─▶│  │  mount)   │   └───┬────┘   └───┬────┘  │
   └───────────────┘ │  │  └───────────┘       │            │       │
                     │  │                    ┌─┴────────────┴─┐     │
   filesystem  ◀─────┘  │                    │     redis      │     │
   /srv/pretalx  ◀──────┼── bind mount ──▶ /data (sqlite, media,    │
                        │                     static, .secret)      │
                        └──────────────────────────────────────────┘
```

Everything stateful lives under `/data`, which you bind-mount from the host:

| Path in `/data`   | Contents                                            |
| ----------------- | --------------------------------------------------- |
| `db.sqlite3`      | The SQLite database                                 |
| `media/`          | User uploads (avatars, slides, images)              |
| `static/`         | Collected static assets (refreshed from the image)  |
| `.secret`         | Django signing key — **must** persist               |
| `logs/`           | Application logs                                     |

> **Why a bind mount and not a named volume?** Your host nginx serves `/static/`
> and `/media/` directly from the filesystem, so it needs to reach those files at
> a known host path.

## Quick start

```bash
# 1. Create a host directory for persistent data.
mkdir -p /srv/pretalx

# 2. Run the container (Docker or Podman).
docker run -d --name pretalx \
  -p 127.0.0.1:8080:80 \
  -v /srv/pretalx:/data \
  -e PRETALX_SITE_URL=https://pretalx.example.com \
  -e PRETALX_TIME_ZONE=Europe/Amsterdam \
  ghcr.io/dekker1/pretalx-docker-allinone:latest

# 3. Create the first admin user + organiser (interactive, one-time).
docker exec -it pretalx python -m pretalx init
```

Then point your reverse proxy at `127.0.0.1:8080` (see below) and log in at
`https://pretalx.example.com/orga/`.

With **Podman**, substitute `podman` for `docker` — the commands are identical.

## docker-compose

A ready-to-edit [`docker-compose.yml`](./docker-compose.yml) is included:

```yaml
services:
  pretalx:
    image: ghcr.io/dekker1/pretalx-docker-allinone:latest
    restart: unless-stopped
    ports:
      - "127.0.0.1:8080:80"
    volumes:
      - ./data:/data
    environment:
      PRETALX_SITE_URL: "https://pretalx.example.com"
      PRETALX_TIME_ZONE: "Europe/Amsterdam"
      PRETALX_MAIL_HOST: "smtp.example.com"
      PRETALX_MAIL_PORT: "587"
      PRETALX_MAIL_USER: "cfp@example.com"
      PRETALX_MAIL_PASSWORD: "change-me"
      PRETALX_MAIL_TLS: "True"
```

```bash
docker compose up -d
docker compose exec pretalx python -m pretalx init
```

## nginx reverse proxy

Run TLS termination and static/media serving on your existing host nginx. A full
example is in [`reverse-proxy/nginx.conf.example`](./reverse-proxy/nginx.conf.example);
the essential parts (assuming `/data` is bind-mounted to `/srv/pretalx` and the
container port is published on `127.0.0.1:8080`):

```nginx
server {
    listen 443 ssl http2;
    server_name pretalx.example.com;

    ssl_certificate     /etc/letsencrypt/live/pretalx.example.com/fullchain.pem;
    ssl_certificate_key /etc/letsencrypt/live/pretalx.example.com/privkey.pem;
    client_max_body_size 25M;

    location /static/ {
        alias /srv/pretalx/static/;
        access_log off;
        expires 7d;
    }
    location /media/ {
        alias /srv/pretalx/media/;
        add_header Content-Disposition attachment;   # serve uploads as downloads
        autoindex off;
        expires 7d;
    }
    location / {
        proxy_pass http://127.0.0.1:8080;
        proxy_set_header Host              $host;
        proxy_set_header X-Forwarded-For   $proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto $scheme;
    }
}
```

## Configuration

The image ships sensible defaults (SQLite, in-container redis/celery). Everything
a deployment needs to change is set through **environment variables**, which
override the built-in [`pretalx.cfg`](./docker/pretalx.cfg). The most common ones:

| Environment variable      | Description                                        | Default              |
| ------------------------- | -------------------------------------------------- | -------------------- |
| `PRETALX_SITE_URL`        | Public URL (used in emails, feeds, absolute links) | `http://localhost`   |
| `PRETALX_TIME_ZONE`       | Timezone (e.g. `Europe/Amsterdam`)                 | `UTC`                |
| `PRETALX_LANGUAGE_CODE`   | Default language                                   | `en`                 |
| `PRETALX_MAIL_FROM`       | Default sender address                             | `admin@localhost`    |
| `PRETALX_MAIL_HOST`       | SMTP server                                        | `localhost`          |
| `PRETALX_MAIL_PORT`       | SMTP port                                          | `25`                 |
| `PRETALX_MAIL_USER`       | SMTP username                                      | *(empty)*            |
| `PRETALX_MAIL_PASSWORD`   | SMTP password                                      | *(empty)*            |
| `PRETALX_MAIL_TLS`        | Use STARTTLS                                        | `False`              |
| `PRETALX_MAIL_SSL`        | Use implicit SSL                                   | `False`              |
| `GUNICORN_WORKERS`        | Number of gunicorn web workers                     | `3`                  |

See the [pretalx configuration reference](https://docs.pretalx.org/administrator/configure/)
for the complete list of `PRETALX_*` variables.

## Maintenance

**Backups** — back up the host data directory (e.g. `/srv/pretalx`). It contains
the database, uploads and the signing secret; that is the entire deployment state.
Redis holds only ephemeral cache/broker data and needs no backup.

```bash
docker stop pretalx
tar czf pretalx-backup-$(date +%F).tar.gz -C /srv pretalx
docker start pretalx
```

**Upgrades** — pull the new image and recreate the container against the same
mount. Migrations and static files are applied automatically on start:

```bash
docker compose pull && docker compose up -d
# or: docker pull ghcr.io/dekker1/pretalx-docker-allinone:latest && recreate
```

The pretalx version is pinned in the image (`PRETALX_VERSION`), so pulling a new
image is what moves pretalx forward — a rebuild of the same tag will not silently
change versions. Check what an image contains with:

```bash
docker inspect --format '{{index .Config.Labels "org.opencontainers.image.version"}}' \
  ghcr.io/dekker1/pretalx-docker-allinone:latest
```

**Management commands** — run any pretalx/Django command via `exec`:

```bash
docker exec -it pretalx python -m pretalx <command>
```

## Building locally

```bash
docker build -t pretalx-allinone .
# or: podman build -t pretalx-allinone .
```

Images are built and published to the GitHub Container Registry automatically by
[`.github/workflows/build.yml`](./.github/workflows/build.yml) on every push to
`main` and on version tags (`v*`), for `linux/amd64` and `linux/arm64`.

## Notes & caveats

- **Not affiliated with the pretalx project.** This is an independent packaging.
- **Single container = single point of failure / no horizontal scaling.** That is
  by design; for larger events use PostgreSQL and separate services per the
  official guide.
- The container listens on port **80** internally and expects to sit behind a
  TLS-terminating reverse proxy. Do not expose it directly to the internet.

## License

See [LICENSE](./LICENSE).
