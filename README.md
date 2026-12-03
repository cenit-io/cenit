# Cenit

![Cenit banner](https://user-images.githubusercontent.com/4213488/150586701-53545c9b-b4f9-497f-9782-ef6a19715ecd.svg)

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

## Table of contents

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
