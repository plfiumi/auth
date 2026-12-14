"""Typed configuration loader for eWapp mail-relay."""

from __future__ import annotations

import os
from dataclasses import dataclass, field
from typing import Mapping

SUPPORTED_PROVIDERS = ("brevo", "brevo-smtp", "smtp", "log")
SUPPORTED_SSL_MODES = ("auto", "starttls", "ssl", "none")

PLACEHOLDER_PREFIXES = (
    "REPLACE_WITH_",
    "your_",
    "YOUR_",
    "changeme",
    "CHANGEME",
)


class ConfigError(ValueError):
    """Raised when mail-relay configuration is invalid."""


def _parse_bool(raw: str | None, default: bool = False) -> bool:
    if raw is None or raw.strip() == "":
        return default
    val = raw.strip().lower()
    if val in ("1", "true", "yes", "on"):
        return True
    if val in ("0", "false", "no", "off"):
        return False
    raise ConfigError(f"Invalid boolean value: {raw!r}")


def _parse_int(raw: str | None, default: int, *, min_value: int = 0) -> int:
    if raw is None or raw.strip() == "":
        return default
    try:
        parsed = int(raw.strip())
    except ValueError as exc:
        raise ConfigError(f"Invalid integer value: {raw!r}") from exc
    if parsed < min_value:
        raise ConfigError(f"Integer value {parsed} must be >= {min_value}")
    return parsed


def _parse_csv(raw: str | None) -> tuple[str, ...]:
    if not raw:
        return ()
    items = [item.strip() for item in raw.split(",")]
    return tuple(item for item in items if item)


def is_placeholder(value: str) -> bool:
    """Return True if a credential value is empty or looks like an example placeholder."""
    cleaned = value.strip()
    if not cleaned:
        return True
    return any(cleaned.startswith(prefix) for prefix in PLACEHOLDER_PREFIXES)


def parse_host_port(host_port: str, *, default_port: int) -> tuple[str, int]:
    """Parse 'host:port', '[ipv6]:port', or 'host' into (host, port)."""
    raw = host_port.strip()
    if not raw:
        raise ConfigError("SMTP host must not be empty")

    if raw.startswith("["):
        end_bracket = raw.find("]")
        if end_bracket == -1:
            raise ConfigError(f"Malformed IPv6 host: {host_port!r}")
        host = raw[1:end_bracket].strip()
        rest = raw[end_bracket + 1 :].strip()
        if not rest:
            return host, default_port
        if not rest.startswith(":"):
            raise ConfigError(f"Malformed IPv6 host:port: {host_port!r}")
        port_str = rest[1:]
    elif ":" in raw:
        host, port_str = raw.rsplit(":", 1)
        host = host.strip()
    else:
        return raw, default_port

    if not host:
        raise ConfigError(f"Missing hostname in {host_port!r}")
    try:
        port = int(port_str)
    except ValueError as exc:
        raise ConfigError(f"Invalid port in {host_port!r}") from exc
    if not (1 <= port <= 65535):
        raise ConfigError(f"Port out of range (1-65535) in {host_port!r}")
    return host, port


@dataclass(frozen=True)
class MailRelayConfig:
    """Runtime configuration resolved from environment variables."""

    provider: str
    sender_address: str
    sender_name: str
    reply_to: str
    force_sender: bool
    strict_config: bool

    # Relay listener settings
    smtp_bind_host: str = "0.0.0.0"
    smtp_port: int = 2525
    http_bind_host: str = "0.0.0.0"
    http_port: int = 8025
    relay_auth_user: str = ""
    relay_auth_password: str = ""
    timeout_seconds: int = 15
    client_timeout_seconds: int = 30
    retry_attempts: int = 2
    max_message_bytes: int = 10 * 1024 * 1024
    max_connections: int = 64
    log_level: str = "INFO"

    # Brevo API v3 settings
    brevo_api_key: str = ""
    brevo_api_url: str = "https://api.brevo.com/v3/smtp/email"
    brevo_tags: tuple[str, ...] = ()
    brevo_sandbox: bool = False

    # Brevo SMTP settings
    brevo_smtp_host: str = "smtp-relay.brevo.com:587"
    brevo_smtp_user: str = ""
    brevo_smtp_password: str = ""
    brevo_smtp_tls: bool = True

    # Generic SMTP settings
    smtp_host: str = ""
    smtp_user: str = ""
    smtp_password: str = ""
    smtp_tls: bool = True
    smtp_ssl_mode: str = "auto"

    # Log provider settings
    log_body: bool = False

    warnings: tuple[str, ...] = field(default_factory=tuple)

    @property
    def auth_required(self) -> bool:
        return bool(self.relay_auth_user or self.relay_auth_password)

    @property
    def is_configured(self) -> bool:
        return len(self.warnings) == 0

    @classmethod
    def from_env(cls, env: Mapping[str, str] | None = None) -> MailRelayConfig:
        src = os.environ if env is None else env

        def get(key: str, default: str = "") -> str:
            return src.get(key, default).strip()

        provider = (get("MAIL_PROVIDER", "brevo") or "brevo").lower()
        if provider not in SUPPORTED_PROVIDERS:
            supported = ", ".join(SUPPORTED_PROVIDERS)
            raise ConfigError(
                f"Unsupported MAIL_PROVIDER={provider!r}. Supported values: {supported}"
            )

        sender_address = get("MAIL_SENDER_ADDRESS") or get("SMTP_SENDER_ADDRESS")
        sender_name = get("MAIL_SENDER_NAME") or get("SMTP_SENDER_NAME")
        reply_to = get("MAIL_REPLY_TO")
        force_sender = _parse_bool(src.get("MAIL_FORCE_SENDER"), False)
        strict_config = _parse_bool(src.get("MAIL_STRICT_CONFIG"), False)

        smtp_bind_host = get("MAIL_RELAY_BIND_HOST", "0.0.0.0") or "0.0.0.0"
        smtp_port = _parse_int(src.get("MAIL_RELAY_SMTP_PORT"), 2525, min_value=1)
        http_bind_host = get("MAIL_RELAY_HTTP_BIND_HOST", "0.0.0.0") or "0.0.0.0"
        http_port = _parse_int(src.get("MAIL_RELAY_HTTP_PORT"), 8025, min_value=1)

        relay_auth_user = get("MAIL_RELAY_AUTH_USER")
        relay_auth_password = get("MAIL_RELAY_AUTH_PASSWORD")
        if bool(relay_auth_user) != bool(relay_auth_password):
            raise ConfigError(
                "MAIL_RELAY_AUTH_USER and MAIL_RELAY_AUTH_PASSWORD must either both be set or both be empty"
            )

        timeout_seconds = _parse_int(src.get("MAIL_RELAY_TIMEOUT_SECONDS"), 15, min_value=1)
        client_timeout_seconds = _parse_int(
            src.get("MAIL_RELAY_CLIENT_TIMEOUT_SECONDS"), 30, min_value=1
        )
        retry_attempts = _parse_int(src.get("MAIL_RELAY_RETRY_ATTEMPTS"), 2, min_value=1)
        max_message_bytes = _parse_int(
            src.get("MAIL_RELAY_MAX_MESSAGE_BYTES"), 10 * 1024 * 1024, min_value=1024
        )
        max_connections = _parse_int(src.get("MAIL_RELAY_MAX_CONNECTIONS"), 64, min_value=1)
        log_level = (get("MAIL_RELAY_LOG_LEVEL", "INFO") or "INFO").upper()

        brevo_api_key = get("BREVO_API_KEY")
        brevo_api_url = (
            get("BREVO_API_URL", "https://api.brevo.com/v3/smtp/email")
            or "https://api.brevo.com/v3/smtp/email"
        )
        brevo_tags = _parse_csv(src.get("BREVO_TAGS"))
        brevo_sandbox = _parse_bool(src.get("BREVO_SANDBOX"), False)

        brevo_smtp_host = (
            get("BREVO_SMTP_HOST", "smtp-relay.brevo.com:587") or "smtp-relay.brevo.com:587"
        )
        brevo_smtp_user = get("BREVO_SMTP_USER") or get("SMTP_USER")
        brevo_smtp_password = get("BREVO_SMTP_PASSWORD") or get("SMTP_PASSWORD")
        brevo_smtp_tls = _parse_bool(src.get("BREVO_SMTP_TLS"), True)

        smtp_host = get("SMTP_HOST")
        smtp_user = get("SMTP_USER")
        smtp_password = get("SMTP_PASSWORD")
        smtp_tls = _parse_bool(src.get("SMTP_TLS"), True)
        smtp_ssl_mode = (get("SMTP_SSL_MODE", "auto") or "auto").lower()
        if smtp_ssl_mode not in SUPPORTED_SSL_MODES:
            raise ConfigError(
                f"Unsupported SMTP_SSL_MODE={smtp_ssl_mode!r}. Supported: {', '.join(SUPPORTED_SSL_MODES)}"
            )

        log_body = _parse_bool(src.get("MAIL_LOG_BODY"), False)

        warnings: list[str] = []
        if provider == "brevo":
            if is_placeholder(brevo_api_key):
                warnings.append("BREVO_API_KEY is missing or uses an example placeholder")
            if not (
                brevo_api_url.startswith("https://")
                or brevo_api_url.startswith("http://127.0.0.1")
                or brevo_api_url.startswith("http://localhost")
            ):
                raise ConfigError(
                    f"BREVO_API_URL must use https:// (got {brevo_api_url!r})"
                )
        elif provider == "brevo-smtp":
            parse_host_port(brevo_smtp_host, default_port=587)
            if is_placeholder(brevo_smtp_user):
                warnings.append("BREVO_SMTP_USER is missing or uses an example placeholder")
            if is_placeholder(brevo_smtp_password):
                warnings.append("BREVO_SMTP_PASSWORD is missing or uses an example placeholder")
        elif provider == "smtp":
            if not smtp_host:
                warnings.append("SMTP_HOST is empty")
            else:
                parse_host_port(smtp_host, default_port=587 if smtp_tls else 25)
            if smtp_tls and (is_placeholder(smtp_user) or is_placeholder(smtp_password)):
                warnings.append(
                    "SMTP_USER or SMTP_PASSWORD is missing or uses an example placeholder"
                )

        if provider != "log" and is_placeholder(sender_address):
            warnings.append("MAIL_SENDER_ADDRESS is empty or uses a placeholder")

        if strict_config and warnings:
            raise ConfigError(
                "MAIL_STRICT_CONFIG=true and configuration is incomplete: "
                + "; ".join(warnings)
            )

        return cls(
            provider=provider,
            sender_address=sender_address,
            sender_name=sender_name,
            reply_to=reply_to,
            force_sender=force_sender,
            strict_config=strict_config,
            smtp_bind_host=smtp_bind_host,
            smtp_port=smtp_port,
            http_bind_host=http_bind_host,
            http_port=http_port,
            relay_auth_user=relay_auth_user,
            relay_auth_password=relay_auth_password,
            timeout_seconds=timeout_seconds,
            client_timeout_seconds=client_timeout_seconds,
            retry_attempts=retry_attempts,
            max_message_bytes=max_message_bytes,
            max_connections=max_connections,
            log_level=log_level,
            brevo_api_key=brevo_api_key,
            brevo_api_url=brevo_api_url,
            brevo_tags=brevo_tags,
            brevo_sandbox=brevo_sandbox,
            brevo_smtp_host=brevo_smtp_host,
            brevo_smtp_user=brevo_smtp_user,
            brevo_smtp_password=brevo_smtp_password,
            brevo_smtp_tls=brevo_smtp_tls,
            smtp_host=smtp_host,
            smtp_user=smtp_user,
            smtp_password=smtp_password,
            smtp_tls=smtp_tls,
            smtp_ssl_mode=smtp_ssl_mode,
            log_body=log_body,
            warnings=tuple(warnings),
        )
