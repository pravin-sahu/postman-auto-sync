#!/usr/bin/env bash
# Starts Claude Code in the current project with the read-only Postman MCP helper of postman-sync:
# only the Postman MCP server (.mcp.json), only its read tools (settings.json), and the guard hook (guard.sh)
# that limits every call to this project's workspace, collection, spec and environments.
# Usage: cd your-project && /path/to/postman-sync/mcp/start.sh [claude options]
set -euo pipefail
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
[[ -n "${POSTMAN_API_KEY:-}" ]] || { echo "POSTMAN_API_KEY is not set" >&2; exit 3; }
[[ -f .postman-sync.json ]] || echo "Note: no .postman-sync.json here; the guard looks in parent folders" >&2
export POSTMAN_SYNC_MCP_DIR=$here
exec claude --mcp-config "$here/.mcp.json" --strict-mcp-config --settings "$here/settings.json" "$@"
