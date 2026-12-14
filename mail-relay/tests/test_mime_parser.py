"""Unit tests for RFC 5322 / MIME parsing of ZITADEL messages."""

from __future__ import annotations

import base64
import email.message
import unittest
from email.header import Header

from mail_relay.mime_parser import parse_smtp_message


class TestMimeParser(unittest.TestCase):
    def test_zitadel_utf8_html_message_decoding(self) -> None:
        encoded_name = Header("eWapp Autenticación", "utf-8").encode()
        encoded_subject = Header("Verificá tu correo electrónico", "utf-8").encode()
        raw = (
            f"From: {encoded_name} <auth@ewapp.com.ar>\r\n"
            f"To: usuario@cliente.com\r\n"
            f"Cc: auditor@cliente.com\r\n"
            f"Reply-To: soporte@ewapp.com.ar\r\n"
            f"Subject: {encoded_subject}\r\n"
            f"MIME-Version: 1.0\r\n"
            f'Content-Type: text/html; charset="UTF-8"\r\n'
            f"\r\n"
            f"<html><body><h1>Código: 123456</h1></body></html>"
        ).encode("utf-8")

        parsed = parse_smtp_message(
            raw,
            envelope_from="auth@ewapp.com.ar",
            envelope_to=["usuario@cliente.com", "auditor@cliente.com", "secreto@cliente.com"],
        )

        self.assertEqual(parsed.sender.email, "auth@ewapp.com.ar")
        self.assertEqual(parsed.sender.name, "eWapp Autenticación")
        self.assertEqual(parsed.subject, "Verificá tu correo electrónico")
        self.assertEqual([a.email for a in parsed.to], ["usuario@cliente.com"])
        self.assertEqual([a.email for a in parsed.cc], ["auditor@cliente.com"])
        self.assertEqual([a.email for a in parsed.bcc], ["secreto@cliente.com"])
        self.assertIsNotNone(parsed.reply_to)
        assert parsed.reply_to is not None
        self.assertEqual(parsed.reply_to.email, "soporte@ewapp.com.ar")
        self.assertIn("<h1>Código: 123456</h1>", parsed.html_content)
        self.assertEqual(parsed.text_content, "")

    def test_multipart_with_attachment_and_force_sender(self) -> None:
        msg = email.message.EmailMessage()
        msg["From"] = "Old Sender <old@localhost>"
        msg["To"] = "dest@example.com"
        msg["Subject"] = "Multipart Test"
        msg.set_content("Plain body text")
        msg.add_alternative("<p>HTML body text</p>", subtype="html")
        msg.add_attachment(
            b"hello attachment",
            maintype="text",
            subtype="plain",
            filename="readme.txt",
        )

        parsed = parse_smtp_message(
            msg.as_bytes(),
            envelope_from="old@localhost",
            envelope_to=["dest@example.com"],
            default_sender_address="auth@ewapp.com.ar",
            default_sender_name="eWapp Auth",
            default_reply_to="soporte@ewapp.com.ar",
            force_sender=True,
        )

        self.assertEqual(parsed.sender.email, "auth@ewapp.com.ar")
        self.assertEqual(parsed.sender.name, "eWapp Auth")
        self.assertEqual(parsed.envelope_from, "auth@ewapp.com.ar")
        self.assertEqual(parsed.text_content, "Plain body text")
        self.assertEqual(parsed.html_content, "<p>HTML body text</p>")
        self.assertEqual(len(parsed.attachments), 1)
        self.assertEqual(parsed.attachments[0].name, "readme.txt")
        self.assertEqual(
            base64.b64decode(parsed.attachments[0].content_base64),
            b"hello attachment",
        )
        self.assertIn(b"auth@ewapp.com.ar", parsed.raw_bytes)


if __name__ == "__main__":
    unittest.main()
