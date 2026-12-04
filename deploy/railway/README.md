# Cenit on Railway

This prototype uses published Cenit images and runs one instance of each service. Use a fresh Railway project with disposable data for the first deployment.

## Import the project

1. Drag [compose.yaml](compose.yaml) onto the canvas of an empty Railway project. The [Compose importer](https://docs.railway.com/builds/dockerfiles#docker-compose) creates staged services and volumes. Keep the service names `api`, `ui`, `mongo`, `redis`, and `rabbitmq` so the variable references resolve.
2. Review the staged configuration. Check that the volumes for `mongo`, `redis`, and `rabbitmq` are mounted at `/data/db`, `/data`, and `/var/lib/rabbitmq`, respectively. Keep MongoDB, Redis, and RabbitMQ on the private network.
3. Configure the variables and start commands below while changes are staged. In the same staged configuration, generate public HTTPS domains only for `api` (port `8080`) and `ui` (port `80`). Set their [healthcheck paths](https://docs.railway.com/deployments/healthchecks) to `/users/sign_in` and `/`, respectively. Apply the changes together.

## Configure runtime settings

Keep the static variables from the Compose file. In the Railway project, run `openssl rand -hex 32` separately for each password and `openssl rand -hex 64` for `SECRET_KEY_BASE`. Enter the resulting values directly in the service variables. In the template composer, replace these project-specific values with the corresponding [template secret functions](https://docs.railway.com/templates/create#template-variable-functions).

| Service | Secret variable | Template value |
| --- | --- | --- |
| `mongo` | `MONGO_INITDB_ROOT_PASSWORD` | `${{secret(64, "0123456789abcdef")}}` |
| `redis` | `REDIS_PASSWORD` | `${{secret(64, "0123456789abcdef")}}` |
| `rabbitmq` | `RABBITMQ_DEFAULT_PASS` | `${{secret(64, "0123456789abcdef")}}` |
| `api` | `DEFAULT_USER_PASSWORD` | `${{secret(64, "0123456789abcdef")}}` |
| `api` | `SECRET_KEY_BASE` | `${{secret(128, "0123456789abcdef")}}` |

Set `DEFAULT_USER_EMAIL` on `api` to the email for the initial administrator. The email and password are used when Cenit initializes a fresh database.

Set the following values in the [Railway raw variables editor](https://docs.railway.com/variables) for `api`.

```dotenv
MONGODB_URI=mongodb://${{mongo.MONGO_INITDB_ROOT_USERNAME}}:${{mongo.MONGO_INITDB_ROOT_PASSWORD}}@${{mongo.RAILWAY_PRIVATE_DOMAIN}}:27017/cenit?authSource=admin
REDIS_HOST=${{redis.RAILWAY_PRIVATE_DOMAIN}}
REDIS_PASSWORD=${{redis.REDIS_PASSWORD}}
RABBITMQ_BIGWIG_TX_URL=amqp://${{rabbitmq.RABBITMQ_DEFAULT_USER}}:${{rabbitmq.RABBITMQ_DEFAULT_PASS}}@${{rabbitmq.RAILWAY_PRIVATE_DOMAIN}}:5672/${{rabbitmq.RABBITMQ_DEFAULT_VHOST}}
HOMEPAGE=https://${{api.RAILWAY_PUBLIC_DOMAIN}}
CENIT_UI=https://${{ui.RAILWAY_PUBLIC_DOMAIN}}
```

Set these values on `ui`.

```dotenv
REACT_APP_CENIT_HOST=https://${{api.RAILWAY_PUBLIC_DOMAIN}}
REACT_APP_LOCALHOST=https://${{ui.RAILWAY_PUBLIC_DOMAIN}}
```

Set the `mongo` [start command](https://docs.railway.com/networking/private-networking/library-configuration#mongodb) to listen on the private network over IPv4 and IPv6.

```sh
docker-entrypoint.sh mongod --ipv6 --bind_ip ::,0.0.0.0
```

Set the `redis` [start command](https://docs.railway.com/deployments/start-command) to enable append-only persistence and require its password.

```sh
/bin/sh -c 'exec docker-entrypoint.sh redis-server --appendonly yes --requirepass "${REDIS_PASSWORD:?Set REDIS_PASSWORD}"'
```

Apply the staged deployment. If `api` starts before its dependencies are ready, wait for the dependencies to become active and redeploy `api`. Open the UI only after both public health checks pass.

## Verify sign-in and flow execution

1. Open the generated UI URL in a private browser window and sign in with the initial administrator. Verify that the console loads and that the sign-in and callback stay on the configured HTTPS API and UI domains.
2. In a fresh namespace such as `RailwaySmoke`, create two JSON document types named `ContactInput` and `ContactOutput`. Use the same schema for both.

   ```json
   {"type":"object","properties":{"name":{"type":"string"}},"required":["name"]}
   ```

3. Create a **Liquid Converter** from `ContactInput` to `ContactOutput` using the following template.

   ```liquid
   {"name":"{{ source.name | upcase }}"}
   ```

4. Create a **Data Event** for `ContactInput` with a **not null** trigger on `name`. Select the event and converter in an active flow, with the flow scoped to the event source record. Once the flow is active, use **Records** on the input type to create `{"name":"Avery"}`. In **Monitors → Tasks**, confirm the flow task completed and check that `ContactOutput` contains `{"name":"AVERY"}`. These checks exercise the deployed UI, API, RabbitMQ consumer, and MongoDB. The Liquid converter runs without the isolated Ruby worker.

### Verify from the Railway service console

If the converter form returns `403`, use the existing flow smoke runner from the `api` service console in the disposable project. The command below swaps the runner's Ruby converter fixture for Liquid in memory. It submits the flow asynchronously, checks the completed task and target record, and cleans up the test fixtures.

```bash
runner_code=$(cat <<'RUBY'
path = 'scripts/e2e/cenit_flow_execution_smoke_runner.rb'
source = File.read(path)
abort 'Unsupported smoke runner converter' unless source.gsub!('Setup::RubyConverter', 'Setup::LiquidConverter')
liquid = '{"name":"{{ source.name | upcase }}"}'
abort 'Unsupported smoke runner fixture' unless source.sub!(/    converter_code = <<~RUBY\n.*?^    RUBY$/m, '    converter_code = ' + liquid.dump)
abort 'Unsupported smoke runner expectation' unless source.sub!(/^    expected_name = .+$/, '    expected_name = @record_name.upcase')
eval(source, TOPLEVEL_BINDING, path)
RUBY
)
CENIT_E2E_EMAIL="${DEFAULT_USER_EMAIL:?Set DEFAULT_USER_EMAIL}" \
  CENIT_E2E_FLOW_NAMESPACE=RailwaySmokeRuntime \
  CENIT_E2E_FLOW_RECORD_NAME=Avery \
  bundle exec rails runner "$runner_code"
```

Expect `"status": "ok"`, `"task_status": "completed"`, and `"record_name_after_flow": "AVERY"`. Verify browser sign-in separately as described above.

## Validate a template before sharing

Generate a draft using [Railway’s template composer](https://docs.railway.com/templates/create). Review the service names, volume mounts, health checks, domain references, and secret functions. Set the initial admin email as a user-supplied value and pin the Cenit images to the verified release or commit tags. Deploy the draft into a second empty project and repeat the sign-in and flow checks. Use the [template's share button](https://docs.railway.com/templates/publish-and-share) after both checks pass.
