# Local development and Docker Compose

Start with the [README quick start](../README.md#quick-start-local-docker-compose) to run Cenit locally. Run the commands below from the repository root unless a step specifies a different directory.

## Contributor development mode

Clone the UI as a sibling repository before using the development override:

```bash
git clone https://github.com/cenit-io/ui.git ../ui
scripts/compose-dev.sh up -d --wait --wait-timeout 300
```

This builds both images from local source. Set `CENIT_UI_CONTEXT` if the UI
checkout is not at `../ui`.

### RabbitMQ worker with gVisor

Run the dedicated worker on a trusted Linux host with Docker and
[`runsc`](https://gvisor.dev/docs/user_guide/quick_start/docker/) registered.
It checks the runtime and sandbox image before subscribing to RabbitMQ.
To route Compose develop jobs to this worker, start the API with
`CENIT_EXTERNAL_RABBIT_WORKER=1`. Unicorn keeps the scheduler and publishers
active and leaves consumption to the external process.

For a worker on the same host as Compose, use the same MongoDB database and
RabbitMQ virtual host as the API. The following example uses the local Compose
credentials.

```bash
docker build -t cenit-isolated-ruby:develop isolated-ruby
CENIT_EXTERNAL_RABBIT_WORKER=1 scripts/compose-dev.sh up -d --wait mongo_server redis rabbitmq server
RAILS_ENV=production MONGODB_URI=mongodb://127.0.0.1:27017/cenit REDIS_HOST=127.0.0.1 \
  RABBITMQ_BIGWIG_TX_URL=amqp://cenit_rabbit:cenit_rabbit@127.0.0.1/cenit_rabbit_vhost \
  CENIT_RUBY_SANDBOX_IMAGE=cenit-isolated-ruby:develop bundle exec ruby bin/cenit-worker
```

Configure `CENIT_RUBY_SANDBOX_ALGORITHMS` on the worker for flows that call
saved algorithms. See [the Ruby runner guide](../isolated-ruby/README.md).

### Publishing ordered revisions to HTTP destinations

Create a `Setup::PublicationDestination` with read and write HTTPS URLs on
the same origin. Choose the write method and associate the destination with
a single-record export flow through `publication_destination`. The export
template returns a JSON object with a positive integer `revision` and `data`.

The default write body includes `revision`, `fingerprint`, and `data`.
An optional Liquid write template can adapt that body using `publication`,
the previous JSON response as `remote`, and the stable publication `key`.
The read endpoint confirms the applied `revision` and `fingerprint`, with an
optional string `reference`. An optional Liquid read template maps its JSON
response (available as `remote`) to that receipt. Both templates support
the `json` filter for encoding values. Use revision 0 for an empty destination.

Configure optional credential headers on the worker using
`CENIT_PUBLICATION_HEADERS`, a JSON map from `<tenant-id>/<destination-id>`
to a header object. The worker verifies TLS and rejects HTTP redirects.
Redis coordinates concurrent workers and MongoDB stores the status per
tenant, destination, and revision. Read the journal at
`GET /api/v3/setup/publication`.

When a write has an uncertain outcome, the worker reads the remote receipt
before taking another action. A still-unconfirmed write is only resent when
`idempotency_header` names a header that the destination honors for
deduplication. The worker sends the same key for every attempt of a revision.

### Fast UI development mode (live reload)

Use this when iterating on UI code to avoid rebuilding the nginx UI image:

```bash
cd /path/to/cenit
scripts/compose-dev.sh --profile dev up -d mongo_server redis rabbitmq server ui_dev
scripts/compose-dev.sh --profile dev ps
```

Notes:

- `ui_dev` serves Vite on `http://localhost:3002` with source mounted from `${CENIT_UI_CONTEXT:-../ui}`.
- Keep `ui` (nginx image service) for production-like checks and CI parity.

## Explicit image-only (prod-like) mode

```bash
cd /path/to/cenit
scripts/compose-prod.sh up -d
scripts/compose-prod.sh ps
```

This uses:

- `docker-compose.yml` + `docker-compose.prod.yml`
- published images from GHCR (`pull_policy` defaults to `missing`)

GHCR tag policy (from publish workflows):

- `master` branch -> `ghcr.io/cenit-io/cenit:latest` and `ghcr.io/cenit-io/ui:latest`
- `develop` branch -> `ghcr.io/cenit-io/cenit:develop` and `ghcr.io/cenit-io/ui:develop`
- release tags `v*.*.*` -> semver tags
- every publish -> immutable `sha-<gitsha>` tag

Run prod-like using `develop` images:

```bash
CENIT_SERVER_IMAGE=ghcr.io/cenit-io/cenit:develop \
CENIT_UI_IMAGE=ghcr.io/cenit-io/ui:develop \
scripts/compose-prod.sh up -d
```

Run prod-like pinned to immutable SHA tags:

```bash
CENIT_SERVER_IMAGE=ghcr.io/cenit-io/cenit:sha-<server_sha> \
CENIT_UI_IMAGE=ghcr.io/cenit-io/ui:sha-<ui_sha> \
scripts/compose-prod.sh up -d
```

For strict refresh from registry each run:

```bash
CENIT_PULL_POLICY=always scripts/compose-prod.sh up -d
```

## Repro mode with non-default host ports (redirect/debug)

Use this to reproduce host/port redirect issues (for example, verify UI does not fall back to `localhost:3000`).

```bash
cd /path/to/cenit
REPRO_SERVER_PORT=13000 REPRO_UI_PORT=13002 scripts/compose-repro.sh up -d
REPRO_SERVER_PORT=13000 REPRO_UI_PORT=13002 scripts/smoke/repro_runtime_ports.sh
```

Default repro port mapping:

- Backend host port: `13000 -> container 8080`
- UI host port: `13002 -> container 80`

Optional public URL overrides (if not using localhost):

```bash
REPRO_SERVER_PUBLIC_URL=http://127.0.0.1:13000 \
REPRO_UI_PUBLIC_URL=http://127.0.0.1:13002 \
scripts/smoke/repro_runtime_ports.sh
```

## Verify services

Run the smoke check from the repository root after starting the default Compose stack.

```bash
scripts/smoke/compose_stack.sh
```

RabbitMQ default credentials:

- User: `cenit_rabbit`
- Password: `cenit_rabbit`
- VHost: `cenit_rabbit_vhost`

## Common local operations

```bash
# Follow backend logs
docker compose logs -f server

# Restart backend only
docker compose restart server

# Stop all services
docker compose down

# Full reset (containers + volumes)
docker compose down -v --remove-orphans
```

## Configuration

Important environment knobs used by local scripts:

- `CENIT_SERVER_URL` (default `http://localhost:3000`)
- `CENIT_UI_URL` (default `http://localhost:3002`)
- `CENIT_UI_CONTEXT` (path to UI repository for Docker build)
- `CENIT_SERVER_IMAGE` (prod-like server image tag, default `ghcr.io/cenit-io/cenit:latest`)
- `CENIT_UI_IMAGE` (prod-like UI image tag, default `ghcr.io/cenit-io/ui:latest`)
- `CENIT_UNICORN_WORKERS` (backend worker count, default `2` for local evaluation)
- `CENIT_MAXIMUM_UNICORN_CONSUMERS` (RabbitMQ consumer workers, default `2`)
- `CENIT_PULL_POLICY` (prod-like pull policy, default `missing`; use `always` for strict pulls)
- `CENIT_COMPOSE_FILES` (default: `docker-compose.yml:docker-compose.dev.yml`)
- `CENIT_COMPOSE_FILE` (legacy single-file override, still supported)
- `CENIT_BASE_COMPOSE_FILE` (helper override for base file)
- `CENIT_DEV_COMPOSE_FILE` (helper override for dev file)
- `CENIT_PROD_COMPOSE_FILE` (helper override for prod-like file)
- `CENIT_REPRO_COMPOSE_FILE` (helper override for repro file)

Image labels:

- GHCR images are published with OCI metadata labels (source/revision/created) via `docker/metadata-action`.

### Ingestion request size at the reverse proxy

The API limits JSON and XML ingestion to 5 MiB. Set the same cap on the ingestion
route at the public reverse proxy so it can reject oversized bodies before
forwarding them to Unicorn. For example, in an Nginx server with a
`cenit_backend` upstream:

```nginx
location ~ ^/api/v3/[^/]+/[^/]+/[^/]+/digest/ingest(?:\.[^/]+)?/?$ {
  client_max_body_size 5m;
  proxy_pass http://cenit_backend;
}
```

Keep the existing proxy headers and upstream settings for that location.
Exercise both a request with a Content-Length above 5 MiB and a chunked request
that grows past the limit. Both should return HTTP 413.

## Testing and quality checks

### Backend API integration checks

```bash
scripts/e2e/cenit_api_login.sh
scripts/e2e/cenit_api_contact_flow.sh
scripts/e2e/cenit_api_integration_journey.sh
```

Browser journeys are owned by the [Cenit UI repository](https://github.com/cenit-io/ui).
From a sibling UI checkout, run `npm run e2e:login`, `npm run e2e:contact-flow`,
`npm run e2e:user-journey`, or `npm run e2e:integration-journey`.

### Browser smoke: no localhost redirect during auth bootstrap

```bash
# Default URL
scripts/smoke/cenit_ui_no_localhost_redirect.sh

# Repro stack URL
CENIT_UI_URL=http://localhost:13002 scripts/smoke/cenit_ui_no_localhost_redirect.sh
```

This smoke fails if any browser request hits `http://localhost:3000` during initial auth flow.

### Pre-apply repro gate (runtime + browser checks)

```bash
REPRO_SERVER_PORT=13000 REPRO_UI_PORT=13002 scripts/smoke/repro_preapply_gate.sh
```

Use this as the required gate before Terraform apply or other deploy steps when validating the localhost redirect fix path.

### Flow execution + RabbitMQ smoke

```bash
scripts/e2e/cenit_flow_execution_smoke.sh
```

## Git hooks (pre-push E2E)

Install hooks:

```bash
npm install
npm run prepare
```

Current `pre-push` behavior:

- Runs the backend API v3 login, contact-flow, and strict integration journey.
- Does not require or invoke the UI repository.

Overrides:

```bash
# Skip the backend API E2E gate once
SKIP_E2E_HOOKS=1 git push
```

## Troubleshooting

### Backend does not become reachable on `:3000`

```bash
scripts/compose-dev.sh ps -a
scripts/compose-dev.sh logs --no-color --tail=200 server
```

If needed, run a full reset and rebuild:

```bash
scripts/compose-dev.sh down -v --remove-orphans
scripts/compose-dev.sh up -d --build
```
