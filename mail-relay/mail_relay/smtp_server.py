"""Lightweight RFC 5321 asyncio SMTP server for internal ZITADEL mail delivery."""

from __future__ import annotations

import asyncio
import base64
import hmac
import logging
import re
import time

from mail_relay.config import MailRelayConfig
from mail_relay.metrics import RelayMetrics
from mail_relay.mime_parser import parse_smtp_message
from mail_relay.providers.base import EmailProvider, ProviderError

logger = logging.getLogger("mail_relay.smtp")

_MAX_COMMAND_LINE_BYTES = 4096
_MAX_RECIPIENTS = 100
_ANGLE_ADDR_RE = re.compile(r"^<([^<>]*)>(?:\s+.*)?$")


def _extract_envelope_address(arg: str, *, allow_empty: bool = False) -> str | None:
    cleaned = arg.strip()
    match = _ANGLE_ADDR_RE.match(cleaned)
    if match:
        addr = match.group(1).strip()
        if not addr and not allow_empty:
            return None
        return addr
    # Fallback for clients omitting angle brackets (e.g. MAIL FROM:user@domain)
    token = cleaned.split()[0] if cleaned else ""
    if not token:
        return "" if allow_empty else None
    return token


def _decode_auth_plain(b64_token: str) -> tuple[str, str] | None:
    try:
        raw = base64.b64decode(b64_token.strip(), validate=True)
    except Exception:
        return None
    parts = raw.split(b"\x00")
    if len(parts) != 3:
        return None
    try:
        user = parts[1].decode("utf-8")
        password = parts[2].decode("utf-8")
    except UnicodeDecodeError:
        return None
    return user, password


class SmtpRelayServer:
    """Asyncio SMTP listener accepting internal emails and dispatching via EmailProvider."""

    def __init__(
        self,
        config: MailRelayConfig,
        provider: EmailProvider,
        metrics: RelayMetrics,
    ) -> None:
        self._config = config
        self._provider = provider
        self._metrics = metrics
        self._semaphore = asyncio.Semaphore(config.max_connections)
        self._server: asyncio.AbstractServer | None = None

    @property
    def bound_port(self) -> int:
        if not self._server or not self._server.sockets:
            return self._config.smtp_port
        return int(self._server.sockets[0].getsockname()[1])

    async def start(self) -> None:
        self._server = await asyncio.start_server(
            self._handle_client_guarded,
            host=self._config.smtp_bind_host,
            port=self._config.smtp_port,
            limit=max(65536, min(self._config.max_message_bytes, 1024 * 1024)),
        )
        logger.info(
            "SMTP listener ready on %s:%d (provider=%s, auth_required=%s)",
            self._config.smtp_bind_host,
            self.bound_port,
            self._config.provider,
            self._config.auth_required,
        )

    async def stop(self) -> None:
        if self._server is not None:
            self._server.close()
            await self._server.wait_closed()
            self._server = None

    async def _send_line(self, writer: asyncio.StreamWriter, line: str) -> None:
        writer.write((line + "\r\n").encode("ascii", errors="replace"))
        await writer.drain()

    async def _read_command_line(self, reader: asyncio.StreamReader) -> str | None:
        try:
            raw = await asyncio.wait_for(
                reader.readline(),
                timeout=self._config.client_timeout_seconds,
            )
        except asyncio.TimeoutError:
            raise
        except asyncio.LimitOverrunError:
            return None
        if not raw:
            return None
        if len(raw) > _MAX_COMMAND_LINE_BYTES:
            return None
        return raw.decode("utf-8", errors="replace").rstrip("\r\n")

    async def _read_data_block(self, reader: asyncio.StreamReader) -> bytes | None:
        """Read SMTP DATA payload until <CRLF>.<CRLF> with RFC 5321 dot-unstuffing."""
        chunks: list[bytes] = []
        total_bytes = 0
        oversized = False
        buf = bytearray()

        while True:
            while True:
                nl_idx = buf.find(b"\n")
                if nl_idx == -1:
                    break
                line = bytes(buf[: nl_idx + 1])
                del buf[: nl_idx + 1]

                stripped = line.rstrip(b"\r\n")
                if stripped == b".":
                    if oversized:
                        return None
                    return b"".join(chunks)

                if line.startswith(b".."):
                    line = line[1:]

                total_bytes += len(line)
                if total_bytes > self._config.max_message_bytes:
                    oversized = True
                elif not oversized:
                    chunks.append(line)

            data = await asyncio.wait_for(
                reader.read(65536),
                timeout=self._config.client_timeout_seconds,
            )
            if not data:
                raise EOFError("Client disconnected during DATA transfer")
            buf.extend(data)
            if len(buf) > self._config.max_message_bytes + 65536:
                oversized = True
                # Keep only tail needed to detect terminating line while draining
                del buf[:-16]

    def _verify_credentials(self, user: str, password: str) -> bool:
        if not self._config.auth_required:
            return True
        user_ok = hmac.compare_digest(user, self._config.relay_auth_user)
        pass_ok = hmac.compare_digest(password, self._config.relay_auth_password)
        return user_ok and pass_ok

    async def _handle_auth(
        self,
        args: str,
        reader: asyncio.StreamReader,
        writer: asyncio.StreamWriter,
    ) -> bool:
        parts = args.strip().split(None, 1)
        if not parts:
            await self._send_line(writer, "501 5.5.4 Syntax: AUTH mechanism [initial-response]")
            return False

        mechanism = parts[0].upper()
        initial = parts[1].strip() if len(parts) > 1 else ""

        if mechanism == "PLAIN":
            if not initial:
                await self._send_line(writer, "334 ")
                resp = await self._read_command_line(reader)
                if resp is None:
                    return False
                initial = resp
            decoded = _decode_auth_plain(initial)
            if decoded is None:
                self._metrics.inc_auth_failure()
                await self._send_line(writer, "501 5.5.2 Invalid AUTH PLAIN payload")
                return False
            user, password = decoded
            if self._verify_credentials(user, password):
                await self._send_line(writer, "235 2.7.0 Authentication successful")
                return True
            self._metrics.inc_auth_failure()
            await self._send_line(writer, "535 5.7.8 Authentication credentials invalid")
            return False

        if mechanism == "LOGIN":
            if initial:
                user_b64 = initial
            else:
                await self._send_line(writer, "334 VXNlcm5hbWU6")  # Username:
                resp = await self._read_command_line(reader)
                if resp is None:
                    return False
                user_b64 = resp
            await self._send_line(writer, "334 UGFzc3dvcmQ6")  # Password:
            pass_b64 = await self._read_command_line(reader)
            if pass_b64 is None:
                return False
            try:
                user = base64.b64decode(user_b64.strip(), validate=True).decode("utf-8")
                password = base64.b64decode(pass_b64.strip(), validate=True).decode("utf-8")
            except Exception:
                self._metrics.inc_auth_failure()
                await self._send_line(writer, "501 5.5.2 Invalid AUTH LOGIN encoding")
                return False
            if self._verify_credentials(user, password):
                await self._send_line(writer, "235 2.7.0 Authentication successful")
                return True
            self._metrics.inc_auth_failure()
            await self._send_line(writer, "535 5.7.8 Authentication credentials invalid")
            return False

        await self._send_line(writer, "504 5.5.4 Unrecognized authentication type")
        return False

    async def _handle_client_guarded(
        self,
        reader: asyncio.StreamReader,
        writer: asyncio.StreamWriter,
    ) -> None:
        if self._semaphore.locked():
            try:
                await self._send_line(writer, "421 4.7.0 Too many concurrent connections")
            finally:
                writer.close()
                await writer.wait_closed()
            return

        async with self._semaphore:
            self._metrics.inc_connections()
            try:
                await self._handle_client(reader, writer)
            finally:
                self._metrics.dec_connections()
                try:
                    writer.close()
                    await writer.wait_closed()
                except Exception:
                    pass

    async def _handle_client(
        self,
        reader: asyncio.StreamReader,
        writer: asyncio.StreamWriter,
    ) -> None:
        peer = writer.get_extra_info("peername")
        authenticated = not self._config.auth_required
        mail_from: str | None = None
        rcpt_to: list[str] = []

        try:
            await self._send_line(writer, "220 mail-relay.zitadel.internal ESMTP ewapp-mail-relay")

            while True:
                line = await self._read_command_line(reader)
                if line is None:
                    break
                if not line:
                    await self._send_line(writer, "500 5.5.2 Empty command")
                    continue

                parts = line.split(None, 1)
                verb = parts[0].upper()
                arg = parts[1] if len(parts) > 1 else ""

                if verb == "EHLO":
                    await self._send_line(writer, "250-mail-relay.zitadel.internal")
                    await self._send_line(writer, f"250-SIZE {self._config.max_message_bytes}")
                    await self._send_line(writer, "250-8BITMIME")
                    await self._send_line(writer, "250 AUTH PLAIN LOGIN")
                elif verb == "HELO":
                    await self._send_line(writer, "250 mail-relay.zitadel.internal")
                elif verb == "AUTH":
                    if await self._handle_auth(arg, reader, writer):
                        authenticated = True
                elif verb == "NOOP":
                    await self._send_line(writer, "250 2.0.0 OK")
                elif verb == "RSET":
                    mail_from = None
                    rcpt_to = []
                    await self._send_line(writer, "250 2.0.0 Reset OK")
                elif verb == "QUIT":
                    await self._send_line(writer, "221 2.0.0 Bye")
                    break
                elif verb == "MAIL":
                    if not authenticated:
                        await self._send_line(writer, "530 5.7.0 Authentication required")
                        continue
                    if not arg.upper().startswith("FROM:"):
                        await self._send_line(writer, "501 5.5.4 Syntax: MAIL FROM:<address>")
                        continue
                    addr = _extract_envelope_address(arg[5:], allow_empty=True)
                    if addr is None:
                        await self._send_line(writer, "501 5.1.7 Invalid sender address")
                        continue
                    mail_from = addr
                    rcpt_to = []
                    await self._send_line(writer, "250 2.1.0 OK")
                elif verb == "RCPT":
                    if not authenticated:
                        await self._send_line(writer, "530 5.7.0 Authentication required")
                        continue
                    if mail_from is None:
                        await self._send_line(writer, "503 5.5.1 Need MAIL command first")
                        continue
                    if not arg.upper().startswith("TO:"):
                        await self._send_line(writer, "501 5.5.4 Syntax: RCPT TO:<address>")
                        continue
                    if len(rcpt_to) >= _MAX_RECIPIENTS:
                        await self._send_line(writer, "452 4.5.2 Too many recipients")
                        continue
                    addr = _extract_envelope_address(arg[3:], allow_empty=False)
                    if not addr:
                        await self._send_line(writer, "501 5.1.3 Invalid recipient address")
                        continue
                    rcpt_to.append(addr)
                    await self._send_line(writer, "250 2.1.5 OK")
                elif verb == "DATA":
                    if not authenticated:
                        await self._send_line(writer, "530 5.7.0 Authentication required")
                        continue
                    if mail_from is None or not rcpt_to:
                        await self._send_line(writer, "503 5.5.1 Need MAIL and RCPT commands first")
                        continue
                    await self._send_line(writer, "354 End data with <CR><LF>.<CR><LF>")
                    raw_bytes = await self._read_data_block(reader)
                    if raw_bytes is None:
                        mail_from = None
                        rcpt_to = []
                        await self._send_line(writer, "552 5.3.4 Message size exceeds fixed maximum")
                        continue

                    start_ts = time.monotonic()
                    try:
                        parsed = parse_smtp_message(
                            raw_bytes,
                            envelope_from=mail_from,
                            envelope_to=rcpt_to,
                            default_sender_address=self._config.sender_address,
                            default_sender_name=self._config.sender_name,
                            default_reply_to=self._config.reply_to,
                            force_sender=self._config.force_sender,
                        )
                        result = await asyncio.to_thread(self._provider.send, parsed)
                        elapsed = time.monotonic() - start_ts
                        self._metrics.record_delivery(self._provider.name, "sent", elapsed)
                        logger.info(
                            "Delivered email provider=%s id=%s recipients=%d duration=%.3fs detail=%s",
                            result.provider,
                            result.message_id or "-",
                            len(parsed.envelope_to),
                            elapsed,
                            result.detail,
                        )
                        await self._send_line(
                            writer,
                            f"250 2.0.0 OK provider={result.provider}",
                        )
                    except ProviderError as exc:
                        elapsed = time.monotonic() - start_ts
                        status = "temp_error" if exc.temporary else "perm_error"
                        self._metrics.record_delivery(self._provider.name, status, elapsed)
                        logger.error(
                            "Email delivery failed provider=%s temporary=%s duration=%.3fs error=%s",
                            self._provider.name,
                            exc.temporary,
                            elapsed,
                            exc,
                        )
                        if exc.temporary:
                            await self._send_line(writer, "451 4.4.0 Temporary delivery failure")
                        else:
                            await self._send_line(writer, "554 5.7.1 Permanent delivery failure")
                    except Exception as exc:
                        elapsed = time.monotonic() - start_ts
                        self._metrics.record_delivery(self._provider.name, "temp_error", elapsed)
                        logger.exception(
                            "Unexpected error delivering email via provider=%s: %s",
                            self._provider.name,
                            exc,
                        )
                        await self._send_line(writer, "451 4.3.0 Internal relay error")
                    finally:
                        mail_from = None
                        rcpt_to = []
                else:
                    await self._send_line(writer, f"502 5.5.1 Command not implemented: {verb}")
        except asyncio.TimeoutError:
            logger.debug("SMTP client %s timed out", peer)
            try:
                await self._send_line(writer, "421 4.4.2 Idle timeout")
            except Exception:
                pass
        except (EOFError, ConnectionResetError, BrokenPipeError):
            logger.debug("SMTP client %s closed connection", peer)
