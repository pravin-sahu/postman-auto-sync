# postman-sync

Automatically create and sync Postman collections from your API's OpenAPI spec using Claude Code + MCP.

## Quick Start

```bash
# 1. Copy postman-sync to your project's parent directory
cp -r postman-sync/ /path/to/your/projects/

# 2. In your API project, create config
cd your-api-project
../postman-sync/postman-sync.sh --init

# 3. Edit .postman-sync.json with your Postman workspace ID

# 4. Start your service and run sync
../postman-sync/postman-sync.sh
```

## Requirements

- **Claude Code** - Running in terminal
- **jq** - JSON processor (`sudo apt install jq` or `brew install jq`)
- **curl** - HTTP client (usually pre-installed)
- **Postman account** - Free tier works

## Files

| File | Purpose |
|------|---------|
| `postman-sync.sh` | Main CLI script |
| `GUIDE.md` | Detailed step-by-step setup guide |
| `CLAUDE.md` | Instructions for Claude Code |
| `.postman-sync.json.template` | Config template |

## Usage

```bash
# Basic sync
../postman-sync/postman-sync.sh

# Create config file
../postman-sync/postman-sync.sh --init

# Check MCP is configured
../postman-sync/postman-sync.sh --check-mcp

# Sync and run API tests
../postman-sync/postman-sync.sh --run

# View OpenAPI spec only
../postman-sync/postman-sync.sh --spec-only

# Use staging environment
../postman-sync/postman-sync.sh -e staging

# Verbose output
../postman-sync/postman-sync.sh -v

# Ignore the saved collectionId and create a new collection
../postman-sync/postman-sync.sh --recreate
```

## Which collection gets synced

The collection is tracked by its ID, not its name:

- **First sync** (`postman.collectionId` is `null`): if the workspace has exactly one collection named
  `collectionName`, that one is used; if it has none, the script creates an empty one. Either way its UID
  is saved to `postman.collectionId` in `.postman-sync.json`. **Commit that file** so your team syncs the same collection.
- **Later syncs** update exactly that collection, even if it was renamed in Postman.
- The sync **stops with an error** if the saved collection was deleted, is in a different workspace than
  `workspaceId`, or (on a first sync) several collections share the name. Use `--recreate` to start a new collection.
- Only one sync per project runs at a time (lock file `.postman-sync.json.lock`, removed automatically; add it to `.gitignore`).

## First Time Setup

1. Get a Postman API key from: https://web.postman.co/settings/me/api-keys
2. Run `postman-sync.sh` - it will prompt for the key and auto-configure MCP
3. Restart Claude Code
4. Run `postman-sync.sh` again

## Documentation

See [GUIDE.md](GUIDE.md) for detailed step-by-step instructions including:
- Adding OpenAPI to your project (Spring Boot, Node.js, etc.)
- Configuration options
- Troubleshooting

## How It Works

```
Your Service → OpenAPI Spec → postman-sync → Claude + MCP → Postman Collection
     ↓              ↓              ↓             ↓              ↓
  Running      /v3/api-docs    Fetches spec   Creates/updates  Ready to use!
```

## License

MIT
