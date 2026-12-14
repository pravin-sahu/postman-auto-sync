# postman-sync guide

Reference for postman-sync 3.0. For an overview and the Known limits, see README.md.

## 1. Setup

1. **Tools:** bash 4.3+, curl and jq. Optional: the `claude` CLI (logged in) for Claude's decisions, yq (mikefarah
   v4) for YAML specs, flock (Linux; macOS uses a `mkdir` lock instead).
2. **Postman API key:** Postman → Settings → API keys. Export it in the shell that runs the tool:

   ```bash
   export POSTMAN_API_KEY=PMAK-...
   ```

   postman-sync never stores, prints or logs it. It must be able to read and write the target workspace.
3. **Config:** in the project root, run `postman-sync.sh --init`, then edit `.postman-sync.json`
   (see section 3). The workspace ID is the UUID in the workspace URL.
4. **The spec must be public** to the tool: the OpenAPI endpoint (springdoc: `/v3/api-docs`) and the health
   endpoint must answer without a login.
5. Start the service and run `postman-sync.sh`. **Commit `.postman-sync.json`** after the first run: it now holds
   the spec, collection and environment IDs, and teammates' runs then update the same objects.
6. **In a team:** only one person runs the first sync and commits `.postman-sync.json` (with `specId` and
   `collectionId`). Everyone else pulls that commit before their first run. A run with empty IDs creates a new spec
   and collection (or adopts the one with the same name if there is exactly one), so two first runs before the
   commit give two of each.

## 2. Command line

```
postman-sync.sh [options]
```

| Option | Meaning |
|---|---|
| `-e, --env <name>` | Environment from the config (default `local`): the service URL that is checked and fetched |
| `-c, --config <path>` | Config file (default: `.postman-sync.json` in this folder or the nearest parent) |
| `--no-ai` | Don't call Claude. New endpoints get the fixed fallback; decisions already stored in Postman are kept |
| `--ai-only` | Work out the decisions and print them; write nothing to Postman or the config |
| `--recreate` | Ignore the saved IDs and create a new spec, collection and environments (the old ones stay) |
| `--spec-only` | Fetch, check and print the spec as JSON (needs only the service) |
| `-n, --dry-run` | Check the config and print the plan; no network calls |
| `--init` | Write a `.postman-sync.json` template |
| `-v, --verbose` / `-q, --quiet` | More output / errors and warnings only |
| `-h, --help`, `--version` | Help, version |

Environment variables:

| Variable | Default | Meaning |
|---|---|---|
| `POSTMAN_API_KEY` | (none) | Required for a sync |
| `POSTMAN_API_URL` | `https://api.getpostman.com` | Postman API base URL (also `postman.apiBaseUrl`) |
| `NO_COLOR` | | Plain output |
| `POSTMAN_SYNC_HTTP_TIMEOUT` | 60 | Seconds per Postman API call |
| `POSTMAN_SYNC_TASK_TIMEOUT` | 300 | Seconds to wait for a generation or sync task |
| `POSTMAN_SYNC_RETRIES` | 3 | Retries after 429 or 5xx (POST is never retried, see section 7) |
| `POSTMAN_SYNC_AI_TIMEOUT` | 300 | Seconds per Claude call |
| `POSTMAN_SYNC_AI_RATE_WAIT` | 30 | Seconds to wait after a Claude rate-limit answer (doubles once) |

## 3. Config fields (`.postman-sync.json`)

| Field | Required | Meaning |
|---|---|---|
| `postman.workspaceId` | yes | Target workspace (UUID) |
| `postman.collectionName` | yes | Name for the spec, collection and environments created on the first run |
| `postman.specId` | written by the tool | Spec Hub spec. Empty: the one spec with `collectionName` is used, or a new one is created |
| `postman.collectionId` | written by the tool | Collection generated from the spec. Empty: the one generated collection is used, or a new one is generated |
| `postman.removeOrphans` | no (`false`) | `true` lets Postman **delete** every request that is not an endpoint of the spec, **including handmade requests**. `false` moves requests of removed endpoints to "Removed endpoints" |
| `postman.apiBaseUrl` | no | Postman API base URL |
| `openapi.endpoint` | no (`/v3/api-docs`) | Spec path, relative to the environment's `baseUrl` |
| `environments.<name>.baseUrl` | yes | Service URL for that environment |
| `environments.<name>.healthEndpoint` | no | Checked before the spec is fetched (only for the `-e` environment) |
| `environments.<name>.blocked` | no | `true`: never run against it and create no Postman environment for it |
| `environments.<name>.postmanEnvironmentId` | written by the tool | The Postman environment for it |
| `ai.model` | no (`"sonnet"`) | Claude model or alias, e.g. `"sonnet"`, `"opus"` |
| `ai.maxBudgetUsd` | no (1) | Spending cap per Claude call (USD) |
| `ai.maxRunBudgetUsd` | no (5) | Spending cap per run; later operations use the fallback. With parallel calls, it can be passed by up to 3 calls in flight |
| `ai.batchSize` | no (15) | Operations per Claude call (1–15) |
| `ai.parallel` | no (4) | Claude calls at the same time (1–4). Lower it if you hit rate limits |

Every field is checked before any network call, and all problems are listed at once. One config = one collection:
for a second API or a springdoc group, use a second config and `-c`.

## 4. What is stored where

| Where | What |
|---|---|
| `.postman-sync.json` (your repo) | IDs only: `specId`, `collectionId`, `postmanEnvironmentId`s |
| Postman spec (Spec Hub), file `index.json` | A copy of your spec plus postman-sync's additions, each marked in `x-postman-sync`: Claude's or the fallback's names, descriptions, examples, path variables, captures; the folder names and order, request order, auth info and sync options at the root. This copy is the baseline: the next run compares against it |
| Postman collection | Generated by Postman from the spec. postman-sync sets only the collection auth, two managed scripts and the variables `bearerToken`, `postmanSyncRequests` (request ID → endpoint), `postmanSyncOperations`, `postmanSyncAuth`. Your own variables and scripts are kept |
| Postman environments `<collectionName> - <env>` | `baseUrl` (shared value). `bearerToken`, `loginEmail`, `loginPassword` are secrets with an empty shared value; set your own current values in Postman. Variables you add are kept |
| Your project code | Never changed |

**Base path:** if the spec's server URL has a path (for example `http://localhost:8081/api`, or a Swagger 2.0
`basePath`), it is added to each environment's `baseUrl` unless the `baseUrl` already ends with it. Example:
`baseUrl: http://localhost:8081` and server `/api` → environment `baseUrl` `http://localhost:8081/api`.

**Servers:** springdoc writes the URL it was fetched from ("Generated server url"). postman-sync replaces it with
the first non-blocked environment's `baseUrl`, so `-e local` and `-e staging` don't flip the collection. A server you
wrote in code is kept.

## 5. Claude decisions

Asked only for what is new or changed (nothing on a run without API changes):

- **Folders:** name and description of new tags (springdoc's `xyz-controller` tags only; a real `@Tag` name is
  code and wins), the folder order when tags were added or removed, and the request order of folders with new
  endpoints: register, log in, create, list, get, update, other actions, delete last.
- **Endpoints:** request name (≤ 60 characters, only if the code has no summary), description (only if the code
  has none; marked `[generated]`), a valid example body, `{{variable}}` path values, values to save from the
  response (for example `productId` from `id`), and the login/register operations and token path.
- **Body shapes:** an object; a list of objects (`List<Dto>`: Claude decides one item, sent as `[ {...} ]`); a list
  of plain values (`List<String>`: `["{{userUuid}}"]`); a plain value. Each is checked against its schema.
- **Only the broken part falls back:** if one field of Claude's answer is still invalid after the retry (for
  example the example body), only that field uses the fixed rule; the name and description are kept.
- **Asked again once:** an endpoint whose Claude answer was not usable is marked in Postman's copy and asked again
  on the next run (once; not with `--no-ai`). Endpoints stored with a fallback name `METHOD /path` are asked again too.
- **Code values always win:** a summary, description or example in your code is never replaced.
- **Validated:** only asked fields, length limits, unique names per folder, example bodies with every required
  property and nothing outside the schema, real path parameters and operations. Invalid parts are asked once more,
  then the fallback is used and the report says so.
- **Calls:** one folder call, plus batches of whole folders (≤ `ai.batchSize` operations). The folder call and the
  batch with the login run first; the other batches then run up to `ai.parallel` at a time.
- **Spec text is data:** it is wrapped and declared as data, so instructions inside it are ignored (and reported).
- **Fallback** (`--no-ai`, no `claude` CLI, or an invalid answer): folder = tag without `-controller`, Title Case;
  request = `METHOD /path`; spec order; deterministic example values that follow the schema rules
  (`format: email` → `{{$randomEmail}}`).

Typical cost with `sonnet`: first run of 19 endpoints, 3 calls, about $0.06 and 15 s; one changed endpoint, about
$0.01; 250 endpoints, about $0.90 and 75 s.

## 6. Sync behaviour you should know

- **Generated requests are reset on every sync.** "Sync example values" is always on: Postman rewrites request
  bodies, descriptions, headers and saved examples from the spec. Request scripts, collection scripts and your own
  requests are kept. Hand edits also mark the collection out-of-sync, so the next run syncs it back.
- **Order:** a new collection follows the decided order. Later syncs never reorder existing requests, and new
  requests go to the end of their folder. postman-sync does not reorder existing requests; you can by hand.
- **Removed endpoints:** their requests move to "Removed endpoints" (reported, never deleted). Delete them there
  when you no longer need them, or use `removeOrphans: true` (which also deletes handmade requests).
- **Endpoints that come back** (branch switch, revert): before the sync, postman-sync moves the request from
  "Removed endpoints" back to the folder of its tag (the last copy, if there are several). Postman re-links it, so
  it keeps its ID. Reported as "Moved into their tag folder before the sync".
- **Tag changed to an existing folder:** the request (one from the request map, never a handmade one) is moved to
  that folder before the sync and keeps its ID.
- **Renamed paths, and tags changed to a new folder name:** Postman creates new requests (new IDs); the old ones
  go to "Removed endpoints".
- **Auth:** without security schemes in the spec, the collection uses Bearer `{{bearerToken}}`. Logging in (or
  registering) saves the token into the active environment. Log in and register are always sent without a token. If
  the spec has security schemes, Postman sets the collection auth from them and postman-sync leaves it alone.
- **Tests:** every synced request checks its documented 2xx status and a response time under 2000 ms.

## 7. Exit codes

| Code | Meaning |
|---|---|
| 0 | Success. "Sync complete!" is printed only after verification |
| 1 | Unexpected error |
| 2 | Bad command-line arguments |
| 3 | Setup: missing tool, API key or config problem |
| 4 | Service down or unhealthy, or the spec can't be fetched or isn't valid |
| 5 | Postman API error (key, access, not found, task failed or timed out) |
| 6 | Another postman-sync is running for this project |
| 7 | Verification failed: an endpoint has no request, or Postman doesn't report the collection in-sync |

A POST that gets no clear answer is never resent blindly: postman-sync looks the object up by its exact name and
adopts it, retries once if there is none, and stops if there are several.

## 8. Troubleshooting

| Message | What to do |
|---|---|
| `POSTMAN_API_KEY is not set` | `export POSTMAN_API_KEY=PMAK-...` |
| `Postman rejected the API key (HTTP 401)` | The key is wrong or revoked: create a new one |
| `Workspace ... was not found, or this API key's user can't see it` / `this API key is not allowed to do that (HTTP 403)` | Check `postman.workspaceId`; the key's user must be a member of the workspace with edit rights |
| `Service is not running ... (connection refused)` | Start the service, or check `baseUrl` and `-e` |
| `needs authentication` (health or spec 401/403) | Make the health and spec endpoints public (`permitAll`) |
| `Got an HTML page instead of a spec` | `openapi.endpoint` points at Swagger UI; use `/v3/api-docs` |
| `is YAML, and yq is not installed` | Install mikefarah yq v4, or use the JSON endpoint |
| `Spec ... no longer exists` / `Collection ... no longer exists` | It was deleted in Postman: run with `--recreate` (or clear the ID) |
| `Collection ... is not generated from spec ...` | `collectionId` and `specId` don't belong together: fix the config or use `--recreate` |
| `N specs ... are named "..."` | Two first runs happened: put the right one in `postman.specId`, commit the config, and delete the other spec and collection in Postman |
| `Postman's copy of spec ... has no postman-sync markers` | Someone replaced the spec in Postman by hand; the run rebuilds it from your code (stored decisions are lost) |
| `Another postman-sync is already running` (exit 6) | Wait for the other run to finish |
| `The collection does not match the spec` (exit 7) | Run again; if it stays, open the collection link and check for a request that was deleted by hand |
| `Claude call ... failed` / `fell back to the fixed rules` | The run still completes with fallback names; check `claude` works (`claude -p hi`) or lower `ai.parallel` for rate limits |
| Requests fail with 401 in Postman | Set `loginEmail`/`loginPassword` current values in the environment and run "Log in" first |
| Requests go to the wrong URL | Check the environment's `baseUrl` (it includes the spec's base path, section 4) |

Use `-v` to see every API call (never the key).

## 9. Known limits

See README.md: order only for new collections and new requests; renamed folders and paths give new request IDs;
cookie parameters are dropped; run order across folders (4 of 19 demo requests fail in a full-collection run until
the test-case phase); generated requests are reset on sync; `removeOrphans: true` deletes handmade requests;
renamed paths and new folder names give new request IDs; the first sync must be run once, by one person (two first
runs create duplicates).
