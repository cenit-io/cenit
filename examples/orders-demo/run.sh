#!/usr/bin/env bash
set -euo pipefail

demo_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$demo_dir/../.."

compose=(docker compose run --rm --no-deps -T
  -e "CENIT_DEMO_EMAIL=${CENIT_DEMO_EMAIL:-support@cenit.io}"
  -v "$demo_dir:/orders-demo:ro"
  --entrypoint bundle server exec rails runner /orders-demo/load.rb)

read_token() {
  local output token
  if ! output="$("${compose[@]}" token </dev/null)"; then
    printf '%s\n' "$output" >&2
    return 1
  fi
  token="$(printf '%s\n' "$output" | sed -n 's/^CENIT_DEMO_READ_TOKEN=//p')"
  if [[ -z "$token" ]]; then
    echo 'Cenit did not issue a read token' >&2
    return 1
  fi
  printf '%s\n' "$token"
}

verify_orders() {
  local token result base_url
  base_url="${CENIT_URL:-http://localhost:${SERVER_PORT:-3000}}"
  token="$(read_token)"
  result="$(curl -fsS --max-time 20 -H "Authorization: Bearer $token" \
    "${base_url%/}/api/v3/orders_demo/order?sku=MUG-BLUE" |
    jq '{
      orders: ([.items[] | {source, source_order_id, sku, quantity}] | sort_by(.source)),
      order_count: .count,
      units_to_fulfill: ([.items[].quantity] | add // 0)
    }')"
  printf '%s\n' "$result"
  if ! jq -e '
    .order_count == 3 and .units_to_fulfill == 29 and
    (.orders | map([.source, .source_order_id, .sku, .quantity])) == [
      ["amazon", "111-0000100-0000143", "MUG-BLUE", 3],
      ["edi", "PO-2084", "MUG-BLUE", 24],
      ["shopify", "1042", "MUG-BLUE", 2]
    ]' <<< "$result" >/dev/null; then
    echo 'Unexpected Cenit response. Run load and check the three Normalize Order tasks.' >&2
    return 1
  fi
}

case "${1:-load}" in
  load)
    "${compose[@]}" load </dev/null
    ;;
  verify)
    verify_orders
    ;;
  token)
    read_token
    ;;
  *)
    echo "Usage: $0 [load|verify|token]" >&2
    exit 2
    ;;
esac
