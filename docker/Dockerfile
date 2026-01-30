# Agent Runtime Image
# Inverted Agent - Isolated compute environment for zero-access agent architecture
#
# Base: python:3.11-slim with git, curl, jq, gh CLI
# User: Non-root (UID 1000)
# Health: Python HTTP server on port 8080

FROM python:3.11-slim

# Install system dependencies
# - git: Version control for agent workspace
# - curl: HTTP client for health checks and downloads
# - jq: JSON processing for API responses
# - ca-certificates: TLS certificate verification
RUN apt-get update && apt-get install -y --no-install-recommends \
    git \
    curl \
    jq \
    ca-certificates \
    && rm -rf /var/lib/apt/lists/*

# Install GitHub CLI from official repository
# Using /etc/apt/keyrings/ (modern keyring location)
RUN mkdir -p -m 755 /etc/apt/keyrings \
    && curl -fsSL https://cli.github.com/packages/githubcli-archive-keyring.gpg \
       -o /etc/apt/keyrings/githubcli-archive-keyring.gpg \
    && chmod go+r /etc/apt/keyrings/githubcli-archive-keyring.gpg \
    && echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/githubcli-archive-keyring.gpg] https://cli.github.com/packages stable main" \
       > /etc/apt/sources.list.d/github-cli.list \
    && apt-get update \
    && apt-get install -y --no-install-recommends gh \
    && rm -rf /var/lib/apt/lists/*

# Create non-root user for agent execution
# UID 1000 matches common host user for volume permissions
RUN groupadd -g 1000 agent && useradd -u 1000 -g agent -m agent

# Create workspace and health check directories
RUN mkdir -p /workspace /app && chown -R agent:agent /workspace /app

# Copy health check server
COPY --chown=agent:agent health-check.py /app/health-check.py
RUN chmod +x /app/health-check.py

# Set working directory
WORKDIR /workspace

# Switch to non-root user
USER agent

# Expose health check port
EXPOSE 8080

# Volume for persistent workspace data
VOLUME /workspace

# Health check configuration
# - interval: Check every 30s
# - timeout: Fail if no response in 10s
# - retries: Mark unhealthy after 3 failures
# - start_period: Allow 60s for startup
HEALTHCHECK --interval=30s --timeout=10s --retries=3 --start-period=60s \
    CMD python3 -c "import urllib.request; urllib.request.urlopen('http://localhost:8080/health', timeout=5)" || exit 1

# Start health check server
CMD ["python3", "/app/health-check.py"]
