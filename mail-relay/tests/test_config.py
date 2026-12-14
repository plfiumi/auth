"""Unit tests for mail_relay.config."""

from __future__ import annotations

import unittest

from mail_relay.config import ConfigError, MailRelayConfig, parse_host_port


class TestConfig(unittest.TestCase):
    def test_default_provider_is_brevo_with_warnings_when_unconfigured(self) -> None:
        cfg = MailRelayConfig.from_env({})
        self.assertEqual(cfg.provider, "brevo")
        self.assertFalse(cfg.is_configured)
        self.assertTrue(any("BREVO_API_KEY" in w for w in cfg.warnings))

    def test_brevo_configured_cleanly(self) -> None:
        cfg = MailRelayConfig.from_env(
            {
                "MAIL_PROVIDER": "brevo",
                "MAIL_SENDER_ADDRESS": "auth@ewapp.com.ar",
                "MAIL_SENDER_NAME": "eWapp Auth",
                "BREVO_API_KEY": "live-test-key-value-123",
                "BREVO_TAGS": "ewapp-auth, zitadel",
            }
        )
        self.assertEqual(cfg.provider, "brevo")
        self.assertTrue(cfg.is_configured)
        self.assertEqual(cfg.brevo_tags, ("ewapp-auth", "zitadel"))

    def test_invalid_provider_raises_config_error(self) -> None:
        with self.assertRaises(ConfigError):
            MailRelayConfig.from_env({"MAIL_PROVIDER": "unknown-provider"})

    def test_strict_config_fails_on_placeholder_key(self) -> None:
        with self.assertRaises(ConfigError):
            MailRelayConfig.from_env(
                {
                    "MAIL_PROVIDER": "brevo",
                    "MAIL_STRICT_CONFIG": "true",
                    "BREVO_API_KEY": "REPLACE_WITH_BREVO_API_KEY",
                    "MAIL_SENDER_ADDRESS": "auth@ewapp.com.ar",
                }
            )

    def test_legacy_sender_env_fallback(self) -> None:
        cfg = MailRelayConfig.from_env(
            {
                "MAIL_PROVIDER": "log",
                "SMTP_SENDER_ADDRESS": "legacy@ewapp.com.ar",
                "SMTP_SENDER_NAME": "Legacy Auth",
            }
        )
        self.assertEqual(cfg.sender_address, "legacy@ewapp.com.ar")
        self.assertEqual(cfg.sender_name, "Legacy Auth")
        self.assertTrue(cfg.is_configured)

    def test_brevo_api_url_requires_https_for_non_localhost(self) -> None:
        with self.assertRaises(ConfigError):
            MailRelayConfig.from_env(
                {
                    "MAIL_PROVIDER": "brevo",
                    "BREVO_API_URL": "http://api.brevo.com/v3/smtp/email",
                }
            )

    def test_brevo_smtp_defaults(self) -> None:
        cfg = MailRelayConfig.from_env(
            {
                "MAIL_PROVIDER": "brevo-smtp",
                "MAIL_SENDER_ADDRESS": "auth@ewapp.com.ar",
                "BREVO_SMTP_USER": "relay-user@ewapp.com.ar",
                "BREVO_SMTP_PASSWORD": "real-smtp-password",
            }
        )
        self.assertEqual(cfg.brevo_smtp_host, "smtp-relay.brevo.com:587")
        self.assertTrue(cfg.brevo_smtp_tls)
        self.assertTrue(cfg.is_configured)

    def test_partial_internal_auth_raises(self) -> None:
        with self.assertRaises(ConfigError):
            MailRelayConfig.from_env(
                {
                    "MAIL_PROVIDER": "log",
                    "MAIL_RELAY_AUTH_USER": "zitadel",
                }
            )

    def test_parse_host_port_variants(self) -> None:
        self.assertEqual(parse_host_port("smtp.gmail.com:587", default_port=25), ("smtp.gmail.com", 587))
        self.assertEqual(parse_host_port("mailpit", default_port=1025), ("mailpit", 1025))
        self.assertEqual(parse_host_port("[2001:db8::1]:465", default_port=587), ("2001:db8::1", 465))
        with self.assertRaises(ConfigError):
            parse_host_port("smtp.example.com:99999", default_port=587)


if __name__ == "__main__":
    unittest.main()
