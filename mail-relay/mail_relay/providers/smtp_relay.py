"""Upstream SMTP relay provider (supports both 'brevo-smtp' preset and generic 'smtp')."""

from __future__ import annotations

import logging
import smtplib
import ssl
import time

from mail_relay.config import MailRelayConfig, is_placeholder, parse_host_port
from mail_relay.mime_parser import ParsedEmail
from mail_relay.providers.base import DeliveryResult, EmailProvider, ProviderError

logger = logging.getLogger("mail_relay.providers.smtp")


class SmtpRelayProvider(EmailProvider):
    """Forwards emails to an upstream SMTP server (Brevo SMTP, Gmail, SES, Mailgun, etc.)."""

    def __init__(
        self,
        config: MailRelayConfig,
        *,
        provider_name: str,
        host_port: str,
        user: str,
        password: str,
        tls: bool,
        ssl_mode: str = "auto",
    ) -> None:
        self.name = provider_name
        self._config = config
        self._host_port = host_port
        self._user = user
        self._password = password
        self._tls = tls
        self._ssl_mode = ssl_mode
        self._ssl_context = ssl.create_default_context()

    def _effective_tls_mode(self, port: int) -> str:
        if not self._tls or self._ssl_mode == "none":
            return "none"
        if self._ssl_mode in ("ssl", "starttls"):
            return self._ssl_mode
        return "ssl" if port == 465 else "starttls"

    def _deliver_once(self, email: ParsedEmail, host: str, port: int, tls_mode: str) -> None:
        timeout = self._config.timeout_seconds
        if tls_mode == "ssl":
            client: smtplib.SMTP = smtplib.SMTP_SSL(
                host=host,
                port=port,
                timeout=timeout,
                context=self._ssl_context,
            )
        else:
            client = smtplib.SMTP(host=host, port=port, timeout=timeout)

        try:
            client.ehlo()
            if tls_mode == "starttls":
                client.starttls(context=self._ssl_context)
                client.ehlo()
            if self._user:
                client.login(self._user, self._password)
            client.sendmail(
                email.envelope_from or email.sender.email,
                list(email.envelope_to),
                email.raw_bytes,
            )
        finally:
            try:
                client.quit()
            except Exception:
                try:
                    client.close()
                except Exception:
                    pass

    def send(self, email: ParsedEmail) -> DeliveryResult:
        if not self._host_port:
            raise ProviderError(
                f"Upstream SMTP host is not configured for provider '{self.name}'",
                temporary=True,
            )
        if not email.envelope_to:
            raise ProviderError("Email has no recipients", temporary=False)

        host, port = parse_host_port(
            self._host_port,
            default_port=587 if self._tls else 25,
        )
        tls_mode = self._effective_tls_mode(port)

        if tls_mode != "none" and (is_placeholder(self._user) or is_placeholder(self._password)):
            if self.name == "brevo-smtp" or self._user.startswith(("your_", "REPLACE_WITH_")):
                raise ProviderError(
                    f"SMTP credentials are missing or placeholder for provider '{self.name}' ({host}:{port})",
                    temporary=True,
                )

        attempts = max(1, self._config.retry_attempts)
        last_error: ProviderError | None = None

        for attempt in range(1, attempts + 1):
            try:
                self._deliver_once(email, host, port, tls_mode)
                return DeliveryResult(
                    provider=self.name,
                    detail=f"smtp://{host}:{port} ({tls_mode})",
                )
            except smtplib.SMTPAuthenticationError as exc:
                raise ProviderError(
                    f"Upstream SMTP authentication failed ({host}:{port}): {exc.smtp_code}",
                    temporary=False,
                ) from exc
            except smtplib.SMTPResponseException as exc:
                is_temp = 400 <= exc.smtp_code < 500
                last_error = ProviderError(
                    f"Upstream SMTP error ({host}:{port}): {exc.smtp_code} {exc.smtp_error!r}",
                    temporary=is_temp,
                )
                if not is_temp:
                    raise last_error from exc
            except smtplib.SMTPRecipientsRefused as exc:
                codes = [code for code, _ in exc.recipients.values()]
                is_temp = bool(codes) and all(400 <= c < 500 for c in codes)
                last_error = ProviderError(
                    f"Upstream SMTP recipients refused ({host}:{port}): {codes}",
                    temporary=is_temp,
                )
                if not is_temp:
                    raise last_error from exc
            except (smtplib.SMTPException, TimeoutError, OSError) as exc:
                last_error = ProviderError(
                    f"Upstream SMTP transport error ({host}:{port}): {exc}",
                    temporary=True,
                )

            if attempt < attempts:
                backoff = min(0.5 * (2 ** (attempt - 1)), 4.0)
                logger.warning(
                    "Transient SMTP error (%s) on attempt %d/%d; retrying in %.1fs: %s",
                    self.name,
                    attempt,
                    attempts,
                    backoff,
                    last_error,
                )
                time.sleep(backoff)

        assert last_error is not None
        raise last_error
