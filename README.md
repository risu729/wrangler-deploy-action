# Cloudflare Deploy Action

Publish prebuilt Cloudflare Workers with `cf`, Workers Previews, version URLs,
and Worker-scoped tokens. The repository name remains `wrangler-deploy-action`;
**v2 and later run cf**. Existing v1 releases continue to run Wrangler.

The caller installs and pins `cf`, builds the project, and verifies any artifact
revision/checksum before invoking this action. The action never installs tools,
and builds only for `worker-preview`, where `cf previews deploy` builds the
Preview itself. It resolves a declared package-local `cf` (including hoisted
packages and Yarn Plug'n'Play), then a configured mise tool. Undeclared
transitive binaries are ignored.

CI builds and dry-runs a fixture Worker with the cf version pinned in
[`tests/fixtures/worker/package.json`](tests/fixtures/worker/package.json).
Pin cf's version and verify each upgrade: a release can change the commands and
flags this action calls. Version uploads and full deployments still use
`WRANGLER_OUTPUT_FILE_PATH` internally for structured metadata. Workers Previews
use the documented JSON stdout response instead. Human-readable terminal output
is never parsed.

## Operations

| Mode | Behavior |
| --- | --- |
| `worker-preview` | Let cf build and deploy a named Workers Preview, then verify the resource and latest deployment. |
| `delete-preview` | Delete the exact named Preview and verify its absence; already missing is success. No build or cf installation is required. |
| `preview-or-dry-run` | With credentials, upload a version with a stable preview alias. With neither credential, validate without uploading. |
| `dry-run` | Validate existing Build Output without uploading, rebuilding, or changing traffic. |
| `production` | Publish with the selected production strategy and verify the returned version at 100%. |

The default `production-strategy: versions` and legacy version uploads use
`cf workers versions create --prebuilt --mode <build-mode> --worker <worker>`.
Production uses `cf workers deployments create` followed by an exact-ID
Cloudflare API readback. The opt-in `production-strategy: deploy` uses
`cf deploy --prebuilt --mode <build-mode> --worker <worker>`, then identifies
the active deployment through the Cloudflare API, verifies that exact returned
version at 100%, and verifies that the Worker's observability settings match the
Build Output.

The versions strategy reads only the deployment UUID returned by the pinned
CLI's create call, with the same explicit account, Worker and token. A typed
HTTP 404 response whose error codes are all 10336 is retried within one absolute
30-second budget, including request bodies and one-second waits, with at most
30 exact-resource reads. Other HTTP,
transport, malformed-response or identity failures stop immediately. Success
requires the same UUID, percentage strategy, and exactly the uploaded version
at 100%; then a fresh deployment collection must identify that same ID/version
as currently serving 100%. The collection can lag the exact resource, so while
it lists another or no deployment first it is read again, at most once a second,
within the same budget. A different current deployment that is still listed when
the budget runs out is refused rather than adopted, and the failure prints the
first deployment ID, `created_on` time and version IDs from the last checked
read. The created
deployment listed with other versions, HTTP errors and malformed collections
fail immediately. When the collection needed more than one read, the action
prints how many. Both reads share the original deadline; late responses fail.
Upload/create are never repeated by the action, and optional
triggers and success outputs wait for this proof. No latest-deployment fallback
or automatic rollback is added. This read uses existing Worker script read/write
permissions; no additional permission is requested.

The enhanced readback uses existing curl and GNU date when available, as on
GitHub-hosted Linux runners. Availability is checked before publication. The
`deploy` strategy requires them and fails before publication without them. Other
production environments using the `versions` strategy retain the original
caller-pinned CLI's one-shot exact-ID readback without retries or the additional
collection proof; the action does not install any tool or change their runtime
requirements. The
[exact deployment](https://developers.cloudflare.com/api/resources/workers/subresources/scripts/subresources/deployments/methods/get/)
and
[current deployment collection](https://developers.cloudflare.com/api/resources/workers/subresources/scripts/subresources/deployments/methods/list/)
use the existing Worker-script permission. The token stays in an owner-only
temporary header file and all response/header files are deleted on success or
failure. Redirects and user curl configuration are disabled; provider bodies and
transport diagnostics are not printed.

`cf deploy` reports the version it deployed but no deployment UUID. The `deploy`
strategy therefore reads the current deployment collection until its first entry
serves that exact version at 100%, under the same rules and the same 30-second
budget as above: another or no deployment listed first is read again at most
once a second, and malformed collections, HTTP errors and late responses fail
immediately. Before the UUID is known, a first entry serving another version or
percentage cannot be told apart from an older deployment, so it is also read
again until the deadline instead of failing at once. It takes that entry's UUID,
prints how many reads it needed when more than one, and then applies the
exact-ID and collection proof above within the remaining budget.

`cf deploy` writes the non-versioned script settings (`observability`,
`logpush`, `tail_consumers` and tags) for an existing Worker in a separate
settings request after it activates the version, unless the Worker needs a full
script upload (for example, a new Worker or one with Containers).
It catches any failure of that settings request and prints only a fixed warning
about tags, so the command still succeeds
([cf 1.0.0-beta.32, `dist/static-assets-CWo7dxyW.mjs` line 343](https://unpkg.com/cf@1.0.0-beta.32/dist/static-assets-CWo7dxyW.mjs)).
cf has no option that turns this warning into a failure. The action verifies
`observability` only; `logpush`, `tail_consumers` and tags are not read back.

Before publication, the action reads the selected Worker's `observability`
declaration from `worker.config.json` and converts its keys to the API's snake
case, as cf does
([`@cloudflare/config` 0.32.1, `dist/index.mjs` lines 983-1007](https://unpkg.com/@cloudflare/config@0.32.1/dist/index.mjs)).
An ambiguous or invalid declaration, or a missing Build Output, fails before
publication. Without a declaration, the action does not read the settings back:
cf then sends `observability` disabled in the settings request but omits it from
a full script upload, so the stored setting is not fully determined by the Build
Output, and the step summary says so.

With a declaration, after the deployment proof, the action reads the
[script settings](https://github.com/cloudflare/api-schemas/blob/abdca47e25cfcee72c4beda2d61df2d9bc65f5a3/openapi.yaml#L243053)
([documentation](https://developers.cloudflare.com/api/resources/workers/subresources/scripts/subresources/settings/methods/get/))
with the same credential. Every declared value must be present unchanged.
Undeclared fields are ignored. A declared field the response omits is a
mismatch, since the action does not fill in API defaults. Declared arrays must
match whole, a value of another shape is a mismatch, and an absent
`observability` object in the response means disabled. A mismatch is read again
at most once a second within its own 30-second budget, then fails with
`script_settings_readback_mismatch` and prints only the differing setting paths,
also when a later read runs out of budget. A non-200 response prints only the
HTTP status and numeric Cloudflare error codes; other failures print only a
closed code. The action never writes settings itself, and the read uses the
existing Worker-script permission.

Legacy `preview-or-dry-run` uses version URLs on an existing Worker.
Use `worker-preview` for branch and PR environments. Neither changes production
traffic. For legacy version URLs, enable `previewUrls`
in `cloudflare.config.ts`; Workers without version URL support should use
`dry-run` mode.

Routes, Custom Domains, cron schedules, queue consumers, and other triggers
are preserved by default. Set `deploy-triggers: 'true'` explicitly to run
`cf workers triggers deploy --prebuilt` after a verified production deployment.
If trigger synchronization fails, the action fails, but the new version has
already been deployed. No automatic rollback is attempted.

### Custom Domain checks

Opt-in production trigger synchronization reads the selected prebuilt Worker's
Custom Domain declarations before uploading. An explicit artifact account ID
must match the supplied account ID. For nonempty domain declarations, it
requests the legacy script-scoped changeset using the deployment credential, and
refuses HTTP/schema failures, conflicting DNS, removals, changed existing
domains, and incomplete hostname results. The versions strategy checks again
immediately before trigger synchronization. After synchronization it requires
all declared hostnames to be unchanged existing attachments to the same Worker.
No extra domain-list permission or second credential is introduced. Undeclared
or empty domain lists preserve cf's existing behavior and skip these checks.

The contract was checked against cf beta.28 and four live no-change responses:
unchanged domains appear in `updated` with `modified: false`; an empty result
does not prove a nonempty declaration. Tests use synthetic copies of that
response shape. The action fails before publication when the actual credential
cannot read the changeset. Domain removal or changing an existing attachment
requires separately reviewed maintenance; it cannot pass this routine guard.

These checks are not an atomic ownership lock. cf beta.28 still sends overwrite
flags in its noninteractive final write, so an external concurrent change
between the check and write can race it. Serialize production deployments and
keep one writer. A postcheck failure can occur after publication and does not
roll back. The checks cover Custom Domains; cf remains responsible for other
trigger types.

### Full production deployment for Container applications

Set `production-strategy: deploy` and `deploy-triggers: 'true'` together to let
cf apply configured Container applications and synchronize triggers in the same
operation. This uses the pinned CLI's existing image publication, namespace
identity checks, configuration diff, and rollout implementation. The action
never builds a Worker or installs a tool. The caller must prepare Container
images with its build and retain the pinned Docker tooling, local images or
registry references that the prebuilt output requires. With cf beta.12,
`cf build` builds Dockerfile images and records local Docker tags in Container
Build Output. `cf deploy --prebuilt` pushes those already-built tags and applies
their remote image digests. Keep the same Docker daemon from build through
deploy, or transfer and load the exact built images with their recorded tags.
Copying only `.cloudflare/output/v1` or the Docker source context to another
runner is insufficient. Verify image identity as well as the Worker artifact
before deployment.

By default `cf deploy` also provisions resources for bindings that need them,
creating resources such as KV namespaces, D1 databases or R2 buckets with the
deployment credential when a binding names none
([cf 1.1.0, `packages/cli/src/lib/deploy-input.ts` line 117](https://github.com/cloudflare/cf/blob/cf%401.1.0/packages/cli/src/lib/deploy-input.ts#L117)).
Set `provision: 'false'` to pass `--no-provision` instead, so a deployment never
creates resources and every binding must name an existing one. Pass the same
value to the preceding dry-run step. `cf workers versions create` has no such
option and always provisions, so the `versions` strategy rejects
`provision: 'false'`.

`deploy` is accepted only in `production` and `dry-run` modes. Select it in the
validation step too: `mode: dry-run` with `production-strategy: deploy` runs
`cf deploy --prebuilt --dry-run` without credentials or mutations. Trigger
consent is required only for production; dry-run keeps
`deploy-triggers: 'false'`. Dry-run validates the artifact but cannot prove live
resource identity or that an image rollout will succeed.

While a gradual deployment splits the Worker's traffic between versions, `cf
deploy` in CI refuses to replace the split without `--force`: it prints that
the active split would be replaced, exits 1 before uploading anything, and
leaves the split unchanged
([cf 1.0.0, `packages/cli/src/commands/deploy/shared.ts` lines 227-268](https://github.com/cloudflare/cf/blob/cf%401.0.0/packages/cli/src/commands/deploy/shared.ts#L227-L268)).
The action never passes `--force`, so a production run with
`production-strategy: deploy` fails without outputs until the caller finishes or
rolls back the gradual deployment. The dry run does not check for a split. The
`versions` strategy creates a deployment that sends 100% of traffic to the new
version, which replaces an active split without asking.

Full deployment also applies Durable Object lifecycle declarations. Callers
must review lifecycle transitions and rollback compatibility before selecting
it. cf publishes the Worker before finishing Container application and trigger
updates. Any CLI failure or deployment readback mismatch fails the action and
writes no success outputs, even if a Worker is already live. Do not mark such a
release successful; keep it eligible for a retry in the caller's release ledger.
No automatic rollback is attempted.

cf's structured deploy record identifies the Worker version, but does not
identify Container application IDs, image digests, or completed rollouts. Action
success means cf finished applying its configuration and the returned Worker
version serves 100%; a progressive Container rollout can still be in progress.
The caller owns any required image digest and rollout readback: use
`cf containers applications get <id>`, `cf containers applications versions list
--application-id <id>`, and instance inspection to verify the exact application,
Durable Object namespace, image digest, instance type, and rollout state. Retain
previous immutable image references if rollback must restore identical image
bytes; rebuilding old source alone does not guarantee the previous image.

See
[cf Container deployment behavior](https://developers.cloudflare.com/cf/projects/cloudflare-config/)
and
[Container rollouts](https://developers.cloudflare.com/containers/configuration/rollouts/).

## Usage

Migrate the project to `cloudflare.config.ts` first. Install dependencies from
the lockfile, then build with `cf build`. A Vite build records `production` by
default; a different build mode must be passed through `build-mode`.

Replace `vX.Y.Z` below with the tag of the selected release, such as `v4.2.0`,
and run `gh actions-lock` so that `.github/workflows/actions.lock` records its
commit.
Keep workflow triggers, permissions, concurrency, environments, and required
checks in the calling workflow. Only deploy production after those checks pass.

### Workers Previews for pull requests

Install the project dependencies, then let the pinned cf build and deploy the
Preview, as in Cloudflare's documented `cf previews deploy` flow:

```yaml
- name: Deploy Preview
  uses: risu729/wrangler-deploy-action@vX.Y.Z
  with:
    mode: worker-preview
    working-directory: worker
    worker: dotfiles-worker
    preview-name: pr-${{ github.event.pull_request.number }}
    cloudflare-account-id: ${{ vars.CLOUDFLARE_ACCOUNT_ID }}
    cloudflare-api-token: ${{ secrets.CLOUDFLARE_API_TOKEN }}
```

The action calls
`cf previews deploy --preview-name <preview-name> --mode <build-mode> --worker <worker>`;
cf beta.32 and later require the flag. It builds with Preview context so a
function-form `cloudflare.config.ts` sees `isPreview: true`. Build logs go to
stderr; the JSON result on stdout is verified, then read back from the Previews
API. Because that API can briefly report a new Preview as missing or its
previous deployment as latest, the readback retries for up to 30 seconds. The
build writes to the same `.cloudflare/output/v1` folder, and production modes
reject Preview output, so archive production artifacts first.

Unlike production, Previews are not deployed from prebuilt output. cf documents
no standalone Preview build: `cf build` has no Preview flag, and Preview context
comes from a variable cf sets internally for its own build. A Preview build is
also never promoted to production, so build-once-then-deploy offers little here.
Because cf builds while holding the API token, build-time code such as the Vite
configuration and its plugins can read it.
Preview names must be lowercase DNS labels of 1–63 characters. Both credentials
are required; there is no Preview dry-run or authentication-error fallback.
Run the regular production build and `dry-run` for PRs without credentials.

On PR close, invoke `mode: delete-preview` with the same Worker, Preview name,
and credentials. Cleanup does not require Build Output or cf. Use trusted base
workflow code for cleanup, never checkout PR code in `pull_request_target`.
Serialize deployment and cleanup with the same per-PR concurrency group and
`cancel-in-progress: false`. Recheck that a PR is open and its head matches the
build inside that group before deploying, so queued builds cannot recreate a
closed Preview or replace newer code. These policies belong to the caller.

The pinned cf currently has no Preview delete/read command. The action uses
Cloudflare's Preview API for readback and cleanup, with the same account and
Worker as the CLI. It never lists or deletes other Previews. Only error 10025
with HTTP 404 counts as an absent Preview; auth errors fail. Secrets and
trigger synchronization inputs remain production-only. Preview resource
bindings and isolation are defined by the caller's Preview configuration;
KV, D1, and R2 require explicitly separate bindings for isolated data.

See [Workers Previews](https://developers.cloudflare.com/workers/previews/) and
[cf Preview builds](https://developers.cloudflare.com/cf/projects/#deploy-a-preview).

### Legacy version URL or dry-run

```yaml
- name: Build Worker
  working-directory: worker
  run: bun run cf build
- name: Preview Worker
  id: preview
  uses: risu729/wrangler-deploy-action@vX.Y.Z
  with:
    mode: preview-or-dry-run
    working-directory: worker
    worker: dotfiles-worker
    preview-alias: pr-${{ github.event.pull_request.number }}
    cloudflare-account-id: ${{ vars.CLOUDFLARE_ACCOUNT_ID }}
    cloudflare-api-token: ${{ secrets.CLOUDFLARE_API_TOKEN }}
```

Fork PRs without credentials get a dry run. Supplying only one credential is an
error. Authentication errors from an attempted upload are not masked by a
fallback. Production always requires both explicit credentials.

### Production from a validated artifact

Restore and verify the earlier build in the Worker project directory before
this step. The Build Output must be at `.cloudflare/output/v1`.

```yaml
- name: Deploy validated Worker
  id: production
  uses: risu729/wrangler-deploy-action@vX.Y.Z
  with:
    mode: production
    working-directory: worker
    worker: dotfiles-worker
    build-mode: production
    cloudflare-account-id: ${{ vars.CLOUDFLARE_ACCOUNT_ID }}
    cloudflare-api-token: ${{ secrets.CLOUDFLARE_API_TOKEN }}
```

For environment-scoped credentials and deployment approvals, set
`environment: production` on the calling job. Configure concurrency in that
workflow so production deployments cannot race.

For a project that requires Container application synchronization, add:

```yaml
    production-strategy: deploy
    deploy-triggers: 'true'
```

The same strategy must be selected in the preceding dry-run step.

Optional Worker secrets are uploaded with the new production version:

```yaml
    secrets-json: >-
      {"API_TOKEN":${{ toJSON(secrets.WORKER_API_TOKEN) }}}
```

Use `toJSON` on each value. The action validates a JSON object of strings,
creates a private temporary file, and removes it on success or failure. It
passes the file to the selected CLI command with `--secrets-file`; it does not
run separate secret updates. Secrets omitted from the object are preserved by
the version upload operation. This option is restricted to production mode.

For a Worker with Durable Objects, choose how active objects adopt the new code:

```yaml
    durable-objects-code-update-mode: deferred
    durable-objects-code-update-max-delay: '3600'
```

`immediate` resets active Durable Objects and applies the new code right away.
`deferred` lets them keep running their current code until they hibernate or
the maximum delay, from 0 to 86400 seconds, passes. Without these inputs the
API's default strategy applies, as before. The action validates both values
before publication and passes them as `--durable-objects-code-update-mode` and
`--durable-objects-code-update-max-delay` to `cf workers deployments create`
with the `versions` strategy, or to `cf deploy` with the `deploy` strategy,
which accepts them from cf 1.1.0. The deployment readback does not check the
strategy. These inputs are restricted to production mode.

## Inputs and outputs

| Input | Default | Description |
| --- | --- | --- |
| `mode` | Required | `worker-preview`, `delete-preview`, `preview-or-dry-run`, `dry-run`, or `production`. |
| `worker` | Required | Exact Worker name in the prebuilt output. |
| `working-directory` | `.` | Project directory relative to `GITHUB_WORKSPACE`. |
| `build-mode` | `production` | Mode recorded by the build; passed as cf `--mode`. |
| `preview-name` | Empty | Required for Workers Preview deployment and deletion. |
| `prebuilt` | `true` | `worker-preview` only: `false` lets `cf previews deploy` build the Preview. Other modes always use prebuilt output. |
| `preview-alias` | Empty | Required for `preview-or-dry-run`. |
| `cloudflare-account-id` | Empty | Required for authenticated operations. |
| `cloudflare-api-token` | Empty | Required for authenticated operations. |
| `secrets-json` | Empty | String-valued JSON object for production version upload. |
| `production-strategy` | `versions` | `versions` or `deploy`; selects the production and dry-run CLI path. `deploy` requires explicit production trigger consent. |
| `deploy-triggers` | `false` | Opt-in trigger synchronization, production only; required for full `deploy`. |
| `provision` | `true` | `false` passes `--no-provision` to `cf deploy`; requires `production-strategy: deploy`. |
| `durable-objects-code-update-mode` | Empty | Production only: `immediate` or `deferred`; empty keeps the API's default. |
| `durable-objects-code-update-max-delay` | Empty | Production only, with `deferred`: seconds from 0 to 86400; empty keeps the API's default. |

| Output | Description |
| --- | --- |
| `effective-mode` | Requested operation; legacy `preview-or-dry-run` resolves to `preview` or `dry-run`. |
| `version-id` | Uploaded version UUID; empty for dry runs. |
| `deployment-id` | Verified production or Workers Preview deployment ID; otherwise empty. |
| `preview-url` | Stable Workers Preview URL, or version URL in legacy modes. |
| `preview-alias-url` | Stable alias URL for preview mode. |
| `preview-id` | Workers Preview resource ID; empty when cleanup found it already absent. |
| `deployment-url` | Immutable Workers Preview deployment URL. |
| `triggers-deployed` | `true` only after requested trigger synchronization succeeds. |

The same results appear in the GitHub Actions job summary. Outputs are written
only after the requested operation completes successfully.

## Permissions and runner requirements

Use `Individual Workers Editor` restricted to the existing target Worker for
version uploads and deployments. Always supply the account ID as well. The
default deployment preserves an existing Custom Domain without updating it. An
explicit trigger update needs suitable permissions for its declared resources.
The legacy script-scoped Custom Domain endpoint and the public account-wide
domain API have different authorization paths; verify the actual deployment
credential rather than adding account-wide script permissions by assumption.
Queue, database, or other resource provisioning can need additional product
permissions.

`production-strategy: deploy` needs permissions for every configured resource
that cf applies, even though the action still targets one Worker. Container
image/application management with the default scheduling policy needs
`Workers Containers Write`. Configured queues need `Queues Write`; D1
provisioning or migrations need `D1 Write` when performed by the caller. Routes
and Custom Domains require their applicable zone/account permissions. Omitting
routes and Custom Domains avoids those requests. Grant only the products
actually used by the project; this strategy cannot preserve the default
versions-only permission boundary.

The action supports Linux runners with Bash, jq, curl, and a Node.js version
supported by the caller's pinned cf (currently Node.js 22.23, 24.22, or 26.12 or
later in each major line). It does not create or broaden API tokens.

## Migrating from v3

- The action reads Build Output from `.cloudflare/output/v1`, which cf
  1.0.0-rc.0 and later write. Upgrade cf, wrangler (4.163.0 or later), and
  `@cloudflare/vite-plugin` (2.0.0-rc.0 or later) together, and move any
  artifact upload, download, or checksum path from `.cloudflare/output/v0`.
  Delete any old `.cloudflare/output/v0` folder, such as one restored from a
  cache: cf refuses to deploy when more than one Build Output folder exists.
- Reference a v4 release tag and run `gh actions-lock` so that
  `.github/workflows/actions.lock` records its commit.

## Migrating from v2

- `worker-preview` now runs `cf previews deploy` without `--prebuilt`, so cf
  builds the Preview. Remove the separate Preview build step and install the
  project dependencies in the deploying job instead.
- Other modes are unchanged.

## Migrating from v1

- Migrate the project and pin cf, then build before invoking the action.
- Replace `config` and `environment` with `worker` and `build-mode`.
- `mode` still selects the action operation; `build-mode` selects cf's mode.
- Replace `deployment-targets` consumers with `version-id` and `deployment-id`.
- Trigger synchronization is now explicit; production no longer updates routes
  or Custom Domains by default.
- Pin a v3 release commit. Existing v1 tags and commit references are unchanged.

See the
[v1 documentation](https://github.com/risu729/wrangler-deploy-action/blob/v1.2.0/README.md)
for Wrangler callers and the
[cf migration guide](https://developers.cloudflare.com/cf/wrangler/migrate/) for
project conversion.

## Development and releases

```sh
mise install
mise run check --lint
mise run test
mise run test-integration
```

CI also invokes the composite action with a fake CLI. `test-integration` runs
the same real cf checks locally and in CI: it builds the fixture, validates the
prebuilt output through both production strategies without credentials or
mutations, and checks that mismatched build modes and Preview output are
rejected by both. Authenticated full deployment and Container rollout readback
require caller testing. The fixture uses a frozen Bun dependency provider.
Integration builds reuse unchanged dependencies and reinstall them when its
manifest or lockfile changes, or when its `node_modules` directory is missing.
Use `MISE_ENABLE_TOOLS=node,bun mise deps install bun --force` to repair an
existing installation explicitly. The integration dependency task uses the same
tool filter because the deps CLI otherwise installs every configured tool,
including tools omitted by CI's `--skip-tools` integration commands. Node.js and
Bun versions are pinned in mise. Real scoped-token preview and production
validation is performed in dotfiles.

Semantic Release runs on main through `mise run release`. Conventional Commit
breaking-change markers create major releases. Releases tag the committed
composite action and shell scripts directly; there is no generated action
bundle.

## License

[MIT](LICENSE)
