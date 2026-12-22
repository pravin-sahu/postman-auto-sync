# postman-sync guide

Reference for postman-sync 3.2. For an overview, everyday commands and the Known limits, see README.md.

Contents: 1. Setup · 2. Command line · 3. Config fields · 4. What is stored where · 5. Claude decisions ·
6. Sync behaviour you should know · 7. Exit codes · 8. Troubleshooting · 9. Known limits ·
10. Tests and saved examples · 11. Test profile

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
| `--no-ai` | Don't call Claude. New endpoints get the fixed fallback; decisions already stored in Postman are kept. Also means no tests |
| `--ai-only` | Work out the decisions and print them; write nothing to Postman or the config |
| `--no-test` | Don't test; the sync still runs (section 10) |
| `--retest "<METHOD /path>"` | Also test this endpoint when it did not change (repeatable), e.g. `--retest "POST /api/products"` |
| `--retest-all` | Test every endpoint |
| `--plan-only` | Show Claude's checked test plan (phase, endpoint, case, role, body keys, expected status, what would not run) and the code facts. No login, no test request, nothing saved, nothing written to Postman or the config (Part 1 decisions are worked out, as with `--ai-only`) |
| `--allow-side-effects` | Also run the success cases of endpoints that call outside services (default: skipped with a warning) |
| `--discover [--changed]` | Test profile: Claude reads the codebase once, the script checks the facts, you answer the questions; no sync (section 11). `--changed`: re-check only facts whose files changed |
| `--review` | Answer the open questions of the test profile, accept or edit it; no sync (section 11) |
| `--recreate` | Ignore the saved IDs and create a new spec, collection and environments (the old ones stay) |
| `--spec-only` | Fetch, check and print the spec as JSON (needs only the service) |
| `-n, --dry-run` | Check the config and print the plan, including the test steps; no network calls, no Claude, no app requests |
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
| `PSYNC_USER_TOKEN`, `PSYNC_ADMIN_TOKEN` | | Tokens for the tests (first choice, section 10). With a test profile: `PSYNC_<ROLE>_TOKEN` per role. Never stored or printed |
| `PSYNC_FIXTURE_<NAME>` | | IDs from other services for a test profile (section 11) |
| `PSYNC_NO_SPINNER` | | `1` turns the progress spinner off |
| `POSTMAN_SYNC_DISCOVER_TIMEOUT` | 1500 | Seconds per Claude call of `--discover` |
| `PSYNC_HEADER_<NAME>` | | Value of a header the code requires (section 10), e.g. `PSYNC_HEADER_X_INTERNAL_SECRET`. Never stored, printed or shown to Claude |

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
| `ai.discoverMaxTurns`, `ai.discoverBudgetUsd` | no (40, 3) | Limits per Claude call of `--discover` |
| `auth.user` | for tests | How the tests get the user token (types below). Without it: `PSYNC_USER_TOKEN` or the hidden prompt |
| `auth.admin` | no | The same for an admin token (403 role cases, admin-only endpoints) |
| `tests.enabled` | no (`true`) | `false` turns testing off |
| `tests.maxCasesPerEndpoint` | no (12) | Cases per endpoint (1–50), most important first |
| `tests.timeoutSeconds` | no (15) | Per request |
| `tests.sensitiveFields` | no | Field names whose values are replaced by `<redacted>` (default `password`, `accessToken`, `refreshToken`, `token`, `secret`; any name containing "password" or "secret" too) |
| `profile` | written by `--discover` | The test profile (section 11) |
| `tests.accepted` | no | Findings you accept, so they are no longer possible bugs (and no longer keep exit 8): a list of `{"endpoint": "GET /health", "case": "s-get-health-no-token", "reason": "health is public"}`. Instead of `case`, `status` (the answer status) accepts every possible bug of that endpoint with that status. The summary prints the line to paste for each possible bug. Also clears saved possible bugs of earlier runs |

`auth.<role>.type` (the config holds only names of shell variables, never a secret):

| Type | Fields | The token |
|---|---|---|
| `login` | `emailEnv`, `passwordEnv` (names of shell variables); optional `loginOperation` (`"POST /api/auth/login"`), `tokenPath` (`"accessToken"`) | The script logs in with the decided login request (Part 1 auth decision, or the override) and reads the token at `tokenPath` |
| `client-credentials` | `tokenUrl`, `clientIdEnv`, `clientSecretEnv`, `scope` | OAuth2 client credentials; the token is `access_token` |
| `command` | `command` | A command that prints a token (run with the test timeout; its stderr is not logged), e.g. `"gcloud auth print-identity-token"` |
| `token-env` | `env` | The name of a shell variable that holds the token |
| `none` | | No token (an API without auth) |

Every field is checked before any network call, and all problems are listed at once. One config = one collection:
for a second API or a springdoc group, use a second config and `-c`.

## 4. What is stored where

| Where | What |
|---|---|
| `.postman-sync.json` (your repo) | IDs only: `specId`, `collectionId`, `postmanEnvironmentId`s |
| Postman spec (Spec Hub), file `index.json` | A copy of your spec plus postman-sync's additions, each marked in `x-postman-sync`: Claude's or the fallback's names, descriptions, examples, path variables, captures; the folder names and order, request order, auth info and sync options at the root. This copy is the baseline: the next run compares against it |
| Postman collection | Generated by Postman from the spec. postman-sync sets only the collection auth, two managed scripts and the variables `bearerToken`, `postmanSyncRequests` (request ID → endpoint), `postmanSyncOperations`, `postmanSyncAuth`. Your own variables and scripts are kept |
| Postman environments `<collectionName> - <env>` | `baseUrl` (shared value). `bearerToken`, `loginEmail`, `loginPassword` are secrets with an empty shared value; set your own current values in Postman. Variables you add are kept |
| Postman spec, test examples | The real responses of the tests, as paired request/response examples next to the decided ones (section 10), marked in `x-postman-sync.generatedExamples` |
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
| 8 | The sync succeeded, but the tests found possible bugs (listed under "Tests" in the summary) |
| 9 | The sync succeeded, but some tests could not run: a token was rejected during the run, the service stopped, a token or header value is missing, the claude CLI is missing, a Claude budget cap was hit, or testing failed. Cases skipped on purpose (success cases of endpoints with outside calls, without `--allow-side-effects`) are a ⚠ warning only. The message lists what was not run, by endpoint, with the exact `--retest` command. 9 comes before 8: when tests are incomplete, the possible bugs of the cases that ran are listed too |

Tests skipped on purpose (`--no-test`, `--no-ai`, `tests.enabled: false`, nothing changed, a non-local environment)
are exit 0.

**Messages.** Every failure or skip has the same form:

```
✖ Testing stopped: the user token was rejected (HTTP 401) at PUT /api/users/me [s-put-api-users-me-fullname-too-long]
    Why:     it worked for 4 request(s) before, and GET /api/users/me, which worked earlier, now answers 401 too: ...
    Done:    5 request(s) ran; examples are saved only for endpoints whose cases all ran (the others keep their earlier examples)
    Not run: 16 case(s) on 3 endpoint(s):
             GET /api/orders: 4 case(s)
             ...
    Fix:     Get a new user token (it came from login (auth.user)), then run:
             postman-sync.sh -e local --retest "GET /api/orders" --retest "POST /api/orders" --retest "PUT /api/users/me"
```

`✖` = a step failed, `⚠` = something was skipped or fell back. In the summary of the tests ("What to do"), a `✖`
message is shown in full and a `⚠` message as its headline and its Fix lines (the command to run); `-v` shows every
message in full. For a stop of the whole run, "Done" names the steps
that finished and how many writes reached Postman, "Not run" the steps that did not. The last line of every run is
`Result: exit <code> - <summary>`.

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
| `Tests: skipped: no user token (...)` | Set `PSYNC_USER_TOKEN`, add `auth.user`, or run in a terminal to be asked. The reason in brackets says which part is missing |
| `Tests: skipped: environment "x" is not on this machine` | Tests only run against localhost, 127.0.0.1 or ::1. Use `-e local` |
| `POSSIBLE BUG: ...` (exit 8) | Check the endpoint; if it is correct behaviour, run again with `--retest "<METHOD /path>"` after a fix, or ignore it |
| `left in the service: ...` | Something the tests created could not be deleted (no DELETE endpoint, or still in use). Restart a local test database to reset it |

Use `-v` to see every API call (never the key).

## 9. Known limits

See README.md: order only for new collections and new requests; renamed folders and paths give new request IDs;
cookie parameters are dropped; run order across folders (4 of 19 demo requests fail in a full-collection run);
generated requests are reset on sync; `removeOrphans: true` deletes handmade requests; renamed paths and new folder
names give new request IDs; the first sync must be run once, by one person (two first runs create duplicates); and
the testing limits listed there.

## 10. Tests and saved examples

After a sync with new or changed endpoints, postman-sync tests those endpoints against your **local** service and
saves the real responses as examples. Nothing to test (no API change) = no requests, no prompt, no Claude call.

**When:** only if the `-e` environment's `baseUrl` is `localhost`, `127.0.0.1` or `::1` (not blocked), neither
`--no-test` nor `--no-ai` is given and `tests.enabled` is not `false`; those are skipped on purpose (exit 0). If a
token or the `claude` CLI is missing, the tests are not run and the run ends with exit 9 and a message with the fix.
If testing stops with an error, the sync still completes with the Part 1 result.

**Token order** (per role; the first that works wins): 1. `PSYNC_USER_TOKEN` / `PSYNC_ADMIN_TOKEN`;
2. `auth.<role>` in the config; 3. a hidden prompt (`Paste user token:`, then `Paste admin token (Enter to skip):`),
only in a terminal and only when there is something to test. A pasted `Bearer ` prefix is removed. Tokens stay in
shell variables in memory: they are never written, logged, printed or put on a command line (curl gets them through
a file descriptor). Before the requests, each token is checked once with a GET that needs only the token.

**A token rejected during the run stops the tests (no refresh).** An unexpected 401 or 403 with a token is checked
against the last GET that worked with it; if that is rejected too (or there is nothing to compare and the answer is
401), no more requests are sent. Cleanup steps still run with the tokens that work; the message lists the cases not
run by endpoint, what was left in the service, and the exact `--retest` command (exit 9). If the service stops
answering (no answer and the health check fails), the tests stop the same way. Without an admin token, the cases that
need it (admin-only endpoints per code, steps that need an ID only an admin-only endpoint creates, and an unexpected
403 with the user token) are not run and listed (exit 9).

**Headers the code requires.** The plan reports headers other than `Authorization` that the code checks (a filter,
an interceptor or a required `@RequestHeader`) and the spec does not document: name, endpoint patterns, file and line,
and the status for a missing or wrong value. The script gives Claude the places that read headers (file:line from
`git grep`) and checks each answer: a valid name, a file of the project with that line, the name in that file or (when
the code keeps it in a constant) in another tracked file of the project, and patterns that match operations. It is saved in `x-postman-sync.requiredHeaders`, and each of its endpoints gets a required
header parameter `"{{internalSecret}}"` (camelCase of the name without `X-`) in the spec copy, so the Postman requests
send it; every environment gets the variable as a secret with an empty shared value. The value comes from
`PSYNC_HEADER_<NAME>` (upper case, `-` becomes `_`), else a hidden prompt in a terminal, else the cases that need it
are not run (exit 9). It stays in memory, reaches curl through a file descriptor, is redacted everywhere and is never
shown to Claude (the code guard also blocks files that hold it). The script adds a missing-header and a wrong-value
case per endpoint. If the service rejects the value while the token works, the remaining cases of those endpoints are
not run (exit 9). On later runs the header stays while its file still mentions it; when the code no longer does, it
is removed from the requests (with a message).

**Steps** (one upload and one sync per run, as before):

1. **Script cases** (fixed rules, from the decided example body, exactly one change each): a required field
   missing, `maxLength`+1, `minLength`-1, below `minimum` / above `maximum` (exclusive bounds respected), an invalid
   `email`/`date`/`date-time`/`uuid`, a value outside the `enum`, a wrong type, too few/too many items; no token and
   a malformed token → 401. Expected status: the documented 400/422, else 400; 401 for auth.
2. **Claude reads the code and plans** (one call per batch, same batches, model, parallel calls and budget as the
   decisions; up to 12 turns per call). It first reads the security config, the exception handler and the
   controllers and services of the endpoints, then plans a success case, business rules from the code (409 more than
   stock, wrong state change, duplicate, delete in use), 404 with ID 999999 on GETs, 403 with the user token on
   admin endpoints, and the setup/cleanup steps that create and delete what the cases need. Expectations follow the
   code; the spec stays the contract (a 5xx is never expected, and a check in the code that is stricter than the
   spec gets a case that hits it). It also lists the public and admin-only endpoints it found, each with file, line
   and rule. Unique values use `{{run}}` (a tag per run).
3. **The plan is checked:** known endpoints only, only documented query and header parameters (never
   Authorization/Cookie/Host), no URLs or hosts, variables only after a step captures them, PUT/PATCH/DELETE (and
   POST with a path ID) only on IDs created by a POST in this run (never a fixed ID, never the log-in), a cleanup step
   that restores the calling account when a case changes it (`PUT /users/me`), at most `maxCasesPerEndpoint` cases.
   Each code fact must name a known endpoint, a file of the project and a line in it.
   Invalid → asked once more → the steps that still break a rule (and the steps that depend on them) are dropped and
   the rest of Claude's plan runs, with its code facts (a ⚠ message lists them). Only when a problem names no step,
   or Claude did not answer, the fallback runs: the script cases plus one success case from the decided example. A
   fallback plan has no code facts, so the success cases of POST, PUT, PATCH and DELETE are skipped (⚠, not exit 9):
   it is unknown whether they call outside services. `--allow-side-effects` runs them.
   Then the facts are applied: steps on admin-only endpoints use the admin token (except 403 cases), and the
   no-token script case of a public endpoint expects its documented 2xx.
4. **Run** with curl, only to the local `baseUrl`: setup → cases (deletes last) → cleanup, `--max-time
   timeoutSeconds`. Status, content type, `Location`, body (≤ 50 KB) and time are recorded. A failed setup step
   skips the steps that depend on it. A 403 with the user token where 403 was not expected is sent once more with
   the admin token (that endpoint then uses admin). At the end, every resource a POST created in this run is deleted
   through the DELETE endpoint with the same path variable, if it is still there; what cannot be deleted is listed.
5. **Redaction**, before anything is written, shown to Claude or saved: every token value, the login passwords, JWT
   patterns, `Bearer` values and `sensitiveFields` (recursively) become `<redacted>`. In saved request bodies a
   password is `{{loginPassword}}` and the email of the log-in body `{{loginEmail}}`.
6. **Claude reviews** each case (one call per batch): `expected`, `learned` (another status that is fine for this
   API, with a reason), `possible-bug` (with a reason) or `plan-error`, plus an example name ("400 - name too long",
   at most 60 characters). Claude may read the code here too. Checked; invalid → once more → by status only
   (match = expected, 5xx = possible bug, other = not saved). **Auth surprises are always possible bugs**, whatever
   the review says: a 2xx without a token or with a malformed one on an endpoint the code does not make public, or
   a 2xx with the user token on an admin-only endpoint or where 403 was expected.
7. **Saved** (expected and learned cases with a response body): one paired example with the same key in the
   request body, the path and query parameters the case set, and the response at its real status and content type.
   An undocumented status gets a plain response description. Possible bugs and plan errors are reported, never
   saved. 2xx answers to no-token cases are not saved. Success examples come first, so Postman shows them by
   default.

**What Claude sees and never sees:** Claude sees the trimmed endpoint details, the decided examples, the script
cases, the roles, for the review the redacted (trimmed) answers, and the project's source code through read-only
tools. The plan and review calls run in the project root (the git root, else the config's folder) with only Read,
Grep and Glob (Bash, Write, Edit, NotebookEdit, WebFetch, WebSearch and all MCP servers are off, no settings files
are loaded, sessions are not saved). A PreToolUse hook checks every tool call and blocks it (exit 2; any error
blocks too) when the path is outside the project root, gitignored (`git check-ignore`), in `.git/`, a `.env*`,
`*.pem`, `*.key`, `*.jks`, `*.p12`, `*.pfx` or `*.keystore` file, an `application-*` or `bootstrap-*` profile config
(local or secret values), or a file that holds a private key, a JWT or a password or token of this run. A folder
search may only list file names (the content of each file is then read through the same check). Claude never sees a
token, a password or the Postman key, and never runs anything: the script sends every request. The Part 1 decision
call has no tools.

**Where examples live:** in Postman's copy of the spec (the same file as the decisions), marked in
`x-postman-sync.generatedExamples` (keys), `examplePaths` (what the tool added) and `exampleBackups` (a single
`example` that had to give way to the `examples` map). Postman builds the collection's saved responses from them on
every sync, so they survive later syncs. Changed or `--retest` endpoints get fresh examples; unchanged endpoints keep
theirs exactly. Examples you add by hand in the Spec Hub copy are kept (also when the endpoint changes, if the
place still exists). Examples you add in the collection itself are reset by "Sync example values" (section 6).
Above 8 MB the spec keeps only the first example per status, with a warning (Spec Hub's limit is 10 MB).

**Saved verdicts:** each case's final verdict (verdict, status, expected, reason, name, date) is saved per operation in
`x-postman-sync.verdicts` of the spec copy. Endpoints tested in full get new verdicts; the others keep theirs, and a
changed endpoint starts without. Saved possible bugs are reported on every later run ("Possible bugs saved by
earlier runs") and keep exit 8 until the endpoint changes or is tested again with `--retest`. With `--retest-all`, a
case of an unchanged endpoint not named with `--retest` that answers the same status as before keeps its saved
verdict, without asking Claude. Auth surprises are always possible bugs.
After fixing a bug in the code without a spec change, the endpoint does not count as changed: run
`--retest "<METHOD /path>"` to test it again and clear the saved possible bug.

**Outside calls:** the plan lists endpoints whose success path calls a service outside this one (mail, SMS, push,
payment, external HTTP or webhooks, message queues), with file and line; each is checked like the other code facts.
Their success-path steps (expected 2xx) are not run by default: a ⚠ message lists them with the place in the code and
the exact command with `--allow-side-effects`. This is on purpose, so it does not cause exit 9. Validation cases that
fail before the outside call still run.

**Bodies and answers:** JSON, `application/x-www-form-urlencoded` (encoded in memory) and `multipart/form-data`
(fields through a curl config on a file descriptor; a file field, `"{{testFile}}"` in the plan or `format: binary` in
the schema, gets a small generated file: text, PNG or PDF by the field's encoding). JSON, XML, text/plain and
text/html answers are saved as they are; other content types (PDF, CSV, images, octet-stream, ...) are saved as a note
with status, content type and size. Answers over 50 KB keep the first 50 KB, are marked truncated, and their example
name ends in "(truncated)".

**IDs no endpoint creates:** a case that needs an ID which no operation of the spec returns (for example a device
registered elsewhere) can never run in a test run, because tests change or delete only what the same run created. It
is skipped on purpose with a ⚠ message (not exit 9), like a case that needs an ID only an outside-call endpoint creates.

**While it runs:** in a terminal, a slow spinner shows what is happening (Claude choosing names, reading the code and
planning, the requests with a step counter, the review, Postman tasks) and the seconds so far. It never appears in
logs, pipes or CI (`PSYNC_NO_SPINNER=1` turns it off).

**Summary:** sections with a label: Operations, Claude, Collection (with the link), Postman writes, Environments,
then Tests: ✔ passed, ~ different but fine (one line per kind, e.g. "403 instead of 401 on 4 endpoint(s)"), ✓
accepted, ✖ possible bugs (with an example `tests.accepted` line), ○ not run (grouped by reason), ! not saved, the
code facts (file name and line), and "What to do". Commands in messages use `postman-sync` when that is the command on
the PATH. `-v` adds the tokens, the full reasons and paths, Claude's notes, the Claude usage in detail and every
message in full.

Typical figures (`sonnet`): demo API with 19 endpoints, all tested: about 115 cases and 80 examples, plan about
$0.30-0.40, review about $0.20-0.35, 1.5-2.5 minutes; one changed endpoint about $0.07 and 45 s; no change: no Claude
call, about 10 s. A 57-endpoint service: about 290 cases, $1.5-2, about 9 minutes.

In the collection, Postman names each saved response after the response description (for example "Bad Request"),
so several examples of one status share that name; Claude's name is the example summary in the spec. The example
key, `summary`, `description` and `x-postman-name` do not change it; a rename in the collection makes it out-of-sync
and is undone by the next sync.

## 11. Test profile (optional)

Without a profile, every run finds the project facts again (roles user/admin, public endpoints, headers, outside
calls) and the answers can differ between runs. A **test profile** stores them once, checked by the script and
confirmed by a person, under `"profile"` in `.postman-sync.json` (committed; only variable or command names, never a
value). Without a `"profile"` everything behaves as described in section 10.

```bash
postman-sync --discover            # Claude reads the codebase once, the script checks every fact, you answer the questions
postman-sync --review              # answer open questions later, accept or edit the profile
postman-sync --discover --changed  # re-check only the facts whose source files changed (shows what changed)
```

**What it holds** (every fact has evidence `file:line` that the script checks; a fact it cannot check, or one Claude
doubts in its second pass, becomes a question instead):

| Key | Content |
|---|---|
| `roles` | Each role (e.g. `patient`, `practitioner`, `admin`) with `token`: `{}` = `PSYNC_<ROLE>_TOKEN`, else `auth.<role>` of the config, else ask; or `{"type": "login", "emailEnv": ..., "passwordEnv": ...}`, or `{"type": "command", "command": ...}` |
| `endpointRoles` | Per endpoint: `allow` and `deny` roles |
| `public` | Endpoints that need no token |
| `headers` | Required headers: `env` (the variable with the value), `postmanVar`, `endpoints` (patterns), `status` |
| `fixtures` | IDs from other services: `env` (variable with the ID, default `PSYNC_FIXTURE_<NAME>`), `modify` (false: read requests only) |
| `outsideCalls` | Services the endpoints call: `kind`, `endpoints`, `local`: `unknown`, `sends`, `caught`, `outbox`, `stub`, `sandbox` or `no-worker` |
| `accepted` | Like `tests.accepted` |
| `questions` | Open questions; the endpoints they name wait (their cases are not run, exit 9) |
| `sources` | Content hash of every file a fact comes from |

**--discover:** two Claude calls with read-only code access (Read, Grep, Glob, the code guard; up to
`ai.discoverMaxTurns` turns, default 40, and `ai.discoverBudgetUsd` per call, default 3): the first finds the facts,
the second re-checks each one against the code. The script checks evidence, endpoints, role names, header names and
patterns. Then the review: how each role gets its token (never the token itself), what each outside call does
locally, how each fixture is provided, and every open question; then save (or edit first in `$EDITOR`). Without a
terminal the profile is saved with its open questions. Tokens, cost and time are reported. Example: the demo API (19
endpoints) took 43 s and $0.20; a 57-endpoint service 175 s and $0.85.

**Runs with a profile:** roles, tokens, headers, public endpoints, allow/deny, fixtures, the outside-call policy and
accepted behaviour come from the profile; Claude no longer finds them again, and the script rejects plan cases that
contradict it (a denied role expecting success, a role outside `allow`, no token on a non-public endpoint). The
script adds a 403 case for each denied role and a "needs the <role> token" case when no allowed role has a token. For
endpoints the profile lacks, Claude still reads their code: their facts are checked and added automatically (listed
under "Profile" in the summary); a new role, header, outside service or outside ID becomes a question. When a file
a fact comes from has changed, the summary says so; the old fact stays until `--discover --changed` re-checks it.

**Fixtures:** the IDs come from shell variables, in memory only; read requests may use them, changes only with
`modify: true`. A missing variable: those cases are not run, and the message names the variable (exit 9).

**Outside calls:** `sends` or `unknown`: success cases are skipped (warning, not exit 9); `caught`, `outbox`, `stub`,
`sandbox`, `no-worker`: they run and their answers are saved. `--allow-side-effects` still runs everything.
