# CLAUDE.md - postman-sync

## Overview

`postman-sync.sh` keeps a Postman collection in sync with a service's OpenAPI spec. User docs: README.md (overview,
Known limits) and GUIDE.md (reference). Keep both in step with any behaviour change.

## Design (fixed: ask the user before changing it)

- One command: `postman-sync.sh [-e env] [--no-ai] [--ai-only] [--no-test] [--retest "<M /p>"] [--retest-all] [--plan-only] [--allow-side-effects] [-c config] ...`;
  modes without a sync: `--discover [--changed]`, `--review` (test profile).
- The script does all fixed work through the Postman REST API (curl + jq): checks, spec upload, collection
  generation/sync (Spec Hub), environments, verification, report.
- Postman builds and updates the collection from the spec. Claude never builds requests.
- Claude makes decisions only, for new or changed endpoints, in headless `claude -p` calls with no tools
  (`--tools ""`), no MCP (`--strict-mcp-config` with an empty config), no settings (`--setting-sources ""`) and no
  Postman key. It answers JSON (`--json-schema`) that the script validates; invalid → one retry → fixed fallback.
- Testing (Part 2): after the decisions, for new/changed/`--retest` endpoints and a local `baseUrl` only. Claude
  plans and reviews only (same headless call, JSON validated, retry, fallback), and these two calls may read the
  project's code: `--tools`/`--allowedTools "Read,Grep,Glob"`, `--permission-mode dontAsk`, the rest disallowed,
  `--max-turns 12`, run in the project root, every tool call through the fail-closed code guard (PreToolUse hook,
  exit 2). Auth surprises are always possible bugs. The script gets the token, builds
  script cases, sends every request with curl, redacts, and merges paired examples into the spec copy before the
  single upload. Tokens only in shell variables (curl reads them from a file descriptor). Exit 8 = possible bugs,
  exit 9 = tests incomplete (9 wins). A token rejected mid-run stops testing (no refresh). Headers the code requires:
  found by the plan, checked, saved in `x-postman-sync.requiredHeaders`, `{{var}}` parameter in the spec copy, value
  from `PSYNC_HEADER_<NAME>` or a hidden prompt (memory only, never shown to Claude).
- Verdicts are saved per operation in `x-postman-sync.verdicts`; saved possible bugs keep exit 8 until the endpoint
  changes or is re-tested (`--retest` after a code-only fix). Endpoints with outside calls (code facts) skip success
  cases unless `--allow-side-effects`: a ⚠ warning, not exit 9. An invalid plan after the retry is pruned
  (`test_plan_prune`: broken steps and their dependants dropped); a fallback plan (no code facts) skips the success
  cases of POST/PUT/PATCH/DELETE the same way. Cases that need an ID no operation creates: skip code `no-creator`
  (⚠, not exit 9). `tests.accepted` in the config turns matching possible bugs into `accepted` (also saved ones).
- Output: a slow spinner (`spin_start`/`spin_text`/`spin_stop`, terminal only) during long steps; the summary is
  sections (`row`, `section`) with ✔ ~ ✓ ✖ ○ ! counts; long text shortened unless `-v`.
  JSON, form-urlencoded and multipart bodies; binary answers saved as a note; over 50 KB marked truncated.
  `--plan-only` prints the checked plan: no login, no request, no write.
- Test profile (optional, `"profile"` in the config; nothing changes without it): project facts with evidence found
  once (`discover_run`: two Claude passes with the code guard, script checks, `profile_review`), then fixed facts in
  runs (`profile_load`, `profile_apply_steps`, plan validation rejects contradictions); facts Claude finds for
  endpoints the profile lacks are checked and added (`profile_take_plan_facts`); project-level news is a question.
  Roles: `ROLES`/`ROLE_SET`/`is_role` (without a profile exactly user and admin); token sources via `AUTH_FILE`.
- Messages: every failure or skip uses `msg_block` / `die` / `test_msg` (what, Why, Done, Not run, Fix with the exact
  command); in the test summary `show_messages` prints ✖ in full and ⚠ as headline + Fix (all in full with `-v`);
  `result_line` prints `Result: exit N - ...` at the end of every run.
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
| Tests: targets, tokens, HTTP | `run_tests` (in a subshell; writes `$TEST_DIR/summary.*`), `test_targets`, `is_local_url`, `test_token` (env → `auth` → hidden prompt), `test_login`/`test_client_credentials`/`test_command_token` (set `TOKOUT`), `test_http` (token and header values via fd), `test_secrets` |
| Tests: stop and headers | `test_token_check`, `test_probe`, `test_stop`, `test_alive`; `test_header_hints`, `test_required_headers`, `test_header_values`, `test_header_cases`, `apply_required_headers`/`carry_required_headers` (jq `add_req_headers`, `strip_req_headers`, `pat_ops`, `hdr_var`) |
| Messages | `msg_block`, `die` (Why/Fix hints), `stage`, `rerun_cmd`/`retest_cmd`, `result_line`; tests: `test_msg`, `test_skip`, `test_messages` (from the skip codes) |
| Test profile | `profile_present`, `profile_load`, `profile_codefacts`, `profile_tokens`, `profile_plan_data`, `profile_take_plan_facts`, `profile_question`, `profile_apply_steps`, `profile_save_run`; discovery: `discover_run`, `disc_flatten`, `profile_flatten`, `disc_verify`, `disc_build`, `profile_sources`, `profile_review` (`PROFILE_ADD_JQ`), `review_run` |
| Tests: verdicts, plan-only | `test_save_verdicts`, `test_reuse_prepare` (reuse.json), `saved_bugs`; `test_print_plan`; outside calls: `SIDE_EP` |
| Tests: code access | `CODE_GUARD` (the hook), `project_root`, `code_guard_setup`; `claude_call` with `CC_CODE=true`; `test_code_facts`, `test_apply_facts`, `surprise` (JQ_TEST) |
| Tests: plan, run, review | `test_endpoints`, `test_batches`, `test_script_cases`, `test_plan_prepare`/`_ask`/`_validate`/`_steps`, `test_auto_setup`, `test_run_batch` (captures, 403→admin, rejected token→stop), `test_auto_cleanup`, `test_record` (redacts), `test_review_*`, `test_verdicts` |
| Tests: examples, report | `test_save_examples` (jq `put_example`, `clear_tool_examples`, `carry_hand_made`; `code_view` ignores them), `test_summary`, `test_report`; exit 8 at the end of `sync_run` |

The jq helpers are in `JQ_LIB` and `JQ_TEST` (single-quoted: no apostrophes in their comments).

## Rules when changing it

- Never print the Postman key or any part of a JWT. The key reaches curl through a file descriptor, not argv.
- Never delete anything in Postman. Stale requests are moved, not deleted; deletion happens only through Postman's
  own orphan removal when the user sets `postman.removeOrphans: true`.
- Test against a test workspace only; one config = one collection.
- Parallel Claude calls must only write files named after their own call or batch; merge in batch order.
- Tests: HTTP only to a localhost `baseUrl`; never write a token, password or JWT to a file (redact before
  `test_record`); changes only on IDs created in the same run; examples only into the spec copy, never the collection.
