"""Unit and integration tests for Brevo API, SMTP relay, and Log providers."""

from __future__ import annotations

import asyncio
import http.server
import json
import threading
import unittest
from typing import Any

from mail_relay.config import MailRelayConfig
from mail_relay.metrics import RelayMetrics
from mail_relay.mime_parser import EmailAddress, ParsedEmail
from mail_relay.providers import build_provider
from mail_relay.providers.base import DeliveryResult, EmailProvider, ProviderError
from mail_relay.smtp_server import SmtpRelayServer


def _sample_email() -> ParsedEmail:
    raw = (
        b"From: eWapp Auth <auth@ewapp.com.ar>\r\n"
        b"To: Jane Doe <jane@example.com>\r\n"
        b"Subject: Reset password\r\n"
        b'Content-Type: text/html; charset="UTF-8"\r\n'
        b"\r\n"
        b"<html><body><p>Code: 987654</p></body></html>"
    )
    return ParsedEmail(
        sender=EmailAddress(email="auth@ewapp.com.ar", name="eWapp Auth"),
        to=(EmailAddress(email="jane@example.com", name="Jane Doe"),),
        cc=(),
        bcc=(),
        reply_to=EmailAddress(email="soporte@ewapp.com.ar"),
        subject="Reset password",
        html_content="<html><body><p>Code: 987654</p></body></html>",
        text_content="",
        attachments=(),
        envelope_from="auth@ewapp.com.ar",
        envelope_to=("jane@example.com",),
        raw_bytes=raw,
    )


class _MockBrevoServer:
    def __init__(self, responses: list[tuple[int, dict[str, Any]]]) -> None:
        self.responses = list(responses)
        self.requests: list[dict[str, Any]] = []
        outer = self

        class Handler(http.server.BaseHTTPRequestHandler):
            def do_POST(self) -> None:  # noqa: N802
                length = int(self.headers.get("Content-Length", "0"))
                body = self.rfile.read(length)
                outer.requests.append(
                    {
                        "path": self.path,
                        "headers": dict(self.headers.items()),
                        "json": json.loads(body.decode("utf-8")),
                    }
                )
                status, payload = (
                    outer.responses.pop(0)
                    if outer.responses
                    else (201, {"messageId": "<ok@brevo.test>"})
                )
                encoded = json.dumps(payload).encode("utf-8")
                self.send_response(status)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(encoded)))
                self.end_headers()
                self.wfile.write(encoded)

            def log_message(self, format: str, *args: Any) -> None:  # noqa: A002
                return

        self._httpd = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        self.port = self._httpd.server_address[1]
        self._thread = threading.Thread(target=self._httpd.serve_forever, daemon=True)

    @property
    def url(self) -> str:
        return f"http://127.0.0.1:{self.port}/v3/smtp/email"

    def __enter__(self) -> _MockBrevoServer:
        self._thread.start()
        return self

    def __exit__(self, *args: object) -> None:
        self._httpd.shutdown()
        self._httpd.server_close()
        self._thread.join(timeout=2)


class TestProviders(unittest.TestCase):
    def test_brevo_api_provider_success_and_sandbox_header(self) -> None:
        with _MockBrevoServer([(201, {"messageId": "<msg-123@brevo>"})]) as mock_brevo:
            cfg = MailRelayConfig.from_env(
                {
                    "MAIL_PROVIDER": "brevo",
                    "MAIL_SENDER_ADDRESS": "auth@ewapp.com.ar",
                    "BREVO_API_KEY": "test-brevo-key-001",
                    "BREVO_API_URL": mock_brevo.url,
                    "BREVO_TAGS": "ewapp-auth,prod",
                    "BREVO_SANDBOX": "true",
                }
            )
            provider = build_provider(cfg)
            result = provider.send(_sample_email())

            self.assertEqual(result.provider, "brevo")
            self.assertEqual(result.message_id, "<msg-123@brevo>")
            self.assertEqual(len(mock_brevo.requests), 1)
            req = mock_brevo.requests[0]
            headers_lower = {k.lower(): v for k, v in req["headers"].items()}
            self.assertEqual(headers_lower["api-key"], "test-brevo-key-001")
            self.assertEqual(headers_lower["x-sib-sandbox"], "drop")
            self.assertEqual(req["json"]["sender"], {"email": "auth@ewapp.com.ar", "name": "eWapp Auth"})
            self.assertEqual(req["json"]["to"], [{"email": "jane@example.com", "name": "Jane Doe"}])
            self.assertEqual(req["json"]["replyTo"], {"email": "soporte@ewapp.com.ar"})
            self.assertEqual(req["json"]["tags"], ["ewapp-auth", "prod"])
            self.assertIn("Code: 987654", req["json"]["htmlContent"])

    def test_brevo_api_retries_on_503_then_succeeds(self) -> None:
        with _MockBrevoServer(
            [
                (503, {"message": "temporary outage"}),
                (201, {"messageId": "<retry-ok@brevo>"}),
            ]
        ) as mock_brevo:
            cfg = MailRelayConfig.from_env(
                {
                    "MAIL_PROVIDER": "brevo",
                    "MAIL_SENDER_ADDRESS": "auth@ewapp.com.ar",
                    "BREVO_API_KEY": "test-brevo-key-002",
                    "BREVO_API_URL": mock_brevo.url,
                    "MAIL_RELAY_RETRY_ATTEMPTS": "2",
                }
            )
            provider = build_provider(cfg)
            result = provider.send(_sample_email())
            self.assertEqual(result.message_id, "<retry-ok@brevo>")
            self.assertEqual(len(mock_brevo.requests), 2)

    def test_brevo_api_does_not_retry_on_401(self) -> None:
        with _MockBrevoServer([(401, {"message": "Key not found"})]) as mock_brevo:
            cfg = MailRelayConfig.from_env(
                {
                    "MAIL_PROVIDER": "brevo",
                    "MAIL_SENDER_ADDRESS": "auth@ewapp.com.ar",
                    "BREVO_API_KEY": "bad-brevo-key",
                    "BREVO_API_URL": mock_brevo.url,
                    "MAIL_RELAY_RETRY_ATTEMPTS": "3",
                }
            )
            provider = build_provider(cfg)
            with self.assertRaises(ProviderError) as ctx:
                provider.send(_sample_email())
            self.assertFalse(ctx.exception.temporary)
            self.assertEqual(len(mock_brevo.requests), 1)

    def test_brevo_api_rejects_placeholder_key(self) -> None:
        cfg = MailRelayConfig.from_env(
            {
                "MAIL_PROVIDER": "brevo",
                "BREVO_API_KEY": "REPLACE_WITH_BREVO_API_KEY",
            }
        )
        provider = build_provider(cfg)
        with self.assertRaises(ProviderError) as ctx:
            provider.send(_sample_email())
        self.assertTrue(ctx.exception.temporary)

    def test_smtp_relay_provider_delivers_to_upstream_smtp(self) -> None:
        captured: list[ParsedEmail] = []

        class CaptureProvider(EmailProvider):
            name = "capture"

            def send(self, email: ParsedEmail) -> DeliveryResult:
                captured.append(email)
                return DeliveryResult(provider="capture", message_id="<cap>")

        async def run_test() -> None:
            upstream_cfg = MailRelayConfig.from_env(
                {
                    "MAIL_PROVIDER": "log",
                    "MAIL_RELAY_BIND_HOST": "127.0.0.1",
                    "MAIL_RELAY_SMTP_PORT": "1",
                    "MAIL_RELAY_AUTH_USER": "upuser",
                    "MAIL_RELAY_AUTH_PASSWORD": "uppassword",
                }
            )
            # Use port 0 via object.__setattr__ on frozen dataclass for ephemeral binding
            object.__setattr__(upstream_cfg, "smtp_port", 0)
            upstream = SmtpRelayServer(
                upstream_cfg,
                CaptureProvider(),
                RelayMetrics("capture", True),
            )
            await upstream.start()
            try:
                client_cfg = MailRelayConfig.from_env(
                    {
                        "MAIL_PROVIDER": "smtp",
                        "MAIL_SENDER_ADDRESS": "auth@ewapp.com.ar",
                        "SMTP_HOST": f"127.0.0.1:{upstream.bound_port}",
                        "SMTP_USER": "upuser",
                        "SMTP_PASSWORD": "uppassword",
                        "SMTP_TLS": "false",
                    }
                )
                provider = build_provider(client_cfg)
                result = await asyncio.to_thread(provider.send, _sample_email())
                self.assertEqual(result.provider, "smtp")
                self.assertEqual(len(captured), 1)
                self.assertEqual(captured[0].subject, "Reset password")
                self.assertEqual(captured[0].to[0].email, "jane@example.com")
            finally:
                await upstream.stop()

        asyncio.run(run_test())

    def test_log_provider_respects_log_body_flag(self) -> None:
        cfg = MailRelayConfig.from_env({"MAIL_PROVIDER": "log", "MAIL_LOG_BODY": "false"})
        provider = build_provider(cfg)
        with self.assertLogs("mail_relay.providers.log", level="INFO") as logs:
            res = provider.send(_sample_email())
        self.assertEqual(res.provider, "log")
        joined = "\n".join(logs.output)
        self.assertIn("LOG_MAIL_DELIVERY", joined)
        self.assertNotIn("987654", joined)


if __name__ == "__main__":
    unittest.main()
