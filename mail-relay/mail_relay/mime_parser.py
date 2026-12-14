"""RFC 5322 / MIME email parser for incoming ZITADEL SMTP messages."""

from __future__ import annotations

import base64
from dataclasses import dataclass
from email import policy
from email.message import EmailMessage as StdEmailMessage
from email.parser import BytesParser
from email.utils import formataddr, getaddresses, parseaddr


@dataclass(frozen=True)
class EmailAddress:
    email: str
    name: str = ""

    def to_brevo_dict(self) -> dict[str, str]:
        data = {"email": self.email}
        if self.name:
            data["name"] = self.name
        return data


@dataclass(frozen=True)
class EmailAttachment:
    name: str
    content_base64: str
    content_type: str = "application/octet-stream"


@dataclass(frozen=True)
class ParsedEmail:
    sender: EmailAddress
    to: tuple[EmailAddress, ...]
    cc: tuple[EmailAddress, ...]
    bcc: tuple[EmailAddress, ...]
    reply_to: EmailAddress | None
    subject: str
    html_content: str
    text_content: str
    attachments: tuple[EmailAttachment, ...]
    envelope_from: str
    envelope_to: tuple[str, ...]
    raw_bytes: bytes


def _parse_address_list(values: list[str]) -> list[EmailAddress]:
    result: list[EmailAddress] = []
    seen: set[str] = set()
    for name, addr in getaddresses(values):
        cleaned = addr.strip()
        if not cleaned:
            continue
        key = cleaned.lower()
        if key in seen:
            continue
        seen.add(key)
        result.append(EmailAddress(email=cleaned, name=name.strip()))
    return result


def _decode_part_text(part: StdEmailMessage) -> str:
    try:
        content = part.get_content()
        if isinstance(content, str):
            return content
        if isinstance(content, bytes):
            charset = part.get_content_charset() or "utf-8"
            return content.decode(charset, errors="replace")
    except Exception:
        payload = part.get_payload(decode=True)
        if isinstance(payload, bytes):
            charset = part.get_content_charset() or "utf-8"
            return payload.decode(charset, errors="replace")
        if isinstance(payload, str):
            return payload
    return ""


def parse_smtp_message(
    raw_bytes: bytes,
    *,
    envelope_from: str,
    envelope_to: list[str] | tuple[str, ...],
    default_sender_address: str = "",
    default_sender_name: str = "",
    default_reply_to: str = "",
    force_sender: bool = False,
) -> ParsedEmail:
    """Parse raw SMTP DATA bytes + envelope into a normalized ParsedEmail."""
    msg = BytesParser(policy=policy.default).parsebytes(raw_bytes)

    # Resolve sender (From header vs SMTP envelope vs config fallback/override)
    from_name, from_addr = parseaddr(str(msg.get("From", "") or ""))
    from_name = from_name.strip()
    from_addr = from_addr.strip()
    env_from = envelope_from.strip()

    if force_sender and default_sender_address:
        sender = EmailAddress(
            email=default_sender_address,
            name=default_sender_name or from_name,
        )
    else:
        resolved_email = from_addr or env_from or default_sender_address
        resolved_name = from_name or default_sender_name
        sender = EmailAddress(email=resolved_email, name=resolved_name)

    # Resolve Reply-To
    reply_name, reply_addr = parseaddr(str(msg.get("Reply-To", "") or ""))
    reply_addr = reply_addr.strip()
    reply_name = reply_name.strip()
    if reply_addr:
        reply_to: EmailAddress | None = EmailAddress(email=reply_addr, name=reply_name)
    elif default_reply_to:
        reply_to = EmailAddress(email=default_reply_to)
    else:
        reply_to = None

    # Resolve To / Cc / Bcc reconciling headers with SMTP envelope RCPT TO
    to_list = _parse_address_list([str(v) for v in msg.get_all("To", [])])
    cc_list = _parse_address_list([str(v) for v in msg.get_all("Cc", [])])
    header_bcc = _parse_address_list([str(v) for v in msg.get_all("Bcc", [])])

    norm_env_to: list[str] = []
    seen_env: set[str] = set()
    for rcpt in envelope_to:
        _, addr = parseaddr(rcpt)
        cleaned = (addr or rcpt).strip()
        if cleaned and cleaned.lower() not in seen_env:
            seen_env.add(cleaned.lower())
            norm_env_to.append(cleaned)

    known_visible = {a.email.lower() for a in to_list} | {a.email.lower() for a in cc_list}
    bcc_list = list(header_bcc)
    known_bcc = {a.email.lower() for a in bcc_list}

    if not to_list and norm_env_to:
        to_list = [EmailAddress(email=addr) for addr in norm_env_to]
        known_visible = {a.email.lower() for a in to_list} | {a.email.lower() for a in cc_list}

    for addr in norm_env_to:
        low = addr.lower()
        if low not in known_visible and low not in known_bcc:
            bcc_list.append(EmailAddress(email=addr))
            known_bcc.add(low)

    subject = str(msg.get("Subject", "") or "").strip()

    html_parts: list[str] = []
    text_parts: list[str] = []
    attachments: list[EmailAttachment] = []

    if msg.is_multipart():
        for part in msg.walk():
            if part.is_multipart():
                continue
            disposition = (part.get_content_disposition() or "").lower()
            filename = part.get_filename()
            content_type = (part.get_content_type() or "application/octet-stream").lower()

            if disposition == "attachment" or filename:
                payload = part.get_payload(decode=True) or b""
                attachments.append(
                    EmailAttachment(
                        name=filename or "attachment.bin",
                        content_base64=base64.b64encode(payload).decode("ascii"),
                        content_type=content_type,
                    )
                )
            elif content_type == "text/html":
                html_parts.append(_decode_part_text(part))
            elif content_type == "text/plain":
                text_parts.append(_decode_part_text(part))
    else:
        content_type = (msg.get_content_type() or "text/plain").lower()
        body = _decode_part_text(msg)
        if content_type == "text/html":
            html_parts.append(body)
        else:
            text_parts.append(body)

    # Optionally rewrite raw bytes headers when force_sender is enabled for SMTP relay forwarding
    effective_raw = raw_bytes
    if force_sender and default_sender_address:
        rewritten = BytesParser(policy=policy.SMTP).parsebytes(raw_bytes)
        if "From" in rewritten:
            del rewritten["From"]
        rewritten["From"] = formataddr((sender.name, sender.email))
        if "Return-Path" in rewritten:
            del rewritten["Return-Path"]
        if reply_to and "Reply-To" not in rewritten:
            rewritten["Reply-To"] = formataddr((reply_to.name, reply_to.email))
        effective_raw = rewritten.as_bytes()

    return ParsedEmail(
        sender=sender,
        to=tuple(to_list),
        cc=tuple(cc_list),
        bcc=tuple(bcc_list),
        reply_to=reply_to,
        subject=subject,
        html_content="\n".join(html_parts).strip(),
        text_content="\n".join(text_parts).strip(),
        attachments=tuple(attachments),
        envelope_from=sender.email if (force_sender and default_sender_address) else (env_from or sender.email),
        envelope_to=tuple(norm_env_to) if norm_env_to else tuple(a.email for a in (*to_list, *cc_list, *bcc_list)),
        raw_bytes=effective_raw,
    )
