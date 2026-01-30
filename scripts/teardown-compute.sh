#!/usr/bin/env bash
#
# Inverted Agent - Compute Environment Teardown Script
# =====================================================
#
# Safely removes the inverted agent deployment.
#
# Usage:
#   ./teardown-compute.sh [--remove-volume]
#
# Options:
#   --remove-volume    Also remove the persistent workspace volume
#                      (prompts for confirmation)

set -euo pipefail

# ====================
# Configuration
# ====================

DEPLOY_PATH="/opt/inverted-agent"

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
    echo -e "${timestamp} [${level}] ${message}"
}

info() { log "INFO" "$*"; }
warn() { log "WARN" "${YELLOW}$*${NC}"; }
error() { log "ERROR" "${RED}$*${NC}"; }
success() { log "INFO" "${GREEN}$*${NC}"; }

die() {
    error "$*"
    exit 1
}

confirm() {
    local prompt="$1"
    local default="${2:-n}"

    if [[ "$default" == "y" ]]; then
        prompt="$prompt [Y/n] "
    else
        prompt="$prompt [y/N] "
    fi

    read -p "$prompt" -n 1 -r
    echo

    if [[ -z "$REPLY" ]]; then
        REPLY="$default"
    fi

    [[ $REPLY =~ ^[Yy]$ ]]
}

# ====================
# Teardown Functions
# ====================

stop_containers() {
    info "Stopping containers..."

    if [[ -d "$DEPLOY_PATH" ]] && [[ -f "$DEPLOY_PATH/docker-compose.yml" ]]; then
        cd "$DEPLOY_PATH"
        docker compose down --remove-orphans 2>/dev/null || true
        success "Containers stopped"
    else
        info "No deployment found at $DEPLOY_PATH"
    fi
}

remove_images() {
    info "Removing Docker images..."

    # Remove images built for this project
    docker images --filter "reference=*inverted-agent*" -q | xargs -r docker rmi -f 2>/dev/null || true

    # Remove dangling images from the build
    docker image prune -f 2>/dev/null || true

    success "Images removed"
}

backup_env() {
    if [[ -f "$DEPLOY_PATH/.env" ]]; then
        local backup_path="/tmp/inverted-agent-env-backup-$(date +%Y%m%d%H%M%S)"
        cp "$DEPLOY_PATH/.env" "$backup_path"
        chmod 600 "$backup_path"
        info "Environment file backed up to: $backup_path"
        warn "This backup contains credentials - delete when no longer needed"
    fi
}

remove_volume() {
    info "Checking for workspace volume..."

    if docker volume inspect inverted-agent-workspace &>/dev/null; then
        warn "Workspace volume contains all agent data"

        if confirm "Delete workspace volume? THIS CANNOT BE UNDONE."; then
            docker volume rm inverted-agent-workspace
            success "Volume removed"
        else
            info "Volume preserved: inverted-agent-workspace"
        fi
    else
        info "No workspace volume found"
    fi
}

remove_deployment() {
    info "Removing deployment directory..."

    if [[ -d "$DEPLOY_PATH" ]]; then
        backup_env
        sudo rm -rf "$DEPLOY_PATH"
        success "Deployment directory removed"
    else
        info "No deployment directory found"
    fi
}

print_summary() {
    echo
    echo "========================================"
    echo "  Inverted Agent Teardown Complete"
    echo "========================================"
    echo
    echo "Removed:"
    echo "  - Docker containers (stopped and removed)"
    echo "  - Docker images (built for this project)"
    echo "  - Deployment directory ($DEPLOY_PATH)"
    echo
    echo "Preserved (manual removal required):"
    echo "  - UFW firewall rules"
    echo "  - iptables DOCKER-USER rules"
    echo "  - System packages (Docker)"
    echo
    if docker volume inspect inverted-agent-workspace &>/dev/null; then
        echo "  - Workspace volume: inverted-agent-workspace"
        echo "    Remove with: docker volume rm inverted-agent-workspace"
    fi
    echo
}

# ====================
# Main
# ====================

main() {
    local remove_vol=false

    # Parse arguments
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --remove-volume)
                remove_vol=true
                shift
                ;;
            --help|-h)
                echo "Usage: $0 [--remove-volume]"
                echo
                echo "Options:"
                echo "  --remove-volume    Also remove the persistent workspace volume"
                exit 0
                ;;
            *)
                die "Unknown argument: $1"
                ;;
        esac
    done

    info "Starting Inverted Agent teardown..."

    # Confirm teardown
    if ! confirm "This will stop and remove the inverted agent deployment. Continue?"; then
        info "Teardown cancelled"
        exit 0
    fi

    # Execute teardown
    stop_containers
    remove_images
    remove_deployment

    if [[ "$remove_vol" == true ]]; then
        remove_volume
    fi

    print_summary
}

main "$@"
