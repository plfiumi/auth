"""Email provider factory."""

from __future__ import annotations

from mail_relay.config import ConfigError, MailRelayConfig
from mail_relay.providers.base import DeliveryResult, EmailProvider, ProviderError
from mail_relay.providers.brevo_api import BrevoApiProvider
from mail_relay.providers.log_provider import LogEmailProvider
from mail_relay.providers.smtp_relay import SmtpRelayProvider

__all__ = [
    "BrevoApiProvider",
    "DeliveryResult",
    "EmailProvider",
    "LogEmailProvider",
    "ProviderError",
    "SmtpRelayProvider",
    "build_provider",
]


def build_provider(config: MailRelayConfig) -> EmailProvider:
    """Instantiate the configured email delivery backend."""
    if config.provider == "brevo":
        return BrevoApiProvider(config)
    if config.provider == "brevo-smtp":
        return SmtpRelayProvider(
            config,
            provider_name="brevo-smtp",
            host_port=config.brevo_smtp_host,
            user=config.brevo_smtp_user,
            password=config.brevo_smtp_password,
            tls=config.brevo_smtp_tls,
            ssl_mode="auto",
        )
    if config.provider == "smtp":
        return SmtpRelayProvider(
            config,
            provider_name="smtp",
            host_port=config.smtp_host,
            user=config.smtp_user,
            password=config.smtp_password,
            tls=config.smtp_tls,
            ssl_mode=config.smtp_ssl_mode,
        )
    if config.provider == "log":
        return LogEmailProvider(config)
    raise ConfigError(f"Unsupported mail provider: {config.provider!r}")
