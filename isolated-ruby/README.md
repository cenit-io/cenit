# Isolated Ruby conversion prototype

Build the runner image from the Cenit repository.

```sh
docker build -t cenit-isolated-ruby:prototype isolated-ruby
```

Set `CENIT_RUBY_SANDBOX_IMAGE=cenit-isolated-ruby:prototype` on the Cenit process
that runs the flow. The process must have the Docker CLI and access to a trusted
Docker daemon. Use a dedicated execution host or VM. Keep the Docker socket
outside the runner container. The daemon must provide the `runsc` (gVisor)
runtime.

Create a `Setup::RubyConverter` and set its source and destination Data Types.
In the converter
snippet, use string keys to read `source` and return a hash of destination fields.

```ruby
{
  'label' => source.fetch('name').upcase,
  'quantity' => source.fetch('units')
}
```

Cenit sends the source as JSON, omitting fields marked protected by its
formatter. The destination must use a dynamic records model. The returned hash
can include writable fields and embedded dynamic records. Cenit handles IDs,
references, and protected, read-only, or virtual fields outside this contract.
Cenit validates the record and honors the converter's usual `save_result` and
`discard_events` options. An invalid result or a runner failure fails the
conversion.

The runner has an isolated network namespace with loopback only, a read-only
root filesystem, an unprivileged user and no application mounts or credentials.
It allows 64 KiB of Ruby source and 1 MiB each for the request and response.
The image imposes a five-second execution deadline and the caller allows ten
seconds for Docker startup and the result.

## Tenant Data Types by convention

Rebuild the runner image to use `cenit.data_type(namespace_and_name).find_by(field, value)`
in an isolated converter or one of its authorized algorithms. The worker
resolves an exact, tenant-owned JSON Data Type and performs a read-only lookup
using scalar equality. A missing match returns `nil`. More than one readable
match fails the conversion.

```ruby
customer = cenit.data_type('Sales/Customers').find_by('email', source.fetch('email'))
{ 'label' => customer ? customer.fetch('name') : 'Unknown customer' }
```

The worker checks read permissions for the executing user and the saved
converter, snippet, and algorithm editors. It applies their record scopes
and the initiating OAuth scope when applicable, including in queued flows.
The returned hash contains readable scalar fields. Set `"sandbox_read": false`
in a JSON schema to exclude an entire Data Type or a single property. Protected
and write-only fields are excluded by default. The converter and its algorithms
share the existing budget of 16 lookups per execution and 16 KiB per response.
The sandbox retains `--network=none`.

## Read tenant CSV and JSON files

Use the File Data Type's `namespace/name` and a saved file ID. For example,
a source payment can reference a statement already uploaded to Cenit.

```ruby
require 'csv'

statement = cenit.file_type('Finance/Statements').read_text(source.fetch('statement_id'))
row = CSV.parse(statement, headers: true).find { |entry| entry['reference'] == source.fetch('reference') }
{ 'statement_amount' => Integer(row.fetch('amount'), 10) }
```

Object IDs and string IDs are passed as strings. Pass a Ruby integer for a
File Data Type with integer IDs. Cenit resolves the type inside the active
tenant and applies the same actor, code publisher and OAuth checks as
conventional Data Type lookup, including record-level read filters. The
converter has no per-type registration.

The worker returns UTF-8 text from saved files on the Local DB file store with
media type `text/csv` or `application/json`. Each file is capped at 8 KiB and
shares the 16 KiB encoded response limit and 16-request budget with other
lookups. An inaccessible, missing, or unsupported file fails the conversion.
Use a JSON Data Type for tabular data that will be searched on every record or
for contents larger than the file limit.

## Read-only lookup with explicit grants

Rebuild the runner image before enabling lookup. Set
`CENIT_RUBY_SANDBOX_LOOKUPS` on the Cenit worker to a JSON object keyed by
`tenant_id/converter_id`. Each grant names one tenant-owned JSON Data Type, an
exact string key field, and the scalar fields the converter may read.

```json
{
  "<tenant_id>/<converter_id>": {
    "data_type_id": "<catalog_data_type_id>",
    "key": "sku",
    "fields": ["description", "unit_price"]
  }
}
```

```ruby
product = lookup(source.fetch('sku'))
{ 'label' => product ? product.fetch('description') : 'Unknown product' }
```

Cenit checks the active tenant and the executing user's read permissions.
It reads only the granted Data Type and returns only the configured fields.
`lookup` returns `nil` for a missing key and fails the conversion for an
ambiguous key. Each conversion permits up to 16 lookups with up to 16 KiB
per response. Requests travel over the container's standard input and
output. The worker performs the database reads.

## Authorized Ruby algorithms

Rebuild the runner image and set `CENIT_RUBY_SANDBOX_ALGORITHMS` on the Cenit
worker. The JSON object maps each `tenant_id/converter_id` to up to 16 aliases
and the IDs of the Ruby algorithms that converter can call.

```json
{
  "<tenant_id>/<converter_id>": {
    "format_label": "<ruby_algorithm_id>",
    "append_suffix": "<ruby_dependency_id>"
  }
}
```

```ruby
{ 'label' => call_algorithm('format_label', source.fetch('name')) }
```

Cenit checks tenant ownership and the executing user's read permissions for
every granted algorithm. It sends their code and parameter definitions with
the conversion request. The code runs in the same sandbox process and shares
its resource limits and lookup grant. Use positional arguments. Optional
parameters use their JSON defaults. A saved algorithm can call another by
alias, or by a saved bare-method link when its target is independently
granted for the converter. Calling an algorithm in the sandbox evaluates its
Ruby body and returns its value. Cenit task injection and algorithm output
storage are outside this contract.

Standalone Ruby algorithms also use `runsc`. Cenit authorizes the saved
algorithm and each saved dependency in the active tenant, then passes JSON
arguments to the sandbox. Standalone calls can return any JSON value.
JSON Data Type lookup is available through isolated converters.

Ruby application actions reached at `/app/…` send the saved algorithm and
JSON arguments through the RabbitMQ task queue. The HTTP process waits up
to 15 seconds and returns JSON from the worker. Give Docker and the
sandbox image configuration to the worker process. A worker timeout
returns HTTP 504 and a failed execution returns HTTP 422.

With the image and runtime configured, exercise the container contract with
`bundle exec rspec spec/lib/cenit/isolated_ruby_runner_spec.rb`.

For the flow integration spec, set `CENIT_RUBY_SANDBOX_TEST_ENDPOINT` to the
IPv4 address and port of a test TCP listener. Confirm a container on the Docker
bridge can reach that listener, then run
`bundle exec rspec spec/models/setup/ruby_converter_spec.rb` against the test
database. The spec submits the flow and delivers its queued token directly to
the Cenit consumer.

To exercise actual AMQP delivery locally, start the test dependencies with
`docker compose up -d --wait mongo_server redis rabbitmq`. Configure
`DB_TEST_HOST` and a disposable `DB_TEST` on that MongoDB instance, set
`REDIS_HOST=127.0.0.1` and
`RABBITMQ_BIGWIG_TX_URL=amqp://cenit_rabbit:cenit_rabbit@127.0.0.1:5672/cenit_rabbit_vhost`.
With the runner image and TCP probe above, run:

```sh
SKIP_RABBIT_MQ=0 UNICORN_CENIT_SERVER=1 DELAY_TASKS=0 CENIT_RUBY_WORKER_AMQP_TEST=1 \
  bundle exec rspec spec/integration/isolated_ruby_worker_spec.rb
```
