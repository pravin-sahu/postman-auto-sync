#!/usr/bin/env bash
#
# postman-sync - Automated Postman collection sync via OpenAPI
#
# Fetches OpenAPI spec from running service, syncs to Postman via Claude MCP.
#
# Usage: postman-sync [options]
#
# Options:
#   -e, --env <name>       Environment to use (default: local)
#   -c, --config <path>    Config file path (default: .postman-sync.json)
#   -r, --run              Run real API tests after sync
#   --spec-only            Only fetch and display OpenAPI spec
#   -v, --verbose          Verbose output
#   -q, --quiet            Quiet mode (errors only)
#   -n, --dry-run          Show what would be done
#   --recreate             Ignore postman.collectionId and create a new collection
#   --init                 Create template config file
#   --check-mcp            Verify MCP configuration
#   -h, --help             Show help
#
# Dependencies: bash, jq, curl
# Requires: Service must be running (exposes OpenAPI endpoint)
#
# First-run: If Postman MCP is not configured, the script will prompt
# for your API key and auto-configure ~/.claude.json
#
# Collection identity: the collection is tracked by postman.collectionId
# (its full UID, e.g. 12345678-1a2b3c4d-...). On the first sync the script
# creates the collection itself and saves the UID into the config file;
# every later sync updates exactly that collection, whatever its name.
#
set -euo pipefail

VERSION="2.1.0"

# Colors
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
CYAN='\033[0;36m'
BOLD='\033[1m'
NC='\033[0m'

# Defaults
CONFIG_FILE=".postman-sync.json"
ENVIRONMENT="local"
RUN_TESTS=false
VERBOSE=false
QUIET=false
DRY_RUN=false
SPEC_ONLY=false
INIT_MODE=false
CHECK_MCP=false
RECREATE=false
CLAUDE_CONFIG="$HOME/.claude.json"
POSTMAN_API="https://api.getpostman.com"

# Global state
PROJECT_NAME=""
WORKSPACE_ID=""
COLLECTION_NAME=""
COLLECTION_ID=""      # from config (may be empty)
COLLECTION_UID=""     # the collection this run syncs into, once resolved
POSTMAN_KEY=""
API_STATUS=""
API_BODY=""
LOCK_DIR=""
BASE_URL=""
OPENAPI_ENDPOINT=""
OPENAPI_SPEC=""

# Logging (|| true ensures functions return 0 with set -e)
log_info() { [[ "$QUIET" == "false" ]] && echo -e "${BLUE}[INFO]${NC} $1" || true; }
log_success() { [[ "$QUIET" == "false" ]] && echo -e "${GREEN}[OK]${NC} $1" || true; }
log_warn() { echo -e "${YELLOW}[WARN]${NC} $1" >&2; }
log_error() { echo -e "${RED}[ERROR]${NC} $1" >&2; }
log_verbose() { [[ "$VERBOSE" == "true" ]] && echo -e "${CYAN}[DEBUG]${NC} $1" || true; }
log_step() { [[ "$QUIET" == "false" ]] && echo -e "\n${GREEN}==>${NC} ${BOLD}$1${NC}" || true; }

# Parse arguments
parse_args() {
    while [[ $# -gt 0 ]]; do
        case $1 in
            -e|--env) ENVIRONMENT="$2"; shift 2 ;;
            -c|--config) CONFIG_FILE="$2"; shift 2 ;;
            -r|--run) RUN_TESTS=true; shift ;;
            --spec-only) SPEC_ONLY=true; shift ;;
            -v|--verbose) VERBOSE=true; shift ;;
            -q|--quiet) QUIET=true; shift ;;
            -n|--dry-run) DRY_RUN=true; shift ;;
            --init) INIT_MODE=true; shift ;;
            --check-mcp) CHECK_MCP=true; shift ;;
            --recreate) RECREATE=true; shift ;;
            -h|--help) show_help; exit 0 ;;
            *) log_error "Unknown option: $1"; show_help; exit 1 ;;
        esac
    done
}

show_help() {
    cat << 'EOF'
postman-sync v2.1 - Automated Postman Collection Sync via OpenAPI

Usage: postman-sync [options]

Options:
  -e, --env <name>       Environment to use (default: local)
  -c, --config <path>    Config file path (default: .postman-sync.json)
  -r, --run              Run real API tests after sync
  --spec-only            Only fetch and display OpenAPI spec
  -v, --verbose          Verbose output
  -q, --quiet            Quiet mode (errors only)
  -n, --dry-run          Show what would be done
  --recreate             Ignore postman.collectionId and create a new collection
  --init                 Create template config file
  --check-mcp            Verify MCP configuration
  -h, --help             Show help

Collection identity:
  The first sync creates the collection and saves its UID to
  postman.collectionId in the config. Commit that file: later syncs update
  exactly that collection, even if it is renamed in Postman.

Prerequisites:
  - Service must be running (to fetch OpenAPI spec)
  - Add springdoc-openapi to your project (Spring Boot)
  - Or swagger-jsdoc (Node.js), etc.

Examples:
  postman-sync              # Fetch OpenAPI & sync to Postman
  postman-sync --run        # Sync and run real API tests
  postman-sync -e staging   # Use staging environment
  postman-sync --spec-only  # Just output OpenAPI spec
  postman-sync --init       # Create .postman-sync.json template
EOF
}

# Initialize config template
init_config() {
    if [[ -f "$CONFIG_FILE" ]]; then
        log_error "Config already exists: $CONFIG_FILE"
        exit 1
    fi

    local project_name
    project_name=$(basename "$(pwd)")

    cat > "$CONFIG_FILE" << EOF
{
  "version": "1.0",
  "project": {
    "name": "$project_name"
  },
  "postman": {
    "workspaceId": "YOUR-WORKSPACE-ID-HERE",
    "collectionName": "$project_name API",
    "collectionId": null
  },
  "openapi": {
    "endpoint": "/v3/api-docs"
  },
  "environments": {
    "local": {
      "baseUrl": "http://localhost:8080",
      "healthEndpoint": "/actuator/health"
    },
    "staging": {
      "baseUrl": "https://staging.example.com"
    },
    "production": {
      "baseUrl": "https://api.example.com",
      "blocked": true
    }
  }
}
EOF

    log_success "Created: $CONFIG_FILE"
    log_info "Next steps:"
    log_info "  1. Add springdoc-openapi to your project"
    log_info "  2. Get workspace ID from: https://web.postman.co"
    log_info "  3. Update workspaceId in $CONFIG_FILE"
    log_info "  4. Start your service"
    log_info "  5. Run: postman-sync"
}

# Setup MCP configuration automatically
setup_mcp() {
    log_verbose "Checking MCP configuration..."

    # Check if file exists and has postman MCP
    if [[ -f "$CLAUDE_CONFIG" ]] && jq -e '.mcpServers.postman' "$CLAUDE_CONFIG" &>/dev/null; then
        log_success "Postman MCP already configured"
        return 0
    fi

    log_warn "Postman MCP not configured"

    # Try to get API key from environment
    local api_key="${POSTMAN_API_KEY:-}"

    if [[ -z "$api_key" ]]; then
        log_info ""
        log_info "To use postman-sync, you need a Postman API key."
        log_info "Get one from: ${CYAN}https://web.postman.co/settings/me/api-keys${NC}"
        log_info ""
        log_info "Tip: Set POSTMAN_API_KEY in your ~/.bashrc or ~/.zshrc to avoid this prompt."
        log_info ""
        read -p "Enter your Postman API key (PMAK-...): " api_key
    fi

    if [[ -z "$api_key" ]]; then
        log_error "API key is required"
        exit 1
    fi

    if [[ ! "$api_key" =~ ^PMAK- ]]; then
        log_error "Invalid API key format. Must start with PMAK-"
        log_info "Get your key from: https://web.postman.co/settings/me/api-keys"
        exit 1
    fi

    # Create or update ~/.claude.json
    if [[ -f "$CLAUDE_CONFIG" ]]; then
        # Merge into existing config
        log_verbose "Updating existing config: $CLAUDE_CONFIG"
        local tmp
        tmp=$(mktemp)
        jq --arg key "$api_key" '.mcpServers.postman = {
            "command": "npx",
            "args": ["-y", "@postman/postman-mcp-server", "--full"],
            "env": {"POSTMAN_API_KEY": $key}
        }' "$CLAUDE_CONFIG" > "$tmp" && mv "$tmp" "$CLAUDE_CONFIG"
    else
        # Create new config
        log_verbose "Creating new config: $CLAUDE_CONFIG"
        cat > "$CLAUDE_CONFIG" << EOF
{
  "mcpServers": {
    "postman": {
      "command": "npx",
      "args": ["-y", "@postman/postman-mcp-server", "--full"],
      "env": {
        "POSTMAN_API_KEY": "$api_key"
      }
    }
  }
}
EOF
    fi

    log_success "MCP configured in $CLAUDE_CONFIG"
    echo ""
    echo -e "${YELLOW}${BOLD}IMPORTANT:${NC} ${YELLOW}Restart Claude Code for MCP to take effect!${NC}"
    echo -e "${YELLOW}Then run postman-sync again.${NC}"
    echo ""
    exit 0
}

# Check MCP only mode
check_mcp_only() {
    log_info "Checking MCP configuration..."

    if [[ ! -f "$CLAUDE_CONFIG" ]]; then
        log_error "Claude config not found: $CLAUDE_CONFIG"
        log_info "Run postman-sync to auto-configure MCP"
        exit 1
    fi

    if ! jq -e '.mcpServers.postman' "$CLAUDE_CONFIG" &>/dev/null; then
        log_error "Postman MCP not configured"
        log_info "Run postman-sync to auto-configure MCP"
        exit 1
    fi

    log_success "Postman MCP is configured in $CLAUDE_CONFIG"

    # Show configuration details
    local mcp_command
    mcp_command=$(jq -r '.mcpServers.postman.command // "unknown"' "$CLAUDE_CONFIG")
    local mcp_args
    mcp_args=$(jq -r '.mcpServers.postman.args | join(" ")' "$CLAUDE_CONFIG" 2>/dev/null || echo "unknown")

    log_info "Command: $mcp_command $mcp_args"
    log_info ""
    log_info "If MCP is not working, restart Claude Code."
}

# Check prerequisites
check_prerequisites() {
    log_verbose "Checking prerequisites..."

    for cmd in jq curl; do
        if ! command -v "$cmd" &> /dev/null; then
            log_error "$cmd is required but not installed"
            exit 1
        fi
    done

    if [[ ! -f "$CONFIG_FILE" ]]; then
        log_error "Config not found: $CONFIG_FILE"
        log_info "Run: postman-sync --init"
        exit 1
    fi

    log_verbose "Prerequisites OK"
}

# Read config
read_config() {
    log_verbose "Reading config: $CONFIG_FILE"

    PROJECT_NAME=$(jq -r '.project.name // "Unknown"' "$CONFIG_FILE")
    WORKSPACE_ID=$(jq -r '.postman.workspaceId' "$CONFIG_FILE")
    COLLECTION_NAME=$(jq -r '.postman.collectionName' "$CONFIG_FILE")
    COLLECTION_ID=$(jq -r '.postman.collectionId // empty' "$CONFIG_FILE")
    OPENAPI_ENDPOINT=$(jq -r '.openapi.endpoint // "/v3/api-docs"' "$CONFIG_FILE")

    # collectionId must be the full UID: <owner id>-<collection uuid>
    if [[ -n "$COLLECTION_ID" ]] && [[ ! "$COLLECTION_ID" =~ ^[0-9]+-[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$ ]]; then
        log_error "postman.collectionId is not a collection UID: $COLLECTION_ID"
        log_info "Expected the full UID, e.g. 12345678-1a2b3c4d-1111-2222-3333-444455556666 (set it to null to create a new collection)"
        exit 1
    fi

    if [[ "$WORKSPACE_ID" == "YOUR-WORKSPACE-ID-HERE" ]] || [[ -z "$WORKSPACE_ID" ]]; then
        log_error "Workspace ID not configured"
        log_info "Get it from: https://web.postman.co/workspace/YOUR-WORKSPACE/overview"
        exit 1
    fi

    # Environment config
    BASE_URL=$(jq -r ".environments.${ENVIRONMENT}.baseUrl // empty" "$CONFIG_FILE")
    local blocked
    blocked=$(jq -r ".environments.${ENVIRONMENT}.blocked // false" "$CONFIG_FILE")

    if [[ -z "$BASE_URL" ]]; then
        log_error "Environment '$ENVIRONMENT' not found"
        log_info "Available: $(jq -r '.environments | keys | join(", ")' "$CONFIG_FILE")"
        exit 1
    fi

    if [[ "$blocked" == "true" ]]; then
        log_error "Environment '$ENVIRONMENT' is blocked"
        exit 1
    fi

    log_verbose "Project: $PROJECT_NAME"
    log_verbose "Workspace: $WORKSPACE_ID"
    log_verbose "Collection ID: ${COLLECTION_ID:-<none yet>}"
    log_verbose "Base URL: $BASE_URL"
    log_verbose "OpenAPI endpoint: $OPENAPI_ENDPOINT"
}

# Check if service is running
check_service_health() {
    local health_endpoint
    health_endpoint=$(jq -r ".environments.${ENVIRONMENT}.healthEndpoint // \"/actuator/health\"" "$CONFIG_FILE")

    local url="${BASE_URL}${health_endpoint}"
    log_verbose "Checking service health: $url"

    local status
    status=$(curl -s -o /dev/null -w "%{http_code}" "$url" 2>/dev/null || echo "000")

    if [[ "$status" == "200" ]] || [[ "$status" == "204" ]]; then
        return 0
    else
        return 1
    fi
}

# Fetch OpenAPI spec
fetch_openapi_spec() {
    log_step "Fetching OpenAPI spec"

    local openapi_url="${BASE_URL}${OPENAPI_ENDPOINT}"
    log_verbose "URL: $openapi_url"

    if [[ "$DRY_RUN" == "true" ]]; then
        log_info "[DRY-RUN] Would fetch: $openapi_url"
        OPENAPI_SPEC='{"openapi":"3.0.0","paths":{}}'
        return
    fi

    # Fetch the spec
    OPENAPI_SPEC=$(curl -s "$openapi_url" 2>/dev/null)

    # Validate it's JSON
    if ! echo "$OPENAPI_SPEC" | jq . &>/dev/null; then
        log_error "Failed to fetch OpenAPI spec from $openapi_url"
        log_info "Make sure:"
        log_info "  1. Service is running at $BASE_URL"
        log_info "  2. OpenAPI is configured (springdoc-openapi for Spring Boot)"
        log_info "  3. Endpoint is correct: $OPENAPI_ENDPOINT"
        exit 1
    fi

    # Count endpoints
    local endpoint_count
    endpoint_count=$(echo "$OPENAPI_SPEC" | jq '[.paths | to_entries[] | .value | keys[]] | length')

    log_success "Fetched OpenAPI spec: $endpoint_count endpoints"

    if [[ "$VERBOSE" == "true" ]]; then
        echo ""
        echo "Endpoints:"
        echo "$OPENAPI_SPEC" | jq -r '.paths | to_entries[] | .key as $path | .value | to_entries[] | "  \(.key | ascii_upcase) \($path)"'
    fi

    # Save to temp file
    echo "$OPENAPI_SPEC" > /tmp/postman-sync-openapi.json
    log_verbose "OpenAPI spec saved to: /tmp/postman-sync-openapi.json"
}

# Postman API key for the script's own calls: $POSTMAN_API_KEY, else the MCP config
load_api_key() {
    POSTMAN_KEY="${POSTMAN_API_KEY:-}"
    if [[ -z "$POSTMAN_KEY" ]] && [[ -f "$CLAUDE_CONFIG" ]]; then
        POSTMAN_KEY=$(jq -r '.mcpServers.postman.env.POSTMAN_API_KEY // empty' "$CLAUDE_CONFIG")
    fi
    if [[ -z "$POSTMAN_KEY" ]]; then
        log_error "No Postman API key found (set POSTMAN_API_KEY, or mcpServers.postman.env.POSTMAN_API_KEY in $CLAUDE_CONFIG)"
        exit 1
    fi
}

# Call the Postman API: postman_api <METHOD> <PATH> [JSON_BODY]
# Sets API_STATUS (HTTP code, 000 on network error) and API_BODY.
# The key is passed as a header file, so it never appears in the process list.
postman_api() {
    local method=$1 path=$2 data=${3:-}
    local out
    out=$(mktemp)
    if [[ -n "$data" ]]; then
        API_STATUS=$(printf '%s' "$data" | curl -sS -o "$out" -w '%{http_code}' --max-time 30 -X "$method" \
            -H @<(printf 'X-Api-Key: %s\n' "$POSTMAN_KEY") -H 'Content-Type: application/json' \
            --data-binary @- "${POSTMAN_API}${path}" 2>/dev/null) || API_STATUS="000"
    else
        API_STATUS=$(curl -sS -o "$out" -w '%{http_code}' --max-time 30 -X "$method" \
            -H @<(printf 'X-Api-Key: %s\n' "$POSTMAN_KEY") \
            "${POSTMAN_API}${path}" 2>/dev/null) || API_STATUS="000"
    fi
    API_BODY=$(cat "$out")
    rm -f "$out"
    log_verbose "Postman API $method $path -> HTTP $API_STATUS"
}

# Stop on Postman API errors that no step can recover from
api_fail() {
    local what=$1
    case "$API_STATUS" in
        401) log_error "$what: Postman rejected the API key (HTTP 401). Check POSTMAN_API_KEY / the key in $CLAUDE_CONFIG" ;;
        000) log_error "$what: could not reach the Postman API" ;;
        *)   log_error "$what: Postman API returned HTTP $API_STATUS" ;;
    esac
    exit 1
}

# One sync at a time per project (two first runs would otherwise both create a collection)
acquire_lock() {
    LOCK_DIR="${CONFIG_FILE}.lock"
    if ! mkdir "$LOCK_DIR" 2>/dev/null; then
        local pid
        pid=$(cat "$LOCK_DIR/pid" 2>/dev/null || true)
        if [[ -n "$pid" ]] && kill -0 "$pid" 2>/dev/null; then
            log_error "Another postman-sync is already running for $CONFIG_FILE (pid $pid)"
            exit 1
        fi
        log_warn "Removing stale lock $LOCK_DIR"
        rm -rf "$LOCK_DIR"
        mkdir "$LOCK_DIR"
    fi
    echo $$ > "$LOCK_DIR/pid"
    trap 'rm -rf "$LOCK_DIR"' EXIT
}

# Write the collection UID into the config file (keeps the file's permissions)
save_collection_id() {
    if [[ "$DRY_RUN" == "true" ]]; then
        log_info "[DRY-RUN] Would save postman.collectionId = $COLLECTION_UID to $CONFIG_FILE"
        return
    fi
    local tmp
    tmp=$(mktemp)
    jq --arg id "$COLLECTION_UID" '.postman.collectionId = $id' "$CONFIG_FILE" > "$tmp"
    cat "$tmp" > "$CONFIG_FILE"
    rm -f "$tmp"
    log_success "Saved postman.collectionId to $CONFIG_FILE (commit it so the whole team syncs this collection)"
}

# Decide which collection this run syncs into. Sets COLLECTION_UID.
#   collectionId set   -> that collection; must exist and be in the configured workspace
#   collectionId empty -> one existing collection with the configured name is adopted;
#                         none -> the script creates an empty one; several -> error
resolve_collection() {
    log_step "Resolving Postman collection"
    load_api_key

    if [[ "$RECREATE" == "true" ]] && [[ -n "$COLLECTION_ID" ]]; then
        log_warn "--recreate: not using collectionId $COLLECTION_ID from $CONFIG_FILE (that collection is left as it is)"
        COLLECTION_ID=""
    fi

    if [[ -n "$COLLECTION_ID" ]]; then
        postman_api GET "/collections/$COLLECTION_ID"
        if [[ "$API_STATUS" == "404" ]]; then
            log_error "Collection $COLLECTION_ID (postman.collectionId in $CONFIG_FILE) was not found: deleted, or not shared with this API key"
            log_info "To create a new collection and save its ID, run again with --recreate"
            exit 1
        fi
        [[ "$API_STATUS" == "200" ]] || api_fail "Reading collection $COLLECTION_ID"
        local name
        name=$(echo "$API_BODY" | jq -r '.collection.info.name')

        postman_api GET "/workspaces?elementType=collection&elementId=$COLLECTION_ID"
        [[ "$API_STATUS" == "200" ]] || api_fail "Looking up the workspace of collection $COLLECTION_ID"
        local found_in
        found_in=$(echo "$API_BODY" | jq -r '[.workspaces[]?.id] | join(" ")')
        if [[ " $found_in " != *" $WORKSPACE_ID "* ]]; then
            log_error "Collection $COLLECTION_ID (\"$name\") is not in workspace $WORKSPACE_ID (it is in: ${found_in:-no workspace you can see})"
            log_info "Fix postman.workspaceId or postman.collectionId in $CONFIG_FILE"
            exit 1
        fi

        COLLECTION_UID="$COLLECTION_ID"
        log_success "Using collection \"$name\" ($COLLECTION_UID)"
        if [[ "$name" != "$COLLECTION_NAME" ]]; then
            log_info "Its name in Postman differs from collectionName \"$COLLECTION_NAME\"; the collection is matched by ID, so that's fine"
        fi
        return
    fi

    # No collection ID yet: first sync for this project (or a config from before collectionId was used)
    postman_api GET "/collections?workspace=$WORKSPACE_ID"
    [[ "$API_STATUS" == "200" ]] || api_fail "Listing collections in workspace $WORKSPACE_ID"
    local matches count
    matches=$(echo "$API_BODY" | jq -r --arg n "$COLLECTION_NAME" '[.collections[]? | select(.name == $n) | .uid] | join(" ")')
    count=$(wc -w <<< "$matches")

    if (( count > 1 )) && [[ "$RECREATE" != "true" ]]; then
        log_error "$count collections in workspace $WORKSPACE_ID are named \"$COLLECTION_NAME\": $matches"
        log_info "Set postman.collectionId in $CONFIG_FILE to the one to sync, or use --recreate for a new one"
        exit 1
    fi

    if (( count == 1 )) && [[ "$RECREATE" != "true" ]]; then
        COLLECTION_UID="$matches"
        log_success "Found existing collection \"$COLLECTION_NAME\" ($COLLECTION_UID)"
        save_collection_id
        return
    fi

    if [[ "$DRY_RUN" == "true" ]]; then
        log_info "[DRY-RUN] Would create collection \"$COLLECTION_NAME\" in workspace $WORKSPACE_ID and save its ID"
        COLLECTION_UID="<new collection>"
        return
    fi

    local body
    body=$(jq -n --arg n "$COLLECTION_NAME" \
        '{collection: {info: {name: $n, schema: "https://schema.getpostman.com/json/collection/v2.1.0/collection.json"}, item: []}}')
    postman_api POST "/collections?workspace=$WORKSPACE_ID" "$body"
    [[ "$API_STATUS" == "200" ]] || api_fail "Creating collection \"$COLLECTION_NAME\""
    COLLECTION_UID=$(echo "$API_BODY" | jq -r '.collection.uid')
    log_success "Created empty collection \"$COLLECTION_NAME\" ($COLLECTION_UID)"
    save_collection_id
}

# Generate Claude prompt
generate_prompt() {
    local run_instruction=""
    if [[ "$RUN_TESTS" == "true" ]]; then
        run_instruction="
6. After creating the collection, run it using the runCollection MCP tool
7. Report test results: passed/failed counts, any failures with details"
    fi

    cat << EOF
Using Postman MCP tools, process this OpenAPI specification:

**Target collection (already exists, use only this one):**
- Collection UID: $COLLECTION_UID (collection ID without the owner prefix: ${COLLECTION_UID#*-})
- Workspace: $WORKSPACE_ID
- Read it with getCollection using this UID and update it in place.
- Do NOT create a new collection and do NOT look collections up by name.
- It may be empty (first sync): then build its whole content inside it.

**Task:**
1. Update collection $COLLECTION_UID so it matches the OpenAPI spec below
2. Set collection variable {{baseUrl}} = "$BASE_URL"
3. Import all endpoints from the OpenAPI spec
4. Generate request bodies from schemas
5. Add test scripts for each endpoint (status code check, response time < 2000ms)
$run_instruction

**OpenAPI Spec:**
$(cat /tmp/postman-sync-openapi.json)

When done, report what you changed in collection $COLLECTION_UID.
EOF
}

# Sync to Postman
sync_to_postman() {
    local endpoint_count="${1:-0}"

    if [[ "$SPEC_ONLY" == "true" ]]; then
        log_info "Spec-only mode"
        echo ""
        cat /tmp/postman-sync-openapi.json | jq .
        return
    fi

    log_step "Syncing to Postman"

    if [[ "$DRY_RUN" == "true" ]]; then
        log_info "[DRY-RUN] Would sync to Postman"
        log_verbose "Prompt preview:"
        generate_prompt | head -25
        echo "..."
        return
    fi

    # Try Claude CLI first
    if command -v claude &> /dev/null; then
        log_info "Using Claude CLI..."
        log_info "Processing $endpoint_count endpoints via MCP - this may take several minutes..."
        log_info "(Large APIs with 50+ endpoints can take 3-5 minutes)"
        generate_prompt | claude
        log_success "Sync complete!"
    else
        # Fallback: output instructions
        log_warn "Claude CLI not found"
        log_info ""
        log_info "To complete sync, copy this prompt to Claude Code:"
        echo ""
        echo "============================================================"
        generate_prompt
        echo "============================================================"
    fi
}

# Main
main() {
    parse_args "$@"

    if [[ "$INIT_MODE" == "true" ]]; then
        init_config
        exit 0
    fi

    if [[ "$CHECK_MCP" == "true" ]]; then
        check_mcp_only
        exit 0
    fi

    # Setup MCP if not configured (first-run experience)
    setup_mcp

    # Banner
    if [[ "$QUIET" == "false" ]]; then
        echo -e "${GREEN}"
        echo "  ____           _                          ____                   "
        echo " |  _ \\ ___  ___| |_ _ __ ___   __ _ _ __  / ___| _   _ _ __   ___ "
        echo " | |_) / _ \\/ __| __| '_ \` _ \\ / _\` | '_ \\ \\___ \\| | | | '_ \\ / __|"
        echo " |  __/ (_) \\__ \\ |_| | | | | | (_| | | | | ___) | |_| | | | | (__ "
        echo " |_|   \\___/|___/\\__|_| |_| |_|\\__,_|_| |_||____/ \\__, |_| |_|\\___|"
        echo "                                                  |___/   v$VERSION"
        echo -e "${NC}"
    fi

    log_info "Environment: $ENVIRONMENT"
    log_verbose "Config: $CONFIG_FILE"

    check_prerequisites
    read_config

    # Check if service is running
    log_step "Checking service"
    if ! check_service_health; then
        log_error "Service not running at $BASE_URL"
        log_info ""
        log_info "Start your service first:"
        log_info "  mvn spring-boot:run -Dspring-boot.run.profiles=local"
        log_info ""
        log_info "Then run postman-sync again."
        exit 1
    fi
    log_success "Service is healthy"

    # Fetch OpenAPI spec
    fetch_openapi_spec

    # Count endpoints for progress message
    local endpoint_count
    endpoint_count=$(echo "$OPENAPI_SPEC" | jq '[.paths | to_entries[] | .value | keys[]] | length')

    # Decide which collection to sync into (needs the Postman API, so not in --spec-only)
    if [[ "$SPEC_ONLY" != "true" ]]; then
        [[ "$DRY_RUN" == "true" ]] || acquire_lock
        resolve_collection
    fi

    # Sync to Postman
    sync_to_postman "$endpoint_count"

    echo ""
    log_success "Done!"

    if [[ "$SPEC_ONLY" != "true" ]] && [[ "$DRY_RUN" != "true" ]]; then
        log_info "Collection: https://go.postman.co/collection/$COLLECTION_UID"
    fi
}

main "$@"
