# Postman Sync - Step-by-Step Guide

Automatically create and sync Postman collections from your API's OpenAPI spec.

---

## Before You Start - Check Prerequisites

### 1. Check if jq is installed

```bash
jq --version
# Expected: jq-1.6 or similar
# If not installed: sudo apt install jq (Ubuntu) or brew install jq (Mac)
```

### 2. Check if curl is installed

```bash
curl --version
# Expected: curl 7.x or 8.x
# Usually pre-installed
```

### 3. Check if Claude Code is running

```bash
# You should be running this inside Claude Code terminal
# If not, open Claude Code first
```

### 4. Check MCP is configured

```bash
../postman-sync/postman-sync.sh --check-mcp
# Expected: [OK] Postman MCP is configured
# If not configured, the script will prompt you for API key on first run
```

---

## Step 1: Add OpenAPI to Your Project (One-Time Setup)

### For Spring Boot MVC:

**1.1 Add dependency to pom.xml:**

```xml
<dependency>
    <groupId>org.springdoc</groupId>
    <artifactId>springdoc-openapi-starter-webmvc-ui</artifactId>
    <version>2.8.0</version>
</dependency>
```

**1.2 Add config to application.properties:**

```properties
springdoc.api-docs.path=/v3/api-docs
springdoc.swagger-ui.path=/swagger-ui.html
springdoc.swagger-ui.operationsSorter=method
```

**1.3 Rebuild project:**

```bash
mvn clean compile
# Expected: BUILD SUCCESS
```

### For Spring WebFlux (Reactive):

Use `springdoc-openapi-starter-webflux-ui` instead:

```xml
<dependency>
    <groupId>org.springdoc</groupId>
    <artifactId>springdoc-openapi-starter-webflux-ui</artifactId>
    <version>2.8.0</version>
</dependency>
```

### For Node.js / Express:

```bash
npm install swagger-jsdoc swagger-ui-express
```

---

## Step 2: Create Config File

**2.1 Initialize config:**

```bash
cd your-project
../postman-sync/postman-sync.sh --init
# Expected: [OK] Created: .postman-sync.json
```

**2.2 Get your Postman Workspace ID:**

1. Go to https://web.postman.co
2. Open your workspace
3. Copy ID from URL: `web.postman.co/workspace/THIS-IS-YOUR-ID/overview`

**2.3 Edit .postman-sync.json:**

```bash
nano .postman-sync.json
```

Example config:

```json
{
  "version": "1.0",
  "project": {
    "name": "my-api"
  },
  "postman": {
    "workspaceId": "your-workspace-id-here",
    "collectionName": "My API"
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
      "baseUrl": "https://staging.example.com",
      "healthEndpoint": "/actuator/health"
    },
    "production": {
      "baseUrl": "https://api.example.com",
      "blocked": true
    }
  }
}
```

**2.4 Verify config:**

```bash
cat .postman-sync.json | jq .
# Should show your workspace ID, not "YOUR-WORKSPACE-ID-HERE"
```

---

## Step 3: Start Your Service

**3.1 Start the service:**

```bash
mvn spring-boot:run -Dspring-boot.run.profiles=local
# Wait until you see: Started YourApplication (or similar)
```

**3.2 Verify service is running (in new terminal):**

```bash
curl -s http://localhost:8080/actuator/health | jq .
# Expected: {"status":"UP"}
```

**3.3 Verify OpenAPI endpoint:**

```bash
curl -s http://localhost:8080/v3/api-docs | jq '.paths | keys'
# Expected: List of API endpoints
```

---

## Step 4: Run Postman Sync

**4.1 Run sync (from project directory):**

```bash
cd your-project
../postman-sync/postman-sync.sh
```

**Expected output:**

```
[OK] Postman MCP already configured
  Postman Sync v2.0.0
[INFO] Environment: local
==> Checking service
[OK] Service is healthy
==> Fetching OpenAPI spec
[OK] Fetched OpenAPI spec: 25 endpoints
==> Syncing to Postman
[INFO] Using Claude CLI...
[INFO] Processing 25 endpoints via MCP - this may take several minutes...
[OK] Sync complete!
[OK] Done!
[INFO] Collection: https://web.postman.co/workspace/...
```

**4.2 Check Postman:**

1. Go to https://web.postman.co
2. Open your workspace
3. You should see the new collection

---

## CLI Options

| Option | Description |
|--------|-------------|
| `--init` | Create template config file |
| `--check-mcp` | Verify MCP is configured |
| `--run` | Sync AND run API tests |
| `--spec-only` | Just output OpenAPI spec |
| `-e staging` | Use staging environment |
| `-v` | Verbose output |
| `-n` | Dry run (show what would happen) |
| `-h` | Show help |

---

## Troubleshooting

### Script shows no progress

The sync takes time for large APIs. For 50+ endpoints, expect 3-5 minutes.

### "Service not running"

Check the health endpoint:

```bash
curl http://localhost:PORT/CONTEXT/actuator/health
```

### "Failed to fetch OpenAPI spec"

1. Is springdoc dependency in pom.xml?
2. Did you rebuild? `mvn clean compile`
3. Test endpoint: `curl http://localhost:PORT/CONTEXT/v3/api-docs`

### "Postman MCP not configured"

First run - enter your API key when prompted, then restart Claude Code.

Get your API key from: https://web.postman.co/settings/me/api-keys

### "Config not found"

Run from project root where `.postman-sync.json` exists:

```bash
../postman-sync/postman-sync.sh --init
```

---

## First Time Setup (New Developer)

```bash
# 1. Start your service
cd your-project
mvn spring-boot:run -Dspring-boot.run.profiles=local

# 2. In another terminal, run postman-sync (first time)
../postman-sync/postman-sync.sh

# Script will:
# - Detect missing MCP config
# - Prompt for API key
# - Configure ~/.claude.json
# - Tell you to restart Claude Code

# 3. Restart Claude Code (exit and reopen)

# 4. Run postman-sync again
../postman-sync/postman-sync.sh
# Now it works! Collection created.
```

---

## Examples

```bash
# Basic sync
../postman-sync/postman-sync.sh

# Sync and run tests
../postman-sync/postman-sync.sh --run

# Check if MCP is configured
../postman-sync/postman-sync.sh --check-mcp

# Just view the OpenAPI spec
../postman-sync/postman-sync.sh --spec-only

# Use verbose mode for debugging
../postman-sync/postman-sync.sh -v

# Use staging environment
../postman-sync/postman-sync.sh -e staging
```
