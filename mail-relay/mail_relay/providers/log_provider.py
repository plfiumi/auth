"""Development/debug log-only email provider."""

from __future__ import annotations

import logging
import uuid

from mail_relay.config import MailRelayConfig
from mail_relay.mime_parser import ParsedEmail
from mail_relay.providers.base import DeliveryResult, EmailProvider

logger = logging.getLogger("mail_relay.providers.log")


class LogEmailProvider(EmailProvider):
    """Logs outgoing email metadata without delivering externally."""

    name = "log"

    def __init__(self, config: MailRelayConfig) -> None:
        self._config = config

    def send(self, email: ParsedEmail) -> DeliveryResult:
        msg_id = f"<log-{uuid.uuid4().hex}@mail-relay.local>"
        logger.info(
            "LOG_MAIL_DELIVERY id=%s from=%s to=%s cc=%s bcc_count=%d subject=%r html_len=%d text_len=%d attachments=%d",
            msg_id,
            email.sender.email,
            [a.email for a in email.to],
            [a.email for a in email.cc],
            len(email.bcc),
            email.subject,
            len(email.html_content),
            len(email.text_content),
            len(email.attachments),
        )
        if self._config.log_body:
            body_preview = email.text_content or email.html_content
            logger.info("LOG_MAIL_BODY id=%s body=%s", msg_id, body_preview)
        return DeliveryResult(provider=self.name, message_id=msg_id, detail="logged")
