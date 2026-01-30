# Implementation Notes

Observations and guidance from Issue #1 implementation for future Claude sessions working on this project.

## Context

Issue #1 (compute environment) established the foundation for the inverted agent architecture. These notes capture patterns, decisions, and warnings for Phase 1-3 implementation.

## Architecture Decisions Made

### Proxy Sidecar Pattern Selected

DECISION: All agent egress routes through a dedicated proxy container
RATIONALE: Centralized logging, IP-based filtering, single point of enforcement
ALTERNATIVE REJECTED: iptables-only filtering (harder to audit, no application-level logging)

WHEN implementing Phase 2 gateway components:
  MUST: Route external API calls through the proxy container
  MUST: Add destination IPs to `docker/proxy-config/allowed-ips.conf`
  MUST NOT: Bypass proxy with direct network calls

### Python-Based Health Checks

DECISION: Health check uses Python stdlib only (no curl dependency)
RATIONALE: Reduces image size, avoids shell injection risks, matches agent runtime
ALTERNATIVE REJECTED: curl-based health checks (adds 15MB+ to image)

WHEN adding new health checks:
  MUST: Add check method to `docker/health-check.py`
  MUST: Return boolean from check method
  MUST: Log failures with structured JSON

### Non-Root Container Execution

DECISION: Containers run as UID 1000 (non-root)
RATIONALE: Security best practice, prevents privilege escalation
TRADE-OFF: Volume permissions require matching UID on host

WHEN volume permission issues occur:
  THEN check host UID: `id -u`
  IF host UID != 1000: Change VOLUME owner or modify Dockerfile USER

## Patterns Established

### Structured JSON Logging

FORMAT:
```json
{
  "timestamp": "ISO8601 UTC",
  "level": "INFO|WARN|ERROR",
  "component": "agent|proxy",
  "message": "description",
  "context": {"key": "value"}
}
```

WHEN adding new log statements:
  MUST: Use `log_json()` helper function
  MUST: Include component identifier
  MUST NOT: Log credential values (mask with `***`)

### Environment Variable Validation

PATTERN: Fail fast on missing required credentials

WHEN adding new environment variables:
  IF variable is required for operation:
    THEN add to `.env.template` with placeholder
    THEN add validation in startup code
  ELSE:
    THEN provide sensible default with `${VAR:-default}`

### IP Whitelist Management

PATTERN: IP ranges in configuration file, not hardcoded

WHEN external service IP ranges change:
  THEN lookup new ranges from service documentation
  THEN update `docker/proxy-config/allowed-ips.conf`
  THEN restart proxy container: `docker compose restart proxy`
  THEN verify health check passes

SOURCES for IP ranges:
- GitHub: `curl -s https://api.github.com/meta | jq '.api, .web, .hooks'`
- AWS S3: `curl -s https://ip-ranges.amazonaws.com/ip-ranges.json | jq '.prefixes[] | select(.service=="S3")'`

## Warnings and Gotchas

### Docker Compose Start Order

WARNING: Agent container depends on proxy health check passing

WHEN proxy fails to start:
  THEN agent container will not start
  THEN check proxy logs: `docker compose logs proxy`
  COMMON CAUSES:
    - Invalid IP in allowed-ips.conf (syntax error)
    - Port 3128 conflict with existing proxy
    - Missing proxy-config volume mount

### Base Image Group Conflicts

WARNING: python:3.11-slim base image already has a 'proxy' group (GID 13)

WHEN building Docker images with custom user/group names:
  THEN use `groupadd -f` flag to handle pre-existing groups gracefully
  THEN add `2>/dev/null || true` to useradd for idempotent builds

RATIONALE: Minimal base images often include system groups like 'proxy' for apt proxy configuration. The `-f` flag allows groupadd to succeed even if the group exists.

### iptables Rules Not Persistent

WARNING: iptables DOCKER-USER rules reset on VPS reboot

WHEN deploying to production:
  MUST: Install iptables-persistent: `apt-get install iptables-persistent`
  MUST: Save rules: `netfilter-persistent save`
  MUST: Verify on reboot: `iptables -L DOCKER-USER`

### GitHub API Rate Limits

WARNING: Health check hits GitHub API every 30 seconds

WHEN health check starts failing with 403:
  THEN check if rate limited: `curl -I https://api.github.com/zen`
  IF rate limited:
    THEN wait for reset (shown in X-RateLimit-Reset header)
    THEN consider authenticated requests for higher limits

### S3 IP Ranges Are Extensive

WARNING: S3 uses dynamic IP ranges that vary by region

WHEN S3 operations fail through proxy:
  THEN verify bucket region matches allowed IP ranges
  THEN add region-specific ranges to whitelist
  NOTE: Full S3 whitelist would be 1000+ ranges; scope to needed regions

## Phase 2 Implementation Guidance

### Gateway Component Structure

WHEN implementing `src/gateway/`:
  MUST: Create one module per external service (github.py, email.py, storage.py)
  MUST: Use proxy environment variables for all HTTP requests
  MUST: Implement retry logic with exponential backoff
  MUST NOT: Store credentials in gateway code (use environment variables)

EXAMPLE proxy-aware request:
```python
import os
import urllib.request

proxy_handler = urllib.request.ProxyHandler({
    "http": os.environ["HTTP_PROXY"],
    "https": os.environ["HTTPS_PROXY"]
})
opener = urllib.request.build_opener(proxy_handler)
response = opener.open(url, timeout=30)
```

### Identity Module Structure

WHEN implementing `src/identity/`:
  MUST: Create credential accessor that reads from environment only
  MUST: Implement credential rotation hooks (for Phase 3)
  MUST NOT: Cache credentials in memory longer than request lifetime
  MUST NOT: Log credential values

### Email Gateway (CC Pattern)

WHEN implementing email sending:
  MUST: Send FROM agent's email address
  MUST: Add user to CC (never BCC for transparency)
  MUST: Use TLS for SMTP connection
  MUST: Log email metadata (to, cc, subject) but NOT body

### GitHub Gateway (Fork/PR Pattern)

WHEN implementing GitHub operations:
  MUST: Fork to agent's account before modifying
  MUST: Create branch in agent's fork
  MUST: Open PR to user's repo (never push directly)
  MUST: Use machine account token from environment

## Testing Guidance

### Local Testing Without VPS

WHEN testing locally:
  THEN use `docker compose up` directly from `docker/` directory
  THEN create `.env` from template with test credentials
  THEN verify health check: `curl http://localhost:8080/health`

### Testing Proxy Filtering

WHEN verifying proxy blocks unauthorized destinations:
```bash
# Should succeed (GitHub in whitelist)
docker exec inverted-agent curl -x http://proxy:3128 https://api.github.com/zen

# Should fail (example.com not in whitelist)
docker exec inverted-agent curl -x http://proxy:3128 https://example.com
```

### Testing Volume Persistence

WHEN verifying workspace persists across restarts:
```bash
docker exec inverted-agent touch /workspace/test-file
docker compose restart agent
docker exec inverted-agent ls /workspace/test-file  # Should exist
```

## Future Considerations

### E2B/Daytona Migration (Phase 3+)

WHEN migrating from Docker to E2B or Daytona:
  MUST: Verify equivalent network isolation capabilities
  MUST: Port IP whitelist configuration
  MUST: Maintain health check interface (port 8080, /health endpoint)
  MUST: Test credential injection mechanism

### Multi-Agent Orchestration (Future)

WHEN implementing multiple agents:
  MUST: Use unique container names per agent instance
  MUST: Isolate agent networks from each other
  MUST: Implement per-agent credential sets
  SHOULD: Consider orchestration layer (Kubernetes, Docker Swarm)

### Credential Encryption at Rest (Phase 3)

WHEN implementing credential encryption:
  MUST: Encrypt `.env` file with GPG or age
  MUST: Decrypt at container startup only
  MUST: Purge decrypted credentials from memory after use
  SHOULD: Use hardware security module for production

---

## Optimization Applied

CONVERTED TO EXPLICIT:
- "proxy is important" → specific WHEN/THEN for proxy usage
- "handle errors" → enumerated failure scenarios with causes
- "test thoroughly" → exact test commands and expected outcomes

ADDED TRIGGERS:
- All guidance now specifies WHEN condition for applicability
- Gateway patterns specify MUST/MUST NOT for implementation

DEFINED TERMS:
- IP whitelist location: docker/proxy-config/allowed-ips.conf
- Health endpoint: port 8080, /health path
- Proxy port: 3128 (standard)

ADDED EDGE CASES:
- Rate limiting: detection and recovery
- Volume permissions: UID mismatch resolution
- IP range changes: lookup and update procedure
