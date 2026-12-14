#!/usr/bin/env bash
# postman-sync MCP guard: a Claude Code PreToolUse hook for the Postman MCP server.
# Allows only read tools, and only on the workspace, collection, spec and environments of this project's
# .postman-sync.json. Everything else is blocked (exit 2). Any error also blocks (fails closed).
set -euo pipefail
block() { printf 'postman-sync MCP guard: %s\n' "$1" >&2; exit 2; }
trap 'block "internal error; the call is blocked"' ERR
command -v jq >/dev/null 2>&1 || block "jq is not installed; the call is blocked"

input=$(cat)
tool=$(jq -r '.tool_name // empty' <<<"$input")
[[ "$tool" == mcp__* ]] || exit 0                     # not an MCP tool: not for this guard
name=${tool##*__}

READ_TOOLS=" getCollection getCollections getCollectionRequest getCollectionResponse getCollectionFolder getCollectionTags
 getSourceCollectionStatus getGeneratedCollectionSpecs getEnvironment getEnvironments getSpec getSpecFile getSpecFiles
 getSpecDefinition getSpecCollections getWorkspace "
[[ "$tool" == mcp__postman__* ]] || block "$tool is not a Postman tool; only the Postman MCP server is allowed here"
READ_TOOLS=" $(tr -s ' \n' '  ' <<<"$READ_TOOLS") "
[[ "$READ_TOOLS" == *" $name "* ]] || block "$name is not one of the allowed read tools (listing other workspaces, creating, changing, deleting and running are blocked)"

# The project's config: $POSTMAN_SYNC_CONFIG, else .postman-sync.json in the project folder or a parent
config=${POSTMAN_SYNC_CONFIG:-}
if [[ -z "$config" ]]; then
    dir=${CLAUDE_PROJECT_DIR:-$(jq -r '.cwd // empty' <<<"$input")}
    [[ -n "$dir" ]] || block "no project folder; set POSTMAN_SYNC_CONFIG"
    while :; do
        if [[ -f "$dir/.postman-sync.json" ]]; then config="$dir/.postman-sync.json"; break; fi
        [[ "$dir" == "/" || -z "$dir" ]] && block "no .postman-sync.json found from $(jq -r '.cwd // "?"' <<<"$input")"
        dir=$(dirname "$dir")
    done
fi
[[ -f "$config" ]] || block "config $config not found"

# Allowed IDs: the workspace, the spec, the collection and the environments (UIDs and their plain IDs)
allowed=$(jq -c '
    def both: if type == "string" and test("^[0-9]+-[0-9a-fA-F-]{36}$") then ., sub("^[0-9]+-"; "") else . end;
    [ .postman.workspaceId, .postman.specId, (.postman.collectionId | both),
      ((.environments // {})[] | objects | .postmanEnvironmentId | both) ] | map(select(type == "string" and length > 0) | ascii_downcase)' "$config")
[[ "$(jq 'length' <<<"$allowed")" -gt 0 ]] || block "the config has no Postman IDs yet (run postman-sync.sh first)"

# Every ID that scopes the call must be one of them; at least one must be given
jq -e --argjson ok "$allowed" '
    (.tool_input // {}) as $in
    | [ "workspace", "workspaceId", "collectionId", "collectionUid", "specId", "environmentId" ] as $scope
    | [ $scope[] as $k | $in[$k] | select(. != null) ] as $ids
    | ($ids | length) > 0 and all($ids[]; type == "string" and (ascii_downcase as $v | $ok | index([$v]) != null))' <<<"$input" >/dev/null \
    || block "$name: only the workspace, collection, spec and environments in $config are allowed"
exit 0
