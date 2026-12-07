# CLAUDE.md - postman-sync

## Overview

`postman-sync.sh` keeps a Postman collection in sync with a service's OpenAPI spec. User docs: README.md (overview,
Known limits) and GUIDE.md (reference). Keep both in step with any behaviour change.

## Design (fixed: ask the user before changing it)

- One command: `postman-sync.sh [-e env] [--no-ai] [--ai-only] [-c config] ...`
- The script does all fixed work through the Postman REST API (curl + jq): checks, spec upload, collection
  generation/sync (Spec Hub), environments, verification, report.
- Postman builds and updates the collection from the spec. Claude never builds requests.
- Claude makes decisions only, for new or changed endpoints, in headless `claude -p` calls with no tools
  (`--tools ""`), no MCP (`--strict-mcp-config` with an empty config), no settings (`--setting-sources ""`) and no
  Postman key. It answers JSON (`--json-schema`) that the script validates; invalid → one retry → fixed fallback.
- No extra files in the project: only `.postman-sync.json` (specId, collectionId, environment IDs). Decisions live in
  Postman's copy of the spec under `x-postman-sync` markers; that copy is the baseline for the next run.

## Code map (postman-sync.sh)

| Area | Functions |
|---|---|
| Config, key, lock | `find_config`, `validate_config` (one jq pass), `load_api_key`, `acquire_lock` (flock on the config) |
| Service and spec | `check_service_health`, `fetch_spec`, `make_code_view` (drops Spring Authentication params, finds the server base path) |
| Postman API | `pm_api` (retries; POST never retried), `pm_create` (adopt by exact name), `pm_wait_task`, `config_set` |
| Diff | `load_baseline`, `sig_hashes` (sha256, operationId excluded), `diff_operations` |
| Decisions | `compute_needs`, `fallback_decisions`, `decide`, `ai_decide` (parallel batches), `finish_decisions`, `build_copy` |
| Spec Hub | `find_spec`, `create_spec`, `resolve_collection`, `generate_collection`, `upload_spec`, `set_sync_options`, `sync_collection` |
| Collection | `restore_returning` (before a sync: requests back into their tag folder, so IDs are kept), `find_stale`/`move_stale` ("Removed endpoints"), `build_collection_patch`, `setup_collection` |
| Environments, end | `sync_environments`, `verify_sync`, `report` |

The jq helpers are in `JQ_LIB` (single-quoted: no apostrophes in its comments).

## Rules when changing it

- Never print the Postman key or any part of a JWT. The key reaches curl through a file descriptor, not argv.
- Never delete anything in Postman. Stale requests are moved, not deleted; deletion happens only through Postman's
  own orphan removal when the user sets `postman.removeOrphans: true`.
- Test against a test workspace only; one config = one collection.
- Parallel Claude calls must only write files named after their own call or batch; merge in batch order.
