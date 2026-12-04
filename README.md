# Cenit

```mermaid
flowchart LR
    accTitle: Three order sources, one Cenit Orders API
    accDescr: Shopify JSON, Amazon JSON, and a wholesale X12 purchase order feed converter flows. Cenit stores the results in one Order data type and exposes them through its Orders API.

    shopify["Shopify webhook · JSON"]
    amazon["Amazon Orders API · JSON"]
    edi["Wholesale purchase order · EDI X12 850"]

    subgraph cenit["Cenit"]
        direction LR
        normalize["Liquid converter flows"] --> orders["Order data type"] --> api["Orders API v3"]
    end

    shopify --> normalize
    amazon --> normalize
    edi --> normalize
```

<details>
<summary><strong>Receive</strong> · Shopify, Amazon, and EDI</summary>

The demo loads a Shopify `orders/create` webhook payload and an Amazon `getOrder` response through Cenit's record API. Cenit's EDI parser reads the wholesale purchase order in X12 850 format. Each input is stored in its own data type.

</details>

<details>
<summary><strong>Normalize</strong> · One Order schema</summary>

Three Liquid converter flows map the source records to the same `Order` data type. Each order keeps its source and original order ID and exposes the same `sku` and `quantity` fields.

</details>

<details>
<summary><strong>Query</strong> · One Orders API</summary>

Cenit's API filters the normalized orders by SKU. In the demo, querying `MUG-BLUE` returns a Shopify order for 2 units, an Amazon order for 3, and a wholesale order for 24. The [demo query](#three-sales-channels-one-orders-api) adds the quantities with `jq`.

</details>

[![Smoke: Docker Compose + UI Login](https://github.com/cenit-io/cenit/actions/workflows/smoke-docker-compose.yml/badge.svg)](https://github.com/cenit-io/cenit/actions/workflows/smoke-docker-compose.yml)
[![codebeat](https://codebeat.co/badges/1b596784-b6c1-4ce7-b739-c91b873e4b5d)](https://codebeat.co/projects/github-com-cenit-io-cenit)
[![License](https://img.shields.io/github/license/cenit-io/cenit)](LICENSE)

Cenit lets you connect APIs, transform data, and automate workflows. It’s an open-source integration-platform-as-a-service (iPaaS) you can run locally with Docker Compose.

[Run locally](#quick-start-local-docker-compose) · [Build your first flow](https://github.com/cenit-io/cenit-docs/blob/master/docs/basic_integration.md) · [Contribute](#contributing)

- Cloud: [web.cenit.io](https://web.cenit.io)
- Product documentation: [docs.cenit.io](https://docs.cenit.io/)

## Deploy on Railway

[![Deploy on Railway](https://railway.com/button.svg)](https://railway.com/deploy/lD1JGo?utm_medium=integration&utm_source=template&utm_campaign=generic)

Use the Railway template to try Cenit in the cloud. Enter your initial administrator email, then find the generated password under `DEFAULT_USER_PASSWORD` in the API service variables. See the [Railway deployment guide](deploy/railway/README.md) for setup and verification.

## Quick start (local Docker Compose)

You’ll need Git and Docker Desktop, or Docker Engine with the Compose v2 plugin. Compose uses published images for Cenit and its UI.

1. Clone the repository.

   ```bash
   git clone https://github.com/cenit-io/cenit.git
   cd cenit
   ```

2. Start Cenit and wait for its services to become healthy.

   ```bash
   docker compose up -d --wait --wait-timeout 300
   ```

3. Open the [Cenit UI](http://localhost:3002). On a fresh local database, sign in with `support@cenit.io` and the password `password`. You should land in the Cenit dashboard.

Run `docker compose down` from the repository root to stop Cenit. See the [local development guide](docs/local-development.md) for setup from source, configuration, quality checks, and troubleshooting.

## Three sales channels. One Orders API.

Cenit maps a Shopify webhook, an Amazon order response, and a wholesale X12 purchase order to the same `Order` schema. One query for `MUG-BLUE` returns **3 orders and 29 units to fulfill**.

![Cenit orders demo showing Shopify, Amazon, and EDI inputs, three normalized orders in Cenit, and a query for MUG-BLUE returning 29 units](examples/orders-demo/orders-demo.gif)

[Run this demo locally](examples/orders-demo/README.md) to load and verify the sample orders. To inspect the response yourself, get a read token and query the Orders API from the repository root.

```bash
CENIT_TOKEN="$(bash examples/orders-demo/run.sh token)"
curl -fsS -H "Authorization: Bearer $CENIT_TOKEN" \
  'http://localhost:3000/api/v3/orders_demo/order?sku=MUG-BLUE' |
  jq '{
    orders: ([.items[] | {source, source_order_id, sku, quantity}] | sort_by(.source)),
    order_count: .count,
    units_to_fulfill: ([.items[].quantity] | add // 0)
  }'
```

## Table of contents

- [Three sales channels. One Orders API.](#three-sales-channels-one-orders-api)
- [What you can build](#what-you-can-build)
- [Architecture and stack](#architecture-and-stack)
- [Project status](#project-status)
- [Contributing](#contributing)
- [Security](#security)
- [Code of conduct](#code-of-conduct)
- [License](#license)

## What you can build

- Backendless data APIs from JSON Schema-based Data Types.
- Integration flows for routing, orchestration, and automation.
- Data transformation pipelines across JSON, XML, ASN, EDIFACT, X12, UBL, and more.
- API and integration connectors for third-party services.
- Event- and schedule-driven integration workloads.

## Architecture and stack

Core runtime:

- Ruby (Rails + Unicorn)
- MongoDB
- Redis
- RabbitMQ

Default local ports:

- Backend: `http://localhost:3000`
- UI: `http://localhost:3002`
- RabbitMQ management: `http://localhost:15672`

Related repository:

- UI repository: [cenit-io/ui](https://github.com/cenit-io/ui)

## Project status

The repository is actively maintained. Current local migration baseline in this branch/repo:

- Ruby `3.2.11`
- MongoDB `7.0`
- Docker Compose local runtime

Additional migration context is documented in `upgrading_notes.md`.

## Contributing

Contributions are welcome and appreciated.

- Contribution guide: [.github/CONTRIBUTING.md](.github/CONTRIBUTING.md)
- Open an issue: [github.com/cenit-io/cenit/issues](https://github.com/cenit-io/cenit/issues)
- Open a pull request: [github.com/cenit-io/cenit/pulls](https://github.com/cenit-io/cenit/pulls)

Before opening a PR:

- Reproduce and describe the problem clearly.
- Include tests or reproducible validation steps.
- Keep scope focused and documented.

## Security

Please do not report security vulnerabilities in public issues.

- Use GitHub Security Advisories: [Report a vulnerability](https://github.com/cenit-io/cenit/security/advisories/new)

## Code of conduct

This project follows the code of conduct in [CODE_OF_CONDUCT.md](CODE_OF_CONDUCT.md).

## License

Distributed under the terms in [LICENSE](LICENSE).

## Screenshots

![menu](https://user-images.githubusercontent.com/81880890/138016967-c57c2dfb-7f1a-49e2-a266-24cb3312acd1.png)
![tenants](https://user-images.githubusercontent.com/81880890/138016971-58acec6d-7397-4f16-85bc-6aa995fb2021.png)
![cenit_type](https://user-images.githubusercontent.com/81880890/138016964-a537ce74-892a-4583-a7da-deb762876b86.png)
![mobile_view](https://user-images.githubusercontent.com/81880890/148653137-d3459280-425b-449f-b206-cb8da0d73e1f.png)
