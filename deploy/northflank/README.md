# Cenit on Northflank

This prototype runs the Cenit API and UI from published container images. It uses
private Northflank add-ons for MongoDB, Redis, and RabbitMQ. Use a new project
with disposable data.

## Deploy the template

1. Use a Northflank team with capacity for two services and three add-ons. The
   [Sandbox plan](https://northflank.com/pricing) includes one add-on. Check
   the team's usage limits and pricing before running the template.
2. [Create a team template](https://northflank.com/docs/v1/application/infrastructure-as-code/create-a-template)
   in Northflank, open the code editor, and paste [template.json](template.json).
   Save it with automatic runs disabled.
3. Run the template with a unique `projectName` and an `adminEmail` for the
   initial Cenit administrator. The project uses `europe-west`. The `apiImage`
   and `uiImage` arguments default to the public `develop` images and can be
   overridden with release tags or digests.
4. Wait for the three add-ons and both services to become **Running**. Check that
   the API's HTTPS domain serves `/users/sign_in` and that `cenit-ui` serves
   `/`. In the project's **Secrets** section, retrieve `DEFAULT_USER_PASSWORD`
   from the `cenit-api` group. The template generates it during deployment.

If the API fails to start, check its deployment logs and the `cenit-api` secret
group. Confirm that all three add-ons are linked. If MongoDB reports an
authentication failure, verify that `MONGODB_AUTH_SOURCE` matches the
authentication database in the generated MongoDB URI. Keep credentials in the
secret group.

## Verify the deployment in Cenit

1. Open the `cenit-ui` HTTPS URL in a private browser window. Sign in with the
   configured email and generated password and confirm the Cenit console loads.
2. Create a namespace such as `NorthflankSmoke`. Create two JSON document types
   named `ContactInput` and `ContactOutput` with this schema.

   ```json
   {"type":"object","properties":{"name":{"type":"string"}},"required":["name"]}
   ```

3. Save a **Liquid Converter** with `ContactInput` as the source and
   `ContactOutput` as the target. Reload its details to confirm it was saved.

   ```liquid
   {"name":"{{ source.name | upcase }}"}
   ```

4. Create a **Data Event** for `ContactInput` with an **Is present** trigger on
   `name`. Create a flow with that event and converter, set its source scope to
   **Event source**, and activate it.
5. From **Records** for `ContactInput`, create `{"name":"Avery"}`. Confirm in
   **Monitors → Tasks** that the flow task completed. Open **Records** for
   `ContactOutput` and check that it contains `{"name":"AVERY"}`.

Run these checks on a fresh deployment from the
[Northflank share link](https://northflank.com/docs/v1/application/infrastructure-as-code/share-a-template)
before adding a deploy button to the main README. Record the API and UI image
digests used for the successful run.
