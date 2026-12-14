"""Send a test email through the running local mail-relay SMTP listener."""

from __future__ import annotations

import argparse
import email.message
import html
import os
import smtplib
import sys
from email.utils import formataddr


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        description="Send an end-to-end test email via local mail-relay SMTP."
    )
    parser.add_argument("recipient", help="Destination email address")
    parser.add_argument(
        "--host",
        default="127.0.0.1",
        help="SMTP relay host (default: 127.0.0.1)",
    )
    parser.add_argument(
        "--port",
        type=int,
        default=int(os.environ.get("MAIL_RELAY_SMTP_PORT", "2525")),
        help="SMTP relay port (default: MAIL_RELAY_SMTP_PORT or 2525)",
    )
    parser.add_argument(
        "--subject",
        default="eWapp Identity - Test de correo (mail-relay)",
        help="Email subject",
    )
    args = parser.parse_args(argv)

    sender_addr = (
        os.environ.get("MAIL_SENDER_ADDRESS")
        or os.environ.get("SMTP_SENDER_ADDRESS")
        or "auth@ewapp.com.ar"
    ).strip()
    sender_name = (
        os.environ.get("MAIL_SENDER_NAME")
        or os.environ.get("SMTP_SENDER_NAME")
        or "eWapp Auth"
    ).strip()
    provider = os.environ.get("MAIL_PROVIDER", "brevo").strip()
    auth_user = os.environ.get("MAIL_RELAY_AUTH_USER", "").strip()
    auth_pass = os.environ.get("MAIL_RELAY_AUTH_PASSWORD", "").strip()

    msg = email.message.EmailMessage()
    msg["From"] = formataddr((sender_name, sender_addr))
    msg["To"] = args.recipient
    msg["Subject"] = args.subject
    msg.set_content(
        f"Prueba de envío exitosa desde eWapp Identity Platform.\n"
        f"Provider activo: {provider}\n"
        f"Remitente: {sender_name} <{sender_addr}>\n"
    )
    msg.add_alternative(
        f"""<!DOCTYPE html>
<html>
  <body style="font-family: sans-serif; color: #111;">
    <h2>eWapp Identity Platform — Test de correo</h2>
    <p>Este correo confirma que el relay interno (<code>mail-relay</code>) está entregando mensajes correctamente.</p>
    <ul>
      <li><strong>Provider activo:</strong> <code>{html.escape(provider)}</code></li>
      <li><strong>Remitente:</strong> {html.escape(sender_name)} &lt;{html.escape(sender_addr)}&gt;</li>
    </ul>
  </body>
</html>
""",
        subtype="html",
    )

    try:
        with smtplib.SMTP(args.host, args.port, timeout=20) as client:
            client.ehlo()
            if auth_user and auth_pass:
                client.login(auth_user, auth_pass)
            client.send_message(msg, from_addr=sender_addr, to_addrs=[args.recipient])
    except Exception as exc:
        print(f"[ERROR] Test mail delivery failed: {exc}", file=sys.stderr)
        return 1

    print(
        f"[OK] Test email accepted by mail-relay ({args.host}:{args.port}) "
        f"for {args.recipient} using provider '{provider}'."
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
