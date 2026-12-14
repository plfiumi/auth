"""Main entrypoint for eWapp mail-relay service."""

from __future__ import annotations

import asyncio
import logging
import signal
import sys

from mail_relay.config import ConfigError, MailRelayConfig
from mail_relay.http_server import HealthMetricsServer
from mail_relay.metrics import RelayMetrics
from mail_relay.providers import build_provider
from mail_relay.smtp_server import SmtpRelayServer

logger = logging.getLogger("mail_relay")


def configure_logging(level_name: str) -> None:
    level = getattr(logging, level_name.upper(), logging.INFO)
    logging.basicConfig(
        level=level,
        format="%(asctime)sZ [%(levelname)s] %(name)s: %(message)s",
        datefmt="%Y-%m-%dT%H:%M:%S",
        stream=sys.stdout,
        force=True,
    )
    logging.Formatter.converter = __import__("time").gmtime


async def run_relay(config: MailRelayConfig) -> None:
    provider = build_provider(config)
    metrics = RelayMetrics(provider=config.provider, configured=config.is_configured)
    smtp_server = SmtpRelayServer(config, provider, metrics)
    http_server = HealthMetricsServer(config, metrics)

    for warning in config.warnings:
        logger.warning("Configuration warning (provider=%s): %s", config.provider, warning)

    await smtp_server.start()
    await http_server.start()

    stop_event = asyncio.Event()
    loop = asyncio.get_running_loop()
    for sig in (signal.SIGINT, signal.SIGTERM):
        try:
            loop.add_signal_handler(sig, stop_event.set)
        except NotImplementedError:
            pass

    try:
        await stop_event.wait()
    finally:
        logger.info("Shutting down eWapp mail-relay...")
        await http_server.stop()
        await smtp_server.stop()


def main() -> int:
    try:
        config = MailRelayConfig.from_env()
    except ConfigError as exc:
        configure_logging("ERROR")
        logger.error("Invalid mail-relay configuration: %s", exc)
        return 1

    configure_logging(config.log_level)
    logger.info(
        "Starting eWapp mail-relay (provider=%s, configured=%s, force_sender=%s)",
        config.provider,
        config.is_configured,
        config.force_sender,
    )
    try:
        asyncio.run(run_relay(config))
    except KeyboardInterrupt:
        pass
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
