"""Brevo Transactional Email REST API v3 provider (POST /v3/smtp/email)."""

from __future__ import annotations

import json
import logging
import ssl
import time
import urllib.error
import urllib.request
from typing import Any

from mail_relay.config import MailRelayConfig, is_placeholder
from mail_relay.mime_parser import ParsedEmail
from mail_relay.providers.base import DeliveryResult, EmailProvider, ProviderError

logger = logging.getLogger("mail_relay.providers.brevo")


def _sanitize_error_body(raw: bytes) -> str:
    text = raw.decode("utf-8", errors="replace").replace("\r", " ").replace("\n", " ").strip()
    if len(text) > 400:
        return text[:400] + "..."
    return text


class BrevoApiProvider(EmailProvider):
    """Delivers emails over HTTPS using Brevo's Transactional Email API v3."""

    name = "brevo"

    def __init__(self, config: MailRelayConfig) -> None:
        self._config = config
        self._ssl_context = ssl.create_default_context()

    def build_payload(self, email: ParsedEmail) -> dict[str, Any]:
        if not email.sender.email:
            raise ProviderError(
                "Missing sender address (configure MAIL_SENDER_ADDRESS or ZITADEL sender)",
                temporary=False,
            )
        if not email.to:
            raise ProviderError("Email has no recipients", temporary=False)

        payload: dict[str, Any] = {
            "sender": email.sender.to_brevo_dict(),
            "to": [addr.to_brevo_dict() for addr in email.to],
            "subject": email.subject or "(no subject)",
        }

        if email.cc:
            payload["cc"] = [addr.to_brevo_dict() for addr in email.cc]
        if email.bcc:
            payload["bcc"] = [addr.to_brevo_dict() for addr in email.bcc]
        if email.reply_to:
            payload["replyTo"] = email.reply_to.to_brevo_dict()

        if email.html_content:
            payload["htmlContent"] = email.html_content
        if email.text_content:
            payload["textContent"] = email.text_content
        if not email.html_content and not email.text_content:
            payload["textContent"] = " "

        if email.attachments:
            payload["attachment"] = [
                {"name": att.name, "content": att.content_base64}
                for att in email.attachments
            ]

        if self._config.brevo_tags:
            payload["tags"] = list(self._config.brevo_tags)

        return payload

    def send(self, email: ParsedEmail) -> DeliveryResult:
        if is_placeholder(self._config.brevo_api_key):
            raise ProviderError(
                "BREVO_API_KEY is not configured (still empty or placeholder)",
                temporary=True,
            )

        payload = self.build_payload(email)
        body_bytes = json.dumps(payload, ensure_ascii=False).encode("utf-8")

        headers = {
            "accept": "application/json",
            "content-type": "application/json",
            "api-key": self._config.brevo_api_key,
            "user-agent": "ewapp-mail-relay/1.0",
        }
        if self._config.brevo_sandbox:
            headers["X-Sib-Sandbox"] = "drop"

        attempts = max(1, self._config.retry_attempts)
        last_error: ProviderError | None = None

        for attempt in range(1, attempts + 1):
            req = urllib.request.Request(
                self._config.brevo_api_url,
                data=body_bytes,
                headers=headers,
                method="POST",
            )
            try:
                with urllib.request.urlopen(
                    req,
                    timeout=self._config.timeout_seconds,
                    context=self._ssl_context
                    if self._config.brevo_api_url.startswith("https://")
                    else None,
                ) as resp:
                    resp_body = resp.read()
                    message_id = ""
                    if resp_body:
                        try:
                            parsed = json.loads(resp_body.decode("utf-8", errors="replace"))
                            if isinstance(parsed, dict):
                                message_id = str(parsed.get("messageId", ""))
                        except json.JSONDecodeError:
                            pass
                    return DeliveryResult(
                        provider=self.name,
                        message_id=message_id,
                        detail=f"HTTP {resp.status}",
                    )
            except urllib.error.HTTPError as exc:
                err_snippet = _sanitize_error_body(exc.read() if exc.fp else b"")
                status = exc.code
                is_temp = status == 429 or status >= 500
                last_error = ProviderError(
                    f"Brevo API returned HTTP {status}: {err_snippet}",
                    temporary=is_temp,
                )
                if not is_temp:
                    raise last_error from exc
            except (urllib.error.URLError, TimeoutError, OSError) as exc:
                last_error = ProviderError(
                    f"Brevo API network error: {exc}",
                    temporary=True,
                )

            if attempt < attempts:
                backoff = min(0.5 * (2 ** (attempt - 1)), 4.0)
                logger.warning(
                    "Transient Brevo API error on attempt %d/%d; retrying in %.1fs: %s",
                    attempt,
                    attempts,
                    backoff,
                    last_error,
                )
                time.sleep(backoff)

        assert last_error is not None
        raise last_error
