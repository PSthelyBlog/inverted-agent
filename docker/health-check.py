#!/usr/bin/env python3
"""
Health Check Server for Inverted Agent
=======================================

Validates agent container operational status:
1. Proxy connectivity - Can reach external services via proxy
2. Volume access - Workspace volume is mounted and writable

Returns:
- 200 + JSON status when all checks pass
- 503 + JSON status when any check fails

Port: 8080 (configured via HEALTH_CHECK_PORT env var)
"""

import http.server
import json
import os
import socket
import sys
import urllib.request
import urllib.error
from datetime import datetime, timezone


def get_timestamp():
    """Return ISO 8601 timestamp in UTC."""
    return datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def log_json(level: str, message: str, **context):
    """Log structured JSON to stdout."""
    entry = {
        "timestamp": get_timestamp(),
        "level": level,
        "component": "agent",
        "message": message,
        "context": context
    }
    print(json.dumps(entry), flush=True)


class HealthHandler(http.server.BaseHTTPRequestHandler):
    """HTTP handler for health check endpoint."""

    def log_message(self, format, *args):
        """Override to use structured logging."""
        # Suppress default Apache-style logging
        pass

    def do_GET(self):
        """Handle GET requests to health endpoints."""
        if self.path == "/health" or self.path == "/":
            self.handle_health_check()
        else:
            self.send_error(404, "Not Found")

    def handle_health_check(self):
        """Execute health checks and return status."""
        checks = {
            "proxy": self.check_proxy(),
            "volume": self.check_volume(),
        }

        all_healthy = all(checks.values())
        status_code = 200 if all_healthy else 503
        status_text = "healthy" if all_healthy else "unhealthy"

        response = {
            "status": status_text,
            "timestamp": get_timestamp(),
            "checks": checks
        }

        log_json(
            "INFO" if all_healthy else "WARN",
            f"Health check: {status_text}",
            checks=checks
        )

        self.send_response(status_code)
        self.send_header("Content-Type", "application/json")
        self.end_headers()
        self.wfile.write(json.dumps(response, indent=2).encode())

    def check_proxy(self) -> bool:
        """
        Verify proxy connectivity by testing GitHub API access.

        The proxy container should be accessible at 'proxy:3128' on the
        Docker network. We test by requesting GitHub's zen endpoint.
        """
        proxy_host = os.environ.get("PROXY_HOST", "proxy")
        proxy_port = os.environ.get("PROXY_PORT", "3128")

        try:
            # Configure proxy handler
            proxy_handler = urllib.request.ProxyHandler({
                "http": f"http://{proxy_host}:{proxy_port}",
                "https": f"http://{proxy_host}:{proxy_port}"
            })
            opener = urllib.request.build_opener(proxy_handler)

            # Test GitHub API connectivity
            request = urllib.request.Request(
                "https://api.github.com/zen",
                headers={"User-Agent": "inverted-agent-health-check"}
            )

            response = opener.open(request, timeout=10)
            return response.status == 200

        except urllib.error.URLError as e:
            log_json("ERROR", "Proxy check failed: URL error", error=str(e))
            return False
        except socket.timeout:
            log_json("ERROR", "Proxy check failed: timeout")
            return False
        except Exception as e:
            log_json("ERROR", "Proxy check failed: unexpected error", error=str(e))
            return False

    def check_volume(self) -> bool:
        """
        Verify workspace volume is mounted and writable.

        Creates and removes a test file in /workspace to confirm
        write access is available.
        """
        workspace_path = os.environ.get("WORKSPACE_PATH", "/workspace")
        test_file = os.path.join(workspace_path, ".health_check_test")

        try:
            # Test write access
            with open(test_file, "w") as f:
                f.write(f"health_check_{get_timestamp()}")

            # Verify file exists
            if not os.path.exists(test_file):
                log_json("ERROR", "Volume check failed: file not created")
                return False

            # Clean up
            os.remove(test_file)
            return True

        except PermissionError:
            log_json("ERROR", "Volume check failed: permission denied", path=workspace_path)
            return False
        except OSError as e:
            log_json("ERROR", "Volume check failed: OS error", error=str(e))
            return False
        except Exception as e:
            log_json("ERROR", "Volume check failed: unexpected error", error=str(e))
            return False


def main():
    """Start the health check HTTP server."""
    port = int(os.environ.get("HEALTH_CHECK_PORT", "8080"))

    log_json("INFO", "Starting health check server", port=port)

    server = http.server.HTTPServer(("0.0.0.0", port), HealthHandler)

    try:
        server.serve_forever()
    except KeyboardInterrupt:
        log_json("INFO", "Health check server shutting down")
        server.shutdown()


if __name__ == "__main__":
    main()
