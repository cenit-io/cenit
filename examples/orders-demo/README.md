# Three sales channels. One Orders API.

Load one Shopify order, one Amazon order, and one wholesale EDI purchase order for the same SKU. Cenit normalizes the three records and exposes them through one API. The demo runs on sample files with no external accounts.

## Run locally

You'll need Docker Compose, `curl`, and `jq`. From the Cenit repository root, start a separate local Compose project with the published `develop` images used to verify the demo.

```bash
export COMPOSE_PROJECT_NAME=cenit-orders-demo
export CENIT_SERVER_IMAGE=ghcr.io/cenit-io/cenit:develop
export CENIT_UI_IMAGE=ghcr.io/cenit-io/ui:develop
docker compose up -d --wait --wait-timeout 300
```

In the same shell, load the records and check the real API response.

```bash
bash examples/orders-demo/run.sh load
bash examples/orders-demo/run.sh verify
```

The verifier prints the matching records and exits with an error if an order or quantity differs. It should report `"order_count": 3` and `"units_to_fulfill": 29`.

| Source | Order ID | SKU | Units |
| --- | --- | --- | ---: |
| Amazon | `111-0000100-0000143` | `MUG-BLUE` | 3 |
| Wholesale (EDI) | `PO-2084` | `MUG-BLUE` | 24 |
| Shopify | `1042` | `MUG-BLUE` | 2 |
| **Total** | | | **29** |

The loader uses the default local owner `support@cenit.io`. If you use a different local owner, export `CENIT_DEMO_EMAIL` before loading or querying. If Cenit is already running locally with the published images, use that project's Compose settings and run the load and verify commands. When using a custom API port, set `SERVER_PORT` or set `CENIT_URL` to the server URL for the verifier.

The [raw API query in the main README](../../README.md#three-sales-channels-one-orders-api) uses a one-hour read-only token. Cenit filters by SKU and `jq` computes the total from the matching records.

## Follow the records in Cenit

1. Open `http://localhost:3002` and sign in to the same tenant. On a fresh local instance the default login is `support@cenit.io` / `password`.
2. Under **Data → Document Types**, select **OrdersDemo / Order** and click **Records**.
3. Under **Monitors → Tasks**, look for the three **Normalize … Order** tasks. The first load prints their execution IDs with status `Completed`. Running the loader again checks the existing normalized records and skips reprocessing them.

The loader posts the [Shopify sample](shopify-order.json) and [Amazon sample](amazon-order.json) to their API v3 record endpoints. Cenit's EDI parser reads the [wholesale purchase order](wholesale-order.edi) using the demo's X12 850 schema. Three Liquid converter flows preserve the source, order ID, SKU, and quantity in the common `Order` type. The schema is scoped to the sample documents, which each have one order line.

When you're done, run `docker compose stop` from the same shell to stop the demo project and keep its sample records.
