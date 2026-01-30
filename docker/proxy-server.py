#!/usr/bin/env python3
"""
Proxy Server for Inverted Agent
================================

HTTP/HTTPS proxy with IP whitelist filtering.
Routes agent egress traffic and logs all connections.

Features:
- IP whitelist enforcement (GitHub, S3, SMTP)
- JSON-structured logging of all requests
- Health endpoint on /health
- CONNECT method support for HTTPS tunneling

Port: 3128 (standard proxy port)
"""

import http.server
import json
import os
import re
import socket
import socketserver
import ssl
import sys
import urllib.parse
import ipaddress
from datetime import datetime, timezone
from typing import Optional, Set, Tuple


def get_timestamp():
    """Return ISO 8601 timestamp in UTC."""
    return datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def log_json(level: str, event: str, **context):
    """Log structured JSON to stdout."""
    entry = {
        "timestamp": get_timestamp(),
        "level": level,
        "component": "proxy",
        "event": event,
        **context
    }
    print(json.dumps(entry), flush=True)


class IPWhitelist:
    """Manages allowed IP ranges for egress filtering."""

    def __init__(self, config_path: str = "/config/allowed-ips.conf"):
        self.networks: Set[ipaddress.IPv4Network] = set()
        self.load_config(config_path)

    def load_config(self, config_path: str):
        """Load IP ranges from configuration file."""
        try:
            with open(config_path, "r") as f:
                for line in f:
                    line = line.strip()
                    # Skip comments and empty lines
                    if not line or line.startswith("#"):
                        continue
                    try:
                        network = ipaddress.ip_network(line, strict=False)
                        self.networks.add(network)
                    except ValueError as e:
                        log_json("WARN", "invalid_ip_range", line=line, error=str(e))

            log_json("INFO", "whitelist_loaded", network_count=len(self.networks))

        except FileNotFoundError:
            log_json("ERROR", "whitelist_not_found", path=config_path)
            # Default to allowing nothing if config missing
            self.networks = set()

    def is_allowed(self, ip_address: str) -> bool:
        """Check if an IP address is in the whitelist."""
        try:
            ip = ipaddress.ip_address(ip_address)
            return any(ip in network for network in self.networks)
        except ValueError:
            return False


class ProxyHandler(http.server.BaseHTTPRequestHandler):
    """HTTP proxy handler with IP filtering."""

    whitelist: Optional[IPWhitelist] = None

    def log_message(self, format, *args):
        """Suppress default logging."""
        pass

    def do_GET(self):
        """Handle GET requests (health check or proxy)."""
        if self.path == "/health":
            self.handle_health()
        else:
            self.proxy_request("GET")

    def do_POST(self):
        """Handle POST requests via proxy."""
        self.proxy_request("POST")

    def do_CONNECT(self):
        """Handle CONNECT requests for HTTPS tunneling."""
        self.handle_connect()

    def handle_health(self):
        """Return proxy health status."""
        response = {
            "status": "healthy",
            "timestamp": get_timestamp(),
            "whitelist_networks": len(self.whitelist.networks) if self.whitelist else 0
        }

        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.end_headers()
        self.wfile.write(json.dumps(response).encode())

    def resolve_host(self, hostname: str) -> Optional[str]:
        """Resolve hostname to IP address."""
        try:
            return socket.gethostbyname(hostname)
        except socket.gaierror:
            return None

    def check_destination_allowed(self, hostname: str) -> Tuple[bool, Optional[str]]:
        """
        Check if destination is allowed by whitelist.

        Returns:
            Tuple of (is_allowed, resolved_ip)
        """
        ip = self.resolve_host(hostname)
        if ip is None:
            return False, None

        allowed = self.whitelist.is_allowed(ip) if self.whitelist else False
        return allowed, ip

    def handle_connect(self):
        """Handle HTTPS CONNECT tunneling."""
        # Parse host:port from path
        try:
            if ":" in self.path:
                hostname, port = self.path.split(":")
                port = int(port)
            else:
                hostname = self.path
                port = 443
        except ValueError:
            self.send_error(400, "Invalid CONNECT target")
            return

        # Check whitelist
        allowed, ip = self.check_destination_allowed(hostname)

        log_json(
            "INFO" if allowed else "WARN",
            "egress_request",
            method="CONNECT",
            destination=hostname,
            port=port,
            ip=ip,
            allowed=allowed
        )

        if not allowed:
            self.send_error(403, "Destination not in whitelist")
            return

        try:
            # Connect to target
            target_socket = socket.create_connection((hostname, port), timeout=30)

            # Send 200 Connection Established
            self.send_response(200, "Connection Established")
            self.end_headers()

            # Tunnel data between client and target
            self.tunnel(self.connection, target_socket)

        except socket.timeout:
            self.send_error(504, "Gateway Timeout")
        except socket.error as e:
            self.send_error(502, f"Bad Gateway: {e}")

    def tunnel(self, client_socket, target_socket):
        """Tunnel data between two sockets."""
        import select

        sockets = [client_socket, target_socket]
        timeout = 60  # 60 second idle timeout

        try:
            while True:
                readable, _, exceptional = select.select(sockets, [], sockets, timeout)

                if exceptional:
                    break

                if not readable:
                    # Timeout
                    break

                for sock in readable:
                    other = target_socket if sock is client_socket else client_socket

                    try:
                        data = sock.recv(8192)
                        if not data:
                            return
                        other.sendall(data)
                    except socket.error:
                        return
        finally:
            target_socket.close()

    def proxy_request(self, method: str):
        """Proxy HTTP GET/POST requests."""
        # Parse URL
        parsed = urllib.parse.urlparse(self.path)
        hostname = parsed.hostname
        port = parsed.port or (443 if parsed.scheme == "https" else 80)

        if not hostname:
            self.send_error(400, "Invalid URL")
            return

        # Check whitelist
        allowed, ip = self.check_destination_allowed(hostname)

        log_json(
            "INFO" if allowed else "WARN",
            "egress_request",
            method=method,
            destination=hostname,
            port=port,
            ip=ip,
            allowed=allowed
        )

        if not allowed:
            self.send_error(403, "Destination not in whitelist")
            return

        try:
            # Forward request
            import http.client

            if parsed.scheme == "https":
                conn = http.client.HTTPSConnection(hostname, port, timeout=30)
            else:
                conn = http.client.HTTPConnection(hostname, port, timeout=30)

            # Build path with query string
            path = parsed.path or "/"
            if parsed.query:
                path += "?" + parsed.query

            # Forward headers (excluding hop-by-hop)
            headers = {}
            hop_by_hop = {"connection", "keep-alive", "proxy-authenticate",
                         "proxy-authorization", "te", "trailers", "transfer-encoding",
                         "upgrade", "proxy-connection"}

            for key, value in self.headers.items():
                if key.lower() not in hop_by_hop:
                    headers[key] = value

            # Read body for POST
            body = None
            if method == "POST":
                content_length = int(self.headers.get("Content-Length", 0))
                if content_length > 0:
                    body = self.rfile.read(content_length)

            # Make request
            conn.request(method, path, body=body, headers=headers)
            response = conn.getresponse()

            # Send response back to client
            self.send_response(response.status, response.reason)
            for key, value in response.getheaders():
                if key.lower() not in hop_by_hop:
                    self.send_header(key, value)
            self.end_headers()

            # Stream response body
            while True:
                chunk = response.read(8192)
                if not chunk:
                    break
                self.wfile.write(chunk)

            conn.close()

        except socket.timeout:
            self.send_error(504, "Gateway Timeout")
        except Exception as e:
            log_json("ERROR", "proxy_error", error=str(e))
            self.send_error(502, f"Bad Gateway: {e}")


class ThreadedProxyServer(socketserver.ThreadingMixIn, http.server.HTTPServer):
    """Threaded HTTP server for handling concurrent connections."""
    daemon_threads = True
    allow_reuse_address = True


def main():
    """Start the proxy server."""
    port = int(os.environ.get("PROXY_PORT", "3128"))
    config_path = os.environ.get("PROXY_CONFIG", "/config/allowed-ips.conf")

    # Load whitelist
    ProxyHandler.whitelist = IPWhitelist(config_path)

    log_json("INFO", "proxy_starting", port=port, config=config_path)

    server = ThreadedProxyServer(("0.0.0.0", port), ProxyHandler)

    try:
        server.serve_forever()
    except KeyboardInterrupt:
        log_json("INFO", "proxy_shutting_down")
        server.shutdown()


if __name__ == "__main__":
    main()
