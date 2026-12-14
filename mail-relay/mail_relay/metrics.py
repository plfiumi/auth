"""Thread-safe Prometheus metrics collector for eWapp mail-relay."""

from __future__ import annotations

import threading
from collections import defaultdict


def _escape_label(value: str) -> str:
    return value.replace("\\", "\\\\").replace("\n", "\\n").replace('"', '\\"')


class RelayMetrics:
    """In-memory counters and gauges exported in Prometheus text format."""

    def __init__(self, provider: str, configured: bool) -> None:
        self._lock = threading.Lock()
        self._provider = provider
        self._configured = configured
        self._active_connections = 0
        self._messages_total: dict[tuple[str, str], int] = defaultdict(int)
        self._duration_sum: dict[str, float] = defaultdict(float)
        self._duration_count: dict[str, int] = defaultdict(int)
        self._auth_failures_total = 0

    def inc_connections(self) -> None:
        with self._lock:
            self._active_connections += 1

    def dec_connections(self) -> None:
        with self._lock:
            self._active_connections = max(0, self._active_connections - 1)

    def inc_auth_failure(self) -> None:
        with self._lock:
            self._auth_failures_total += 1

    def record_delivery(self, provider: str, status: str, duration_seconds: float) -> None:
        with self._lock:
            self._messages_total[(provider, status)] += 1
            self._duration_sum[provider] += max(0.0, duration_seconds)
            self._duration_count[provider] += 1

    def render_prometheus(self) -> str:
        with self._lock:
            p = _escape_label(self._provider)
            lines = [
                "# HELP ewapp_mail_relay_up Mail relay process availability (1 = up).",
                "# TYPE ewapp_mail_relay_up gauge",
                "ewapp_mail_relay_up 1",
                "# HELP ewapp_mail_relay_provider_info Active email provider selected via MAIL_PROVIDER.",
                "# TYPE ewapp_mail_relay_provider_info gauge",
                f'ewapp_mail_relay_provider_info{{provider="{p}"}} 1',
                "# HELP ewapp_mail_relay_configured Whether the active email provider has complete non-placeholder configuration.",
                "# TYPE ewapp_mail_relay_configured gauge",
                f'ewapp_mail_relay_configured{{provider="{p}"}} {1 if self._configured else 0}',
                "# HELP ewapp_mail_relay_active_connections Current number of active SMTP client connections.",
                "# TYPE ewapp_mail_relay_active_connections gauge",
                f"ewapp_mail_relay_active_connections {self._active_connections}",
                "# HELP ewapp_mail_relay_auth_failures_total Total rejected SMTP AUTH attempts.",
                "# TYPE ewapp_mail_relay_auth_failures_total counter",
                f"ewapp_mail_relay_auth_failures_total {self._auth_failures_total}",
                "# HELP ewapp_mail_relay_messages_total Total messages processed by provider and outcome.",
                "# TYPE ewapp_mail_relay_messages_total counter",
            ]
            # Always emit zero-initialized series for the active provider so PromQL rate() works cleanly.
            for status in ("sent", "temp_error", "perm_error"):
                count = self._messages_total.get((self._provider, status), 0)
                lines.append(
                    f'ewapp_mail_relay_messages_total{{provider="{p}",status="{status}"}} {count}'
                )
            for (prov, status), count in sorted(self._messages_total.items()):
                if prov == self._provider and status in ("sent", "temp_error", "perm_error"):
                    continue
                lines.append(
                    f'ewapp_mail_relay_messages_total{{provider="{_escape_label(prov)}",status="{_escape_label(status)}"}} {count}'
                )

            lines.extend(
                [
                    "# HELP ewapp_mail_relay_delivery_duration_seconds_sum Total upstream delivery latency in seconds.",
                    "# TYPE ewapp_mail_relay_delivery_duration_seconds_sum counter",
                    f'ewapp_mail_relay_delivery_duration_seconds_sum{{provider="{p}"}} {self._duration_sum.get(self._provider, 0.0):.6f}',
                    "# HELP ewapp_mail_relay_delivery_duration_seconds_count Total upstream delivery attempts timed.",
                    "# TYPE ewapp_mail_relay_delivery_duration_seconds_count counter",
                    f'ewapp_mail_relay_delivery_duration_seconds_count{{provider="{p}"}} {self._duration_count.get(self._provider, 0)}',
                ]
            )
            return "\n".join(lines) + "\n"
