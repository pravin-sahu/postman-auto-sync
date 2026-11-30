# CLAUDE.md - postman-sync

## Overview

CLI tool that syncs OpenAPI specs to Postman collections via Claude Code + MCP.

## Architecture

```
postman-sync.sh
       │
       ├─► Fetches OpenAPI spec from running service
       │
       └─► Passes to Claude → Uses Postman MCP → Creates collection
```

## When User Runs postman-sync

The script will pipe a prompt to Claude containing:
1. The OpenAPI specification (JSON)
2. Instructions to update one Postman collection
3. The collection's UID and the workspace ID

The script has already resolved (or created) the collection and saved its UID to
`postman.collectionId`. **Your job**: Use Postman MCP tools to:
- Update only the collection with the given UID (it may be empty on a first sync).
  Never create another collection and never look collections up by name.
- Import all endpoints from the spec
- Generate request bodies from schemas
- Add basic test scripts

## MCP Configuration

The script auto-configures `~/.claude.json` with:

```json
{
  "mcpServers": {
    "postman": {
      "command": "npx",
      "args": ["-y", "@postman/postman-mcp-server", "--full"],
      "env": {
        "POSTMAN_API_KEY": "PMAK-..."
      }
    }
  }
}
```

## Key MCP Tools

| Tool | Purpose |
|------|---------|
| `getCollection` | Get existing collection |
| `updateCollection` | Update collection content |
| `createCollectionFolder` | Create folder for endpoint groups |
| `createCollectionRequest` | Add request to collection |
| `runCollection` | Run tests (if --run flag used) |

## Config File (.postman-sync.json)

Each project has this config in its root:

```json
{
  "project": { "name": "myca-user-api" },
  "postman": {
    "workspaceId": "uuid-here",
    "collectionName": "My API",
    "collectionId": null
  },
  "openapi": { "endpoint": "/v3/api-docs" },
  "environments": {
    "local": {
      "baseUrl": "http://localhost:8001/users",
      "healthEndpoint": "/actuator/health"
    }
  }
}
```

## Expected Behavior

When processing an OpenAPI spec:

1. **Group by tags** - Create folders for each tag
2. **Create requests** - One request per operation
3. **Include schemas** - Request/response body examples
4. **Add tests** - Status code validation, response time checks
5. **Set baseUrl** - As collection variable

## Troubleshooting

### MCP not working
- User needs to restart Claude Code after first-time setup
- Check `~/.claude.json` has postman configured

### Large APIs (50+ endpoints)
- May take 3-5 minutes to process
- Script shows progress message
