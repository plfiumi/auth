"""End-to-end tests for SMTP listener, AUTH PLAIN/LOGIN, dot-unstuffing, and HTTP /healthz+/metrics."""

from __future__ import annotations

import asyncio
import base64
import json
import smtplib
import unittest
import urllib.request

from mail_relay.config import MailRelayConfig
from mail_relay.http_server import HealthMetricsServer
from mail_relay.metrics import RelayMetrics
from mail_relay.providers import build_provider
from mail_relay.smtp_server import SmtpRelayServer
from tests.test_providers import _MockBrevoServer


class TestSmtpServerE2E(unittest.TestCase):
    def test_end_to_end_smtp_to_brevo_and_health_metrics(self) -> None:
        with _MockBrevoServer([(201, {"messageId": "<e2e-42@brevo>"})]) as mock_brevo:
            async def run_flow() -> None:
                cfg = MailRelayConfig.from_env(
                    {
                        "MAIL_PROVIDER": "brevo",
                        "MAIL_SENDER_ADDRESS": "auth@ewapp.com.ar",
                        "MAIL_SENDER_NAME": "eWapp Auth",
                        "BREVO_API_KEY": "e2e-brevo-key",
                        "BREVO_API_URL": mock_brevo.url,
                        "MAIL_RELAY_BIND_HOST": "127.0.0.1",
                        "MAIL_RELAY_HTTP_BIND_HOST": "127.0.0.1",
                    }
                )
                object.__setattr__(cfg, "smtp_port", 0)
                object.__setattr__(cfg, "http_port", 0)

                provider = build_provider(cfg)
                metrics = RelayMetrics(cfg.provider, cfg.is_configured)
                smtp_srv = SmtpRelayServer(cfg, provider, metrics)
                http_srv = HealthMetricsServer(cfg, metrics)

                await smtp_srv.start()
                await http_srv.start()
                try:
                    def send_like_zitadel() -> None:
                        with smtplib.SMTP("127.0.0.1", smtp_srv.bound_port, timeout=5) as client:
                            client.ehlo("zitadel-api")
                            # Simulate ZITADEL v4.13.0 empty AUTH PLAIN (\x00\x00)
                            code, _ = client.docmd("AUTH", "PLAIN " + base64.b64encode(b"\x00\x00").decode())
                            self.assertEqual(code, 235)
                            raw_msg = (
                                "From: eWapp Auth <auth@ewapp.com.ar>\r\n"
                                "To: user@ewapp.com.ar\r\n"
                                "Subject: Bienvenido\r\n"
                                "Content-Type: text/plain; charset=UTF-8\r\n"
                                "\r\n"
                                "Primera linea\r\n"
                                ".linea con punto inicial\r\n"
                                "Ultima linea"
                            )
                            client.sendmail("auth@ewapp.com.ar", ["user@ewapp.com.ar"], raw_msg.encode("utf-8"))

                    await asyncio.to_thread(send_like_zitadel)

                    # Verify Brevo mock received dot-unstuffed message
                    self.assertEqual(len(mock_brevo.requests), 1)
                    body = mock_brevo.requests[0]["json"]
                    self.assertEqual(body["subject"], "Bienvenido")
                    self.assertIn(".linea con punto inicial", body["textContent"])
                    self.assertNotIn("..linea con punto inicial", body["textContent"])

                    # Verify /healthz and /metrics
                    def fetch_http() -> tuple[dict, str]:
                        with urllib.request.urlopen(
                            f"http://127.0.0.1:{http_srv.bound_port}/healthz", timeout=5
                        ) as r:
                            health = json.loads(r.read().decode("utf-8"))
                        with urllib.request.urlopen(
                            f"http://127.0.0.1:{http_srv.bound_port}/metrics", timeout=5
                        ) as r:
                            prom = r.read().decode("utf-8")
                        return health, prom

                    health, prom = await asyncio.to_thread(fetch_http)
                    self.assertEqual(health["status"], "ok")
                    self.assertEqual(health["provider"], "brevo")
                    self.assertTrue(health["configured"])
                    self.assertIn('ewapp_mail_relay_messages_total{provider="brevo",status="sent"} 1', prom)
                finally:
                    await http_srv.stop()
                    await smtp_srv.stop()

            asyncio.run(run_flow())

    def test_enforced_internal_auth_and_size_limit(self) -> None:
        async def run_flow() -> None:
            cfg = MailRelayConfig.from_env(
                {
                    "MAIL_PROVIDER": "log",
                    "MAIL_RELAY_BIND_HOST": "127.0.0.1",
                    "MAIL_RELAY_AUTH_USER": "zitadel-internal",
                    "MAIL_RELAY_AUTH_PASSWORD": "super-secret-internal-pass",
                    "MAIL_RELAY_MAX_MESSAGE_BYTES": "2048",
                }
            )
            object.__setattr__(cfg, "smtp_port", 0)
            provider = build_provider(cfg)
            metrics = RelayMetrics(cfg.provider, cfg.is_configured)
            smtp_srv = SmtpRelayServer(cfg, provider, metrics)
            await smtp_srv.start()
            try:
                def check_auth_and_limits() -> None:
                    # 1. Unauthenticated MAIL FROM must be rejected with 530
                    with smtplib.SMTP("127.0.0.1", smtp_srv.bound_port, timeout=5) as client:
                        client.ehlo()
                        code, _ = client.mail("auth@ewapp.com.ar")
                        self.assertEqual(code, 530)

                    # 2. Bad credentials must fail with SMTPAuthenticationError (535)
                    with smtplib.SMTP("127.0.0.1", smtp_srv.bound_port, timeout=5) as client:
                        client.ehlo()
                        with self.assertRaises(smtplib.SMTPAuthenticationError):
                            client.login("zitadel-internal", "wrong-password")

                    # 3. Valid AUTH LOGIN succeeds and oversized payload gets 552
                    with smtplib.SMTP("127.0.0.1", smtp_srv.bound_port, timeout=5) as client:
                        client.ehlo()
                        code, _ = client.docmd("AUTH", "LOGIN")
                        self.assertEqual(code, 334)
                        code, _ = client.docmd(base64.b64encode(b"zitadel-internal").decode())
                        self.assertEqual(code, 334)
                        code, _ = client.docmd(base64.b64encode(b"super-secret-internal-pass").decode())
                        self.assertEqual(code, 235)
                        oversized = b"Subject: Big\r\n\r\n" + (b"A" * 4096)
                        with self.assertRaises(smtplib.SMTPDataError) as ctx:
                            client.sendmail("auth@ewapp.com.ar", ["user@example.com"], oversized)
                        self.assertEqual(ctx.exception.smtp_code, 552)

                await asyncio.to_thread(check_auth_and_limits)
                prom = metrics.render_prometheus()
                # smtplib.login attempts both PLAIN and LOGIN before raising SMTPAuthenticationError
                self.assertIn("ewapp_mail_relay_auth_failures_total 2", prom)
            finally:
                await smtp_srv.stop()

        asyncio.run(run_flow())


if __name__ == "__main__":
    unittest.main()
