"""Base email provider contract and delivery exceptions."""

from __future__ import annotations

from abc import ABC, abstractmethod
from dataclasses import dataclass

from mail_relay.mime_parser import ParsedEmail


@dataclass(frozen=True)
class DeliveryResult:
    provider: str
    message_id: str = ""
    detail: str = ""


class ProviderError(RuntimeError):
    """Error raised when an upstream email provider fails to deliver a message."""

    def __init__(self, message: str, *, temporary: bool = True) -> None:
        super().__init__(message)
        self.temporary = temporary


class EmailProvider(ABC):
    """Abstract base class for upstream email delivery backends."""

    name: str = "base"

    @abstractmethod
    def send(self, email: ParsedEmail) -> DeliveryResult:
        """Deliver a parsed email synchronously (invoked inside a worker thread)."""
