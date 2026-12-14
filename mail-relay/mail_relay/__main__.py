"""Allow running the relay via `python3 -m mail_relay`."""

from mail_relay.server import main

if __name__ == "__main__":
    raise SystemExit(main())
