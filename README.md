# postman-sync

Keeps a Postman collection in sync with your service's OpenAPI spec, with one command.

```bash
postman-sync.sh [-e env] [--no-ai] [--ai-only] [--no-test] [--retest "<METHOD /path>"] [-c config] ...
```

- **The script does all the fixed work** through the Postman REST API (curl + jq): checks, spec upload, collection
  generation and sync, environments, verification and the report.
- **Postman builds the collection.** The spec goes to Postman's Spec Hub; Postman generates the collection from it
  and syncs it on every later run. Claude never builds requests.
- **Claude only makes decisions**, and only for new or changed endpoints: folder and request names, order,
  descriptions, example bodies, path variables and which response values to save. It runs headless with **no tools,
  no MCP and no Postman key**, and returns JSON that the script validates. Without Claude (`--no-ai`, or no `claude`
  CLI) a fixed fallback is used.
- **Then it tests what changed** against your local service and saves the real responses as examples (Part 2):
  Claude reads your controllers, services, security config and exception handler (read-only Read/Grep/Glob, guarded:
  no secrets, no ignored or local-profile files, nothing outside the project), plans the cases and reviews the
  answers (JSON only, never a token); the script gets the token,
  sends every request with curl, redacts secrets and puts the examples into the spec copy, so they survive every
  later sync. No change = no tests, no prompt, no Claude call.
- **No extra files in your repo:** only `.postman-sync.json`, which stores the spec, collection and environment IDs.
  Claude's decisions are stored in Postman's copy of the spec (`x-postman-sync` markers), and that copy is the
  baseline for the next run.

## Quick start

```bash
cd your-api-project
/path/to/postman-sync.sh --init          # writes .postman-sync.json
# edit it: postman.workspaceId (the ID in the workspace URL), collectionName, environments
export POSTMAN_API_KEY=PMAK-...          # Postman > Settings > API keys; never stored by postman-sync
# start your service, then:
/path/to/postman-sync.sh                 # first run: creates the spec, collection and environments
git add .postman-sync.json && git commit -m "postman-sync IDs"
```

**In a team, one person runs the first sync** and commits `.postman-sync.json` with the `specId` and `collectionId`
it now holds. Everyone else pulls that commit first and then syncs, so all runs update the same spec and collection.

Run it again whenever the API changes. A run with no API change makes **no** Postman writes and no Claude calls
(about 8 s).

## Requirements

| Needed | For |
|---|---|
| bash 4.3+, curl, jq | always |
| `POSTMAN_API_KEY` | every sync (not for `--spec-only` or `--dry-run`) |
| `claude` CLI, logged in | Claude decisions (optional; otherwise the fixed fallback) and tests (needed for them) |
| your service on localhost, a user token | tests (optional; otherwise they are skipped) |
| yq (mikefarah v4) | only if the spec endpoint serves YAML |
| flock | optional; without it a `mkdir` lock is used (macOS) |

Node, npx and the Postman MCP server are **not** needed any more.

## What a run does

1. Checks the config, the key, the service health and the spec (OpenAPI 3.0/3.1 or Swagger 2.0, JSON or YAML).
2. Compares every endpoint with Postman's copy of the spec (sha256 of the operation, its path parameters and the
   schemas it uses; the operationId is left out): new, changed, removed, unchanged.
3. Decides names, order and examples for new or changed endpoints only (Claude or the fallback). Everything else
   is carried over from Postman's copy.
4. Uploads the spec copy if it changed, syncs the collection, and sets the collection's Bearer `{{bearerToken}}`
   auth, two managed scripts (status and time tests, saving the login token and captured IDs) and a request map.
5. Moves requests of removed endpoints to a **"Removed endpoints"** folder (never deletes them). When an endpoint
   comes back (for example after a branch switch), its old request is moved back to its folder before the sync, so
   Postman re-links it and it keeps its ID.
6. Creates or updates one environment per config environment: `<collectionName> - <env>`.
7. Verifies one request per endpoint and the in-sync state, then prints a summary with the collection URL.

Between steps 3 and 4, for new or changed endpoints (and `--retest`), on a local environment only: get a token
(`PSYNC_USER_TOKEN`, `auth.user` in the config, or a hidden prompt), build script cases (one invalid value each, no
token, bad token), let Claude read the code and plan success, business-rule, 404 and 403 cases with setup and cleanup, check the plan,
run it with curl, redact, let Claude review, and add the good answers as paired examples to the spec copy. They are
uploaded and synced in the same single upload. Exit 8 = synced, but the tests found possible bugs; exit 9 = synced,
but some tests could not run (a token rejected during the run, the service stopped, a missing token or header value):
the message says what was not run and gives the exact `--retest` command. Headers the code requires (for example
`X-Internal-Secret` checked in a filter) are found from the code, sent as `{{internalSecret}}` in Postman and filled
from `PSYNC_HEADER_X_INTERNAL_SECRET` in the tests. Every failure or skip prints what happened, Why, Done, Not run and
Fix; the last line is always `Result: exit <code> - <summary>`. Details: GUIDE.md
section 10.

```bash
export PSYNC_USER_EMAIL=... PSYNC_USER_PASSWORD=...     # with "auth": {"user": {"type": "login", ...}} in the config
/path/to/postman-sync.sh -e local                       # sync, then test what changed
/path/to/postman-sync.sh -e local --plan-only           # only show Claude's test plan: nothing sent or written
```

Verdicts are saved in Postman's copy of the spec: a possible bug stays reported (exit 8) on later runs until the
endpoint changes or you `--retest` it: after fixing a bug in the code without a spec change, run
`--retest "<METHOD /path>"` to clear it. Endpoints that call outside services (mail, SMS, push, payment, external HTTP,
queues; found in the code) don't get their success cases run unless you add `--allow-side-effects`. JSON,
`x-www-form-urlencoded` and `multipart/form-data` bodies are tested (file fields get a small generated file);
binary answers (PDF, CSV, images, octet-stream) are saved as a short note, answers over 50 KB are marked truncated.

## Test profile (optional)

Real services have more than a user and an admin: roles like patient or practitioner, secret headers, IDs from other
services, outside calls that may or may not really send something locally. `postman-sync --discover` lets Claude read
the codebase once and proposes these facts with evidence (file and line); the script checks each one, you answer the
open questions (how to get each role's token, what each outside call does on your machine, which IDs come from
outside), and the profile is saved in `.postman-sync.json`. Later runs use it as fixed facts, so results stay the same
from run to run. `--review` answers new questions; `--discover --changed` re-checks only facts whose files changed.
Without a profile nothing changes. Details: GUIDE.md section 11.

## Files

| File | Purpose |
|---|---|
| `postman-sync.sh` | the tool |
| `GUIDE.md` | full reference: flags, config fields, what is stored where, exit codes, troubleshooting |
| `.postman-sync.json.template` | config example (or use `--init`) |
| `CLAUDE.md` | notes for Claude Code working on this tool |

## Known limits

Most of these come from Postman's Spec Hub. See GUIDE.md for details and workarounds.

- **Order applies only to new collections and new requests.** A newly generated collection follows the decided
  folder and request order. Later syncs never reorder existing requests, and Postman adds new requests at the end
  of their folder. postman-sync does not reorder existing requests on purpose: you can reorder them by hand.
- **A new folder name means new request IDs.** If an endpoint's tag changes to a folder name that does not exist
  yet, or its path changes, Postman creates a new request and the old one goes to "Removed endpoints". (If the tag
  changes to a folder that already exists, postman-sync moves the request there first and the ID is kept.) Decided
  folder names are never changed for that reason.
- **Cookie parameters are dropped** by Postman.
- **Run order across folders:** one folder per tag, so a full collection run may use data before it exists. In the
  demo API, "Delete product" runs before "Place order" needs that product, and 4 of 19 requests fail in a full
  run. Each folder on its own works. The tests of postman-sync do not depend on this: they run their own steps.
- **Synced requests are generated.** "Sync example values" is always on, so Postman resets request bodies,
  descriptions, headers and saved examples on every sync. Scripts and your own requests are kept. Put lasting
  changes in your own requests, in scripts or in environment variables.
- **`postman.removeOrphans: true` also deletes handmade requests** (everything that is not an endpoint of the
  spec). The default `false` moves removed endpoints to "Removed endpoints" instead.
- **Switching between branches** that add and remove endpoints: the endpoints of the other branch wait in "Removed
  endpoints" and come back with the same request IDs when you switch back. Copies left there by older versions of
  postman-sync stay; delete them when you no longer need them.
- **The first sync must be done once, by one person.** Two first runs with no IDs in the config (two machines, or
  two people before the config is committed) create two specs and two collections. One person runs the first sync
  and commits `.postman-sync.json`; everyone else pulls it before syncing.
- **Tests run only against localhost**, only for new, changed or `--retest` endpoints, and need a user token and the
  `claude` CLI. An endpoint whose test was skipped (for example no token) is not tested again by itself on the next
  run; use `--retest "<METHOD /path>"`.
- **Tests change data in the local service.** They create and delete their own data, and they restore the calling
  account when a case changes it. Data without a DELETE endpoint (for example orders) or still in use stays and is
  listed ("left in the service"). Use a local test database.
- **No fixed IDs in changes:** PUT, PATCH and DELETE (and POST with a path ID) run only on IDs created in the same
  run, so "not found" cases are planned only for GET.
- **Admin and public endpoints come from reading the code** (Spring security config and annotations), and are
  listed in the report with file and line for you to check. A 403 the code did not predict is still sent once more
  with the admin token. Without an admin token admin-only endpoints are not tested.
- **Claude reads the project's source code** (read-only, through the guard hook). Secrets, ignored files, `.git`,
  keystores and `application-*`/`bootstrap-*` profile configs are blocked; a secret kept in another tracked file
  would still be readable, so keep secrets out of tracked files.
- **Possible bugs are Claude's judgement**, except auth surprises (access the code does not grant), which are always
  possible bugs. Exit 8 says "look at these";
  it does not fail the sync.
- **Request bodies:** JSON, `x-www-form-urlencoded` and `multipart/form-data` (file fields get a generated test file:
  text, PNG or PDF by the field's content type). Other body types are not tested. Binary answers are saved as a note
  (status, content type, size), not as the file; answers over 50 KB are kept truncated and marked.
- **Outside calls are found by reading the code;** a call Claude misses runs. Success cases of the endpoints it finds
  are skipped by default with a ⚠ warning (not exit 9); `--allow-side-effects` runs them, so use it only with test
  doubles or sandboxes.
- **When Claude's plan breaks a rule** after the retry, only the broken steps (for example a step on an ID that no
  endpoint of the spec creates) are dropped. If no usable plan is left, the fallback skips the success cases of
  POST, PUT, PATCH and DELETE, because without the code facts it is unknown whether they send mail, push or payments.
- **The test profile is only as good as its review:** Claude proposes the facts and the script checks that the code
  at the given line exists, not that Claude read it right. Check the roles and rules once in the review.
- **A saved possible bug keeps exit 8** on every run until the endpoint changes or is re-tested: after fixing the bug
  in the code without a spec change, run `--retest "<METHOD /path>"` to clear it. If the behaviour is fine (for
  example a public health check), add it to `tests.accepted` in the config; the summary prints the line to paste.
- **Cases that need an ID no endpoint creates** (for example a device registered by another service) are skipped on
  purpose with a warning, not exit 9: tests change or delete only what the same run created.
- **No token refresh during a run:** a token rejected mid-run stops the tests (exit 9); run the printed `--retest`
  command with a new token.
- **Required headers are found by reading the code;** a header checked somewhere Claude does not look (for example in
  a gateway in front of the service) is not known. A header stays in the requests while the file where it was found
  still mentions it.
- **Example names in Postman show the status text** ("Bad Request", the response description): the example key,
  `summary`, `description` and `x-postman-name` in the spec are ignored, and a rename through the Postman API is
  undone by the next sync. Claude's example name is kept as the example summary in the spec.
- **Examples added in the collection itself are reset** by "Sync example values"; add lasting examples in the spec
  (your code or the Spec Hub copy).
- **A hand-made example added in the Spec Hub copy** of an endpoint that has not changed since postman-sync 3.1 makes
  that endpoint look changed once (it is then re-tested, and the example is kept).
- **Saved responses are named by status in the collection** ("Bad Request"): Postman names them from the response
  description, one per status. Claude's names ("400 - name too long") are the example summaries in the spec. Each
  saved response is paired with its own request body and parameters.
