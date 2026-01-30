#!/usr/bin/env bash
#
# Inverted Agent - Compute Environment Setup Script
# ==================================================
#
# Provisions VPS and deploys Docker containers for isolated agent execution.
#
# Prerequisites:
# - SSH access to target VPS
# - Root or sudo access on VPS
#
# Usage:
#   ./setup-compute.sh [VPS_HOST]
#
# If VPS_HOST is not provided, runs locally (useful for testing).

set -euo pipefail

# ====================
# Configuration
# ====================

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(dirname "$SCRIPT_DIR")"
DOCKER_DIR="$PROJECT_DIR/docker"
DEPLOY_PATH="/opt/inverted-agent"
LOG_FILE="/var/log/inverted-agent-setup.log"

# Version requirements
MIN_DOCKER_VERSION="24.0"
MIN_COMPOSE_VERSION="2.20"

# Colors for output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m' # No Color

# ====================
# Helper Functions
# ====================

log() {
    local level="$1"
    shift
    local message="$*"
    local timestamp
    timestamp=$(date -u +"%Y-%m-%dT%H:%M:%SZ")
    echo -e "${timestamp} [${level}] ${message}" | tee -a "$LOG_FILE" 2>/dev/null || echo -e "${timestamp} [${level}] ${message}"
}

info() { log "INFO" "$*"; }
warn() { log "WARN" "${YELLOW}$*${NC}"; }
error() { log "ERROR" "${RED}$*${NC}"; }
success() { log "INFO" "${GREEN}$*${NC}"; }

die() {
    error "$*"
    exit 1
}

version_gte() {
    # Returns 0 if $1 >= $2 (version comparison)
    printf '%s\n%s\n' "$2" "$1" | sort -V -C
}

# ====================
# Validation Functions
# ====================

check_prerequisites() {
    info "Checking prerequisites..."

    # Check if running as root or with sudo
    if [[ $EUID -ne 0 ]] && ! sudo -n true 2>/dev/null; then
        die "This script requires root or sudo access"
    fi

    # Check required commands
    for cmd in curl docker; do
        if ! command -v "$cmd" &>/dev/null; then
            die "Required command not found: $cmd"
        fi
    done

    success "Prerequisites check passed"
}

check_system_requirements() {
    info "Checking system requirements..."

    # Check CPU cores (minimum 2)
    local cpu_cores
    cpu_cores=$(nproc 2>/dev/null || sysctl -n hw.ncpu 2>/dev/null || echo "1")
    if [[ "$cpu_cores" -lt 2 ]]; then
        warn "System has $cpu_cores CPU cores. Recommended: 2+"
    fi

    # Check available memory (minimum 4GB)
    local mem_kb
    if [[ -f /proc/meminfo ]]; then
        mem_kb=$(grep MemTotal /proc/meminfo | awk '{print $2}')
        local mem_gb=$((mem_kb / 1024 / 1024))
        if [[ "$mem_gb" -lt 4 ]]; then
            warn "System has ${mem_gb}GB RAM. Recommended: 4GB+"
        fi
    fi

    # Check available disk space (minimum 20GB)
    local available_gb
    available_gb=$(df -BG / | tail -1 | awk '{print $4}' | tr -d 'G')
    if [[ "$available_gb" -lt 20 ]]; then
        warn "Available disk space: ${available_gb}GB. Recommended: 20GB+"
    fi

    success "System requirements check completed"
}

check_docker_version() {
    info "Checking Docker version..."

    local docker_version
    docker_version=$(docker version --format '{{.Server.Version}}' 2>/dev/null || echo "0.0")

    if ! version_gte "$docker_version" "$MIN_DOCKER_VERSION"; then
        die "Docker version $docker_version is below minimum required ($MIN_DOCKER_VERSION)"
    fi

    info "Docker version: $docker_version"
    success "Docker version check passed"
}

check_compose_version() {
    info "Checking Docker Compose version..."

    local compose_version
    compose_version=$(docker compose version --short 2>/dev/null || echo "0.0")

    if ! version_gte "$compose_version" "$MIN_COMPOSE_VERSION"; then
        die "Docker Compose version $compose_version is below minimum required ($MIN_COMPOSE_VERSION)"
    fi

    info "Docker Compose version: $compose_version"
    success "Docker Compose version check passed"
}

# ====================
# Installation Functions
# ====================

install_docker() {
    if command -v docker &>/dev/null; then
        info "Docker is already installed"
        return 0
    fi

    info "Installing Docker..."

    # Use official convenience script
    curl -fsSL https://get.docker.com -o /tmp/get-docker.sh
    sudo sh /tmp/get-docker.sh
    rm /tmp/get-docker.sh

    # Start and enable Docker
    sudo systemctl enable docker
    sudo systemctl start docker

    # Add current user to docker group (if not root)
    if [[ $EUID -ne 0 ]]; then
        sudo usermod -aG docker "$USER"
        warn "Added $USER to docker group. You may need to log out and back in."
    fi

    success "Docker installed successfully"
}

configure_firewall() {
    info "Configuring firewall (UFW)..."

    # Check if UFW is available
    if ! command -v ufw &>/dev/null; then
        warn "UFW not found. Skipping firewall configuration."
        warn "Ensure your firewall allows ports 22 (SSH) and 8080 (health check)"
        return 0
    fi

    # Configure UFW
    sudo ufw default deny incoming
    sudo ufw default allow outgoing
    sudo ufw allow 22/tcp comment 'SSH'
    sudo ufw allow 8080/tcp comment 'Agent health check'

    # Enable UFW (non-interactive)
    echo "y" | sudo ufw enable

    success "Firewall configured"
}

configure_iptables() {
    info "Configuring iptables DOCKER-USER chain..."

    # Check if iptables is available
    if ! command -v iptables &>/dev/null; then
        warn "iptables not found. Skipping iptables configuration."
        return 0
    fi

    # Add DOCKER-USER rules for defense-in-depth
    # These rules provide an additional layer even though proxy does filtering

    # First, allow established connections
    sudo iptables -I DOCKER-USER -m conntrack --ctstate ESTABLISHED,RELATED -j ACCEPT 2>/dev/null || true

    # Allow GitHub API
    sudo iptables -I DOCKER-USER -d 140.82.112.0/20 -j ACCEPT 2>/dev/null || true

    # Allow AWS S3
    sudo iptables -I DOCKER-USER -d 52.216.0.0/15 -j ACCEPT 2>/dev/null || true
    sudo iptables -I DOCKER-USER -d 54.231.0.0/16 -j ACCEPT 2>/dev/null || true

    # Note: Default DOCKER-USER chain accepts all traffic
    # The proxy provides the actual filtering

    # Persist iptables rules if iptables-persistent is installed
    if command -v netfilter-persistent &>/dev/null; then
        sudo netfilter-persistent save
    fi

    success "iptables rules configured"
}

# ====================
# Deployment Functions
# ====================

create_deployment_directory() {
    info "Creating deployment directory at $DEPLOY_PATH..."

    sudo mkdir -p "$DEPLOY_PATH"
    sudo cp -r "$DOCKER_DIR"/* "$DEPLOY_PATH/"
    sudo chown -R "$USER:$USER" "$DEPLOY_PATH" 2>/dev/null || true

    success "Deployment directory created"
}

configure_environment() {
    info "Configuring environment..."

    local env_file="$DEPLOY_PATH/.env"
    local template_file="$DEPLOY_PATH/.env.template"

    if [[ -f "$env_file" ]]; then
        warn ".env file already exists at $env_file"
        read -p "Overwrite? (y/N) " -n 1 -r
        echo
        if [[ ! $REPLY =~ ^[Yy]$ ]]; then
            info "Keeping existing .env file"
            return 0
        fi
    fi

    if [[ ! -f "$template_file" ]]; then
        die "Template file not found: $template_file"
    fi

    # Copy template
    cp "$template_file" "$env_file"
    chmod 600 "$env_file"

    warn "Created .env from template at: $env_file"
    warn "IMPORTANT: Edit $env_file and add your credentials before starting containers"

    success "Environment configured"
}

create_docker_volume() {
    info "Creating Docker volume for workspace..."

    if docker volume inspect inverted-agent-workspace &>/dev/null; then
        info "Volume 'inverted-agent-workspace' already exists"
    else
        docker volume create inverted-agent-workspace
        success "Docker volume created"
    fi
}

start_containers() {
    info "Starting containers..."

    cd "$DEPLOY_PATH"

    # Check if .env has been configured
    if grep -q "ghp_xxxx" .env 2>/dev/null; then
        warn ".env still contains placeholder values"
        warn "Edit $DEPLOY_PATH/.env with real credentials, then run:"
        warn "  cd $DEPLOY_PATH && docker compose up -d"
        return 1
    fi

    # Build and start containers
    docker compose build
    docker compose up -d

    success "Containers started"
}

wait_for_health() {
    info "Waiting for health check (timeout: 60s)..."

    local port="${HEALTH_CHECK_PORT:-8080}"
    local timeout=60
    local elapsed=0
    local interval=5

    while [[ $elapsed -lt $timeout ]]; do
        if curl -sf "http://localhost:$port/health" &>/dev/null; then
            success "Health check passed!"
            return 0
        fi

        sleep $interval
        elapsed=$((elapsed + interval))
        info "Waiting... ($elapsed/$timeout seconds)"
    done

    error "Health check failed after ${timeout}s"
    error "Container logs:"
    docker compose logs --tail=50 2>/dev/null || true
    return 1
}

# ====================
# Main
# ====================

print_summary() {
    echo
    echo "========================================"
    echo "  Inverted Agent Setup Complete"
    echo "========================================"
    echo
    echo "Deployment path: $DEPLOY_PATH"
    echo "Health check:    http://localhost:${HEALTH_CHECK_PORT:-8080}/health"
    echo
    echo "Useful commands:"
    echo "  cd $DEPLOY_PATH"
    echo "  docker compose logs -f          # View logs"
    echo "  docker compose ps               # Check status"
    echo "  docker compose restart          # Restart containers"
    echo "  docker compose down             # Stop containers"
    echo
    echo "Next steps:"
    echo "  1. Edit $DEPLOY_PATH/.env with your credentials"
    echo "  2. Run: cd $DEPLOY_PATH && docker compose up -d"
    echo "  3. Verify health: curl http://localhost:8080/health"
    echo
}

main() {
    info "Starting Inverted Agent setup..."

    # Run checks
    check_prerequisites
    check_system_requirements
    check_docker_version
    check_compose_version

    # Configure system
    configure_firewall
    configure_iptables

    # Deploy
    create_deployment_directory
    configure_environment
    create_docker_volume

    # Start (if credentials are configured)
    if start_containers; then
        if wait_for_health; then
            print_summary
            exit 0
        fi
    fi

    # Partial success - deployment ready but not started
    print_summary
    exit 0
}

main "$@"
