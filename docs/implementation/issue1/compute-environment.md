# Compute Environment Implementation Specification

## Context

Phase 1 isolated compute environment for inverted agent architecture. Agent runs in Docker container on VPS with network egress restricted to GitHub API, SMTP, and S3 endpoints only. Container cannot access user's local network or credentials. All infrastructure owned by agent identity.

**Issue:** #1 - Set up isolated compute environment
**Target:** Hetzner VPS ($12/mo) with Docker Compose orchestration
**Architecture:** Proxy sidecar pattern with IP whitelisting

## Directives

### Infrastructure Requirements

MUST: Provision Hetzner VPS with minimum 2 CPU cores, 4GB RAM, 40GB storage
MUST: Install Docker Engine v24+ and Docker Compose v2.20+
MUST: Configure persistent volume at /agent-workspace for agent data
MUST: Enable UFW firewall with default deny inbound, allow 22 (SSH) and 8080 (health check)
MUST NOT: Open additional inbound ports beyond SSH and health check
MUST NOT: Enable IPv6 unless explicitly required by external services

WHEN selecting VPS provider:
  IF budget allows AND developer experience is priority: Use DigitalOcean ($24/mo)
  ELSE IF optimizing for cost: Use Hetzner ($12/mo)
  ELSE: Document justification for alternative provider

### Network Isolation

MUST: Run agent container on isolated Docker bridge network named `agent-net`
MUST: Route ALL agent container egress through proxy sidecar container
MUST: Configure proxy container with IP whitelist for allowed destinations
MUST: Block all network traffic not explicitly routed through proxy
MUST NOT: Allow agent container direct access to internet
MUST NOT: Configure Docker host network mode for agent container

ALLOWED DESTINATIONS (proxy whitelist):
- GitHub API: 140.82.112.0/20 (api.github.com)
- AWS S3: 52.216.0.0/15, 54.231.0.0/16 (*.s3.amazonaws.com)
- SMTP: [IP range for chosen email provider]

MUST: Implement iptables DOCKER-USER chain rules as defense-in-depth:
```
iptables -I DOCKER-USER -i docker0 -o eth0 -j DROP
iptables -I DOCKER-USER -i docker0 -o eth0 -d 140.82.112.0/20 -j ACCEPT
iptables -I DOCKER-USER -i docker0 -o eth0 -d 52.216.0.0/15 -j ACCEPT
iptables -I DOCKER-USER -i docker0 -o eth0 -d 54.231.0.0/16 -j ACCEPT
```

SHOULD: Implement egress logging in proxy container to audit all outbound connections
MAY: Add domain-based filtering in proxy container for additional validation

### Container Configuration

MUST: Use base image `python:3.11-slim` for agent container
MUST: Install packages in Dockerfile: git, curl, jq, gh (GitHub CLI)
MUST: Set restart policy to `unless-stopped` for both containers
MUST: Mount /agent-workspace as named Docker volume with persistence
MUST: Configure structured logging to stdout in JSON format
MUST NOT: Use `restart: always` policy (prevents manual stop)
MUST NOT: Run containers as root user

AGENT CONTAINER SPECIFICATION:
```dockerfile
FROM python:3.11-slim
RUN apt-get update && apt-get install -y \
    git curl jq \
    && curl -fsSL https://cli.github.com/packages/githubcli-archive-keyring.gpg | dd of=/usr/share/keyrings/githubcli-archive-keyring.gpg \
    && echo "deb [signed-by=/usr/share/keyrings/githubcli-archive-keyring.gpg] https://cli.github.com/packages stable main" | tee /etc/apt/sources.list.d/github-cli.list \
    && apt-get update && apt-get install -y gh \
    && rm -rf /var/lib/apt/lists/*
USER 1000:1000
WORKDIR /workspace
VOLUME /workspace
```

PROXY CONTAINER SPECIFICATION:
- Base image: `nginx:alpine` OR custom Python proxy for IP filtering
- Configuration: IP whitelist, request logging, health endpoint
- Exposed: Port 3128 (proxy) to agent-net only

### Health Checks

MUST: Implement health check endpoint on port 8080 in agent container
MUST: Health check validates proxy connectivity to GitHub API
MUST: Health check validates persistent volume write access
MUST: Use Python-based health check (avoid adding curl dependency)
MUST: Configure Docker health check with 30s interval, 3 retries, 10s timeout
MUST NOT: Mark container healthy if proxy connectivity fails
MUST NOT: Mark container healthy if volume mount is read-only

HEALTH CHECK IMPLEMENTATION:
```python
#!/usr/bin/env python3
import http.server
import urllib.request
import json
import os
import sys

class HealthHandler(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        checks = {
            "proxy": self.check_proxy(),
            "volume": self.check_volume(),
        }

        if all(checks.values()):
            self.send_response(200)
            self.send_header('Content-type', 'application/json')
            self.end_headers()
            self.wfile.write(json.dumps({"status": "healthy", "checks": checks}).encode())
        else:
            self.send_response(503)
            self.send_header('Content-type', 'application/json')
            self.end_headers()
            self.wfile.write(json.dumps({"status": "unhealthy", "checks": checks}).encode())

    def check_proxy(self):
        try:
            # Test proxy connectivity via GitHub API
            req = urllib.request.Request('http://proxy:3128/https://api.github.com/zen')
            urllib.request.urlopen(req, timeout=5)
            return True
        except:
            return False

    def check_volume(self):
        try:
            test_file = '/workspace/.health_check'
            with open(test_file, 'w') as f:
                f.write('ok')
            os.remove(test_file)
            return True
        except:
            return False

if __name__ == '__main__':
    server = http.server.HTTPServer(('0.0.0.0', 8080), HealthHandler)
    server.serve_forever()
```

### File Structure

MUST: Create files at these exact paths:

```
inverted-agent/
├── docker/
│   ├── Dockerfile              # Agent runtime image
│   ├── Dockerfile.proxy        # Proxy sidecar image
│   ├── docker-compose.yml      # Service orchestration
│   ├── .env.template           # Environment variables template
│   ├── proxy-config/
│   │   └── allowed-ips.conf    # IP whitelist for proxy
│   └── health-check.py         # Health check server
├── scripts/
│   ├── setup-compute.sh        # VPS provisioning and Docker setup
│   └── teardown-compute.sh     # Clean shutdown and resource cleanup
└── docs/
    └── implementation/
        └── issue1/
            └── compute-environment.md  # This file
```

MUST NOT: Place Docker configuration outside docker/ directory
MUST NOT: Place automation scripts outside scripts/ directory

### Setup Script Requirements

MUST: scripts/setup-compute.sh performs these steps in order:
1. Validate VPS meets minimum requirements (2 CPU, 4GB RAM)
2. Update system packages (apt-get update && apt-get upgrade)
3. Install Docker Engine and Docker Compose
4. Create agent-workspace Docker volume
5. Configure UFW firewall (enable, default deny, allow 22 and 8080)
6. Apply iptables DOCKER-USER chain rules
7. Copy docker/ directory to VPS at /opt/inverted-agent/docker
8. Create .env from .env.template (prompt for required values)
9. Run docker compose up -d
10. Verify health check returns 200 within 60 seconds
11. Display setup summary with health check URL

MUST: Script exits with error code 1 if any step fails
MUST: Script logs all actions to /var/log/inverted-agent-setup.log
MUST: Script validates Docker version >=24.0 and Compose version >=2.20
MUST NOT: Proceed with setup if validation fails
MUST NOT: Overwrite existing .env file (prompt user)

WHEN setup fails at health check validation:
  THEN display docker logs from both containers
  THEN preserve failed state for debugging
  THEN exit with error code and troubleshooting instructions

### Teardown Script Requirements

MUST: scripts/teardown-compute.sh performs these steps in order:
1. Stop containers with docker compose down
2. Prompt user to confirm volume deletion (y/n)
3. IF user confirms: Remove agent-workspace volume
4. Remove Docker images for agent and proxy
5. Remove /opt/inverted-agent directory
6. Display teardown summary

MUST: Teardown script preserves iptables rules (manual removal required)
MUST: Teardown script preserves UFW firewall config
SHOULD: Teardown script backs up .env to /tmp before deletion
MUST NOT: Delete volume without explicit user confirmation

### Logging and Observability

MUST: Log all container output to Docker logs (stdout/stderr)
MUST: Use structured JSON logging format:
```json
{
  "timestamp": "2026-01-30T10:30:45Z",
  "level": "INFO",
  "component": "agent|proxy",
  "message": "Description",
  "context": {"key": "value"}
}
```

MUST: Proxy container logs every egress request:
```json
{
  "timestamp": "2026-01-30T10:30:45Z",
  "level": "INFO",
  "component": "proxy",
  "event": "egress_request",
  "destination": "api.github.com",
  "ip": "140.82.114.3",
  "allowed": true
}
```

MUST: Agent container logs startup, shutdown, errors
SHOULD: Implement log rotation with max 100MB per file, keep 7 days
MAY: Configure remote log shipping for production deployment

### Environment Variables

MUST: Define these variables in .env file:

```bash
# Agent Identity
AGENT_GITHUB_TOKEN=ghp_xxxx          # Personal access token for machine account
AGENT_EMAIL_ADDRESS=agent@domain.com # Agent's email address
AGENT_EMAIL_SMTP_HOST=smtp.domain.com
AGENT_EMAIL_SMTP_PORT=587
AGENT_EMAIL_PASSWORD=xxx             # SMTP password
AGENT_S3_BUCKET=agent-workspace-bucket
AGENT_S3_ACCESS_KEY=xxx
AGENT_S3_SECRET_KEY=xxx
AGENT_S3_REGION=us-east-1

# Network Configuration
PROXY_ALLOWED_IPS=140.82.112.0/20,52.216.0.0/15,54.231.0.0/16
HEALTH_CHECK_PORT=8080

# Logging
LOG_LEVEL=INFO                       # DEBUG|INFO|WARN|ERROR
```

MUST: Validate all required variables present before container startup
MUST: Encrypt .env file at rest (gpg or system encryption)
MUST NOT: Commit .env file to version control (add to .gitignore)
MUST NOT: Log credential values (mask in logs)

WHEN credential variable is missing:
  THEN container startup fails immediately
  THEN log error specifying missing variable name
  THEN do not start proxy container

## Definitions

VPS: Virtual Private Server - remote Linux server hosted by provider (Hetzner, DigitalOcean)
DOCKER BRIDGE NETWORK: Isolated network segment for containers, default Docker networking mode
PROXY SIDECAR: Dedicated container handling network egress for another container
IP WHITELIST: List of allowed destination IP addresses/ranges, all others blocked
HEALTH CHECK: HTTP endpoint returning 200 when service is operational, 503 otherwise
PERSISTENT VOLUME: Docker-managed storage that survives container restarts
DOCKER-USER CHAIN: iptables chain for custom rules affecting Docker networks
EGRESS: Outbound network traffic from container to external services
STRUCTURED LOGGING: JSON-formatted log messages with consistent field schema
UNLESS-STOPPED: Docker restart policy that restarts on failure but not after manual stop
MACHINE ACCOUNT: GitHub account for automation, requires human responsibility per ToS

## Anti-Patterns

MUST NOT: Allow agent container to bypass proxy via iptables rules
INSTEAD: Route ALL agent egress through proxy, validate with tcpdump

MUST NOT: Use domain names in IP whitelist (DNS resolution can change)
INSTEAD: Use IP ranges, document which services they map to

MUST NOT: Run containers as root user
INSTEAD: Use USER directive in Dockerfile, run as UID 1000

MUST NOT: Mount host directories directly into container
INSTEAD: Use named Docker volumes for persistence

MUST NOT: Store credentials in Dockerfile or docker-compose.yml
INSTEAD: Use .env file with encryption at rest

MUST NOT: Implement health check that only checks container process
INSTEAD: Validate actual connectivity to external services via proxy

MUST NOT: Use restart: always policy
INSTEAD: Use unless-stopped to allow manual intervention

MUST NOT: Commit .env file with real credentials
INSTEAD: Commit .env.template with placeholder values

## Decision Trees

### Selecting VPS Provider

IF budget <$15/mo AND technical team comfortable with basic UI:
  THEN use Hetzner CX21 ($12/mo, 2 CPU, 4GB RAM, 40GB)
ELSE IF developer experience priority AND budget allows $24+/mo:
  THEN use DigitalOcean Basic Droplet ($24/mo, 2 CPU, 4GB RAM, 80GB)
ELSE IF need GPU acceleration:
  THEN defer to Phase 2, GPU not required for Phase 1
ELSE IF existing AWS infrastructure:
  THEN use EC2 t3.medium ($30/mo, integrate with existing VPC)
ELSE:
  THEN document custom requirements, evaluate providers, choose based on criteria

### Handling Network Connectivity Failures

WHEN health check detects proxy failure:
  THEN log failure with proxy container logs
  THEN restart proxy container once
  IF proxy restart succeeds: Continue operation
  ELSE: Stop agent container, notify operator

WHEN agent cannot reach GitHub API via proxy:
  THEN verify IP whitelist includes GitHub ranges
  THEN verify proxy container is running
  THEN check iptables DOCKER-USER rules
  IF issue is configuration: Fix config, restart containers
  ELSE IF issue is upstream (GitHub down): Wait, retry with exponential backoff
  DEFAULT: Log full network diagnostic, notify operator

WHEN VPS loses internet connectivity:
  THEN health check fails
  THEN Docker restart policy attempts restart
  IF connectivity restored within 3 retries: Resume operation
  ELSE: Container enters unhealthy state, operator intervention required

### Container Startup Failures

WHEN agent container fails to start:
  THEN examine docker logs for agent container
  IF missing environment variable: Add to .env, restart
  ELSE IF volume mount failure: Verify volume exists, check permissions
  ELSE IF base image pull failure: Check internet connectivity, retry pull
  DEFAULT: Review full logs, consult Docker documentation

WHEN proxy container fails to start:
  THEN examine docker logs for proxy container
  IF configuration error: Fix proxy-config/allowed-ips.conf, restart
  ELSE IF port conflict on 3128: Check for existing proxy, change port
  DEFAULT: Review full logs, verify proxy configuration

WHEN both containers start but health check fails:
  THEN verify proxy routes traffic correctly (curl via proxy)
  THEN verify IP whitelist includes required destinations
  THEN verify volume is writable
  IF health check code has bug: Fix health-check.py, rebuild image
  ELSE: Review network configuration, consult docs

## Edge Cases

WHEN VPS provider changes IP ranges for services (GitHub, AWS):
  THEN health check begins failing
  THEN lookup new IP ranges from provider documentation
  THEN update proxy-config/allowed-ips.conf with new ranges
  THEN restart proxy container
  THEN verify health check passes

WHEN Docker volume becomes full (disk space exhausted):
  THEN agent operations fail with write errors
  THEN health check volume test fails
  THEN inspect volume usage: docker system df -v
  IF agent logs are excessive: Implement log rotation
  ELSE IF workspace data is excessive: Clean old files, increase volume size
  DEFAULT: Expand VPS disk, extend Docker volume

WHEN iptables rules are lost (VPS reboot):
  THEN egress filtering stops working
  THEN agent may access unauthorized destinations
  THEN persist iptables rules: iptables-save > /etc/iptables/rules.v4
  THEN configure iptables-persistent package to restore on boot
  PREVENTION: Install iptables-persistent during setup-compute.sh

WHEN GitHub deprecates API v3 or changes endpoints:
  THEN agent GitHub operations fail
  THEN update gh CLI to latest version in Dockerfile
  THEN rebuild agent image
  THEN restart agent container
  PREVENTION: Pin gh CLI version, test updates in non-production first

WHEN operator needs to debug agent container internally:
  THEN docker exec -it <agent-container> /bin/bash
  THEN verify proxy is accessible: curl http://proxy:3128/https://api.github.com/zen
  THEN check workspace volume: ls -la /workspace
  THEN review environment: env | grep AGENT_
  THEN exit container
  MUST NOT: Modify container internals (changes are ephemeral)
  INSTEAD: Update Dockerfile or .env, recreate container

WHEN upgrading Docker Engine or Compose version:
  THEN backup .env file
  THEN stop containers: docker compose down
  THEN upgrade Docker packages via apt-get
  THEN verify versions meet minimum requirements
  THEN restart containers: docker compose up -d
  THEN verify health check passes
  IF health check fails: Review upgrade notes, check for breaking changes
  DEFAULT: Restore previous Docker version, investigate issues

DEFAULT: Document unexpected error, preserve logs, notify operator, await human intervention

---

## Optimization Applied

CONVERTED TO EXPLICIT:
- "Hetzner recommended" → specific IF/THEN decision tree with budget criteria
- "health checks are important" → exact Python implementation with all validation steps
- "restrict network access" → specific IP ranges, iptables commands, proxy architecture
- "handle errors gracefully" → enumerated failure scenarios with exact handling

ADDED TRIGGERS:
- Network connectivity directives now specify WHEN failures occur
- Setup script now has ordered steps with WHEN failure conditions
- Container configuration now specifies WHEN to mark healthy/unhealthy
- All error handling now has WHEN triggers for specific failure types

DEFINED TERMS:
- VPS: Virtual Private Server with hosting context
- PROXY SIDECAR: Dedicated egress-handling container
- IP WHITELIST: Allowed destination IP ranges
- HEALTH CHECK: HTTP endpoint with 200/503 status codes
- PERSISTENT VOLUME: Docker-managed storage specification
- DOCKER-USER CHAIN: iptables chain for custom Docker rules
- EGRESS: Outbound network traffic direction
- STRUCTURED LOGGING: JSON-formatted log schema
- UNLESS-STOPPED: Docker restart policy behavior
- MACHINE ACCOUNT: GitHub automation account with ToS responsibility

ADDED EDGE CASES:
- VPS provider IP range changes: lookup, update, restart flow
- Docker volume full: diagnosis and remediation steps
- iptables rules lost on reboot: persistence configuration
- GitHub API deprecation: upgrade and testing process
- Operator debugging: exact commands, what not to do
- Docker upgrade process: backup, upgrade, verify, rollback path

ADDED ANTI-PATTERNS:
- Domain names in whitelist → use IP ranges with documentation
- Root user in containers → use USER directive with UID 1000
- Host directory mounts → use named Docker volumes
- Credentials in compose files → .env with encryption
- Process-only health checks → validate actual service connectivity
- restart:always → unless-stopped for manual control
