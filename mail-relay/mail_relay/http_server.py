"""Lightweight internal HTTP server exposing /healthz and /metrics."""

from __future__ import annotations

import asyncio
import json
import logging

from mail_relay.config import MailRelayConfig
from mail_relay.metrics import RelayMetrics

logger = logging.getLogger("mail_relay.http")


class HealthMetricsServer:
    """Minimal asyncio HTTP/1.1 responder for container healthcheck and Prometheus scrape."""

    def __init__(self, config: MailRelayConfig, metrics: RelayMetrics) -> None:
        self._config = config
        self._metrics = metrics
        self._server: asyncio.AbstractServer | None = None

    @property
    def bound_port(self) -> int:
        if not self._server or not self._server.sockets:
            return self._config.http_port
        return int(self._server.sockets[0].getsockname()[1])

    async def start(self) -> None:
        self._server = await asyncio.start_server(
            self._handle_request,
            host=self._config.http_bind_host,
            port=self._config.http_port,
        )
        logger.info(
            "HTTP health/metrics listener ready on %s:%d (/healthz, /metrics)",
            self._config.http_bind_host,
            self.bound_port,
        )

    async def stop(self) -> None:
        if self._server is not None:
            self._server.close()
            await self._server.wait_closed()
            self._server = None

    async def _write_response(
        self,
        writer: asyncio.StreamWriter,
        status: str,
        content_type: str,
        body: bytes,
    ) -> None:
        header = (
            f"HTTP/1.1 {status}\r\n"
            f"Content-Type: {content_type}\r\n"
            f"Content-Length: {len(body)}\r\n"
            f"Connection: close\r\n"
            f"\r\n"
        ).encode("ascii")
        writer.write(header + body)
        await writer.drain()

    async def _handle_request(
        self,
        reader: asyncio.StreamReader,
        writer: asyncio.StreamWriter,
    ) -> None:
        try:
            request_line = await asyncio.wait_for(reader.readline(), timeout=5)
            if not request_line:
                return
            # Drain remaining headers up to CRLFCRLF (bounded)
            for _ in range(64):
                hdr = await asyncio.wait_for(reader.readline(), timeout=5)
                if hdr in (b"\r\n", b"\n", b""):
                    break

            parts = request_line.decode("latin-1", errors="replace").strip().split()
            if len(parts) < 2:
                await self._write_response(writer, "400 Bad Request", "text/plain", b"Bad Request\n")
                return

            method, raw_path = parts[0].upper(), parts[1]
            path = raw_path.split("?", 1)[0]

            if method not in ("GET", "HEAD"):
                await self._write_response(
                    writer, "405 Method Not Allowed", "text/plain", b"Method Not Allowed\n"
                )
                return

            if path == "/healthz":
                payload = {
                    "status": "ok",
                    "provider": self._config.provider,
                    "configured": self._config.is_configured,
                    "warnings": list(self._config.warnings),
                }
                body = json.dumps(payload).encode("utf-8") if method == "GET" else b""
                await self._write_response(writer, "200 OK", "application/json", body)
            elif path == "/metrics":
                body = (
                    self._metrics.render_prometheus().encode("utf-8")
                    if method == "GET"
                    else b""
                )
                await self._write_response(
                    writer,
                    "200 OK",
                    "text/plain; version=0.0.4; charset=utf-8",
                    body,
                )
            else:
                await self._write_response(writer, "404 Not Found", "text/plain", b"Not Found\n")
        except (asyncio.TimeoutError, ConnectionResetError, BrokenPipeError):
            pass
        finally:
            try:
                writer.close()
                await writer.wait_closed()
            except Exception:
                pass
