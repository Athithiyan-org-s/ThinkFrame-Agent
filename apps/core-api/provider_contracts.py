"""Provider-neutral contracts. Discovery is not execution entitlement."""

from collections.abc import AsyncGenerator, Awaitable, Callable, Sequence
from dataclasses import dataclass
from typing import Annotated, Literal, Protocol
from uuid import UUID

from pydantic import BaseModel, ConfigDict, Field

HostedProvider = Literal["openrouter", "gemini", "groq", "deepseek"]
ProviderId = Literal["openrouter", "gemini", "groq", "deepseek", "synthetic"]
FinishReason = Literal["stop", "length", "content_filter"]
StreamErrorCode = Literal[
    "PROVIDER_STREAM_INVALID", "PROVIDER_STREAM_TRUNCATED", "PROVIDER_STREAM_FAILED",
    "PROVIDER_STREAM_CANCELLED", "PROVIDER_STREAM_TIMEOUT", "PROVIDER_STREAM_LIMIT",
    "PROVIDER_STREAM_UNSUPPORTED", "PROVIDER_COST_UNSAFE",
]
SafeTokenCount = Annotated[int, Field(strict=True, ge=0, le=2**53 - 1)]


class ModelReference(BaseModel):
    model_config = ConfigDict(strict=True, frozen=True, extra="forbid")
    provider_id: ProviderId
    model_id: str = Field(min_length=1, max_length=200, pattern=r"^[a-zA-Z0-9._:/-]+$")


class ModelCapabilities(BaseModel):
    model_config = ConfigDict(strict=True, frozen=True, extra="forbid")
    text_input: bool
    text_output: bool
    streaming: bool
    output_token_limit: SafeTokenCount | None = None


def supports_text_request(capabilities: ModelCapabilities, context_window: int | None,
                          input_tokens_upper_bound: int | None, max_output_tokens: int) -> bool:
    return (
        capabilities.text_input is True and capabilities.text_output is True and capabilities.streaming is True
        and capabilities.output_token_limit is not None
        and capabilities.output_token_limit >= max_output_tokens
        and context_window is not None and input_tokens_upper_bound is not None
        and input_tokens_upper_bound > 0
        and input_tokens_upper_bound + max_output_tokens <= context_window
    )


class CredentialReference(BaseModel):
    """Opaque server-owned reference; never carries the credential itself."""
    model_config = ConfigDict(strict=True, frozen=True, extra="forbid")
    account_id: UUID
    credential_id: UUID
    provider_id: HostedProvider


class Message(BaseModel):
    model_config = ConfigDict(strict=True, frozen=True, extra="forbid")
    role: Literal["system", "user", "assistant"]
    content: str = Field(min_length=1, max_length=16_384, repr=False)


class ExecutionRequest(BaseModel):
    model_config = ConfigDict(strict=True, frozen=True, extra="forbid")
    request_id: UUID
    workspace_id: UUID
    user_id: UUID
    model: ModelReference
    messages: tuple[Message, ...] = Field(min_length=1, max_length=32, repr=False)
    max_output_tokens: int = Field(gt=0, le=8192)
    timeout_seconds: int = Field(gt=0, le=30, default=30)
    credential: CredentialReference | None = None


@dataclass(frozen=True, slots=True)
class TokenUsage:
    input_tokens: int | None
    output_tokens: int | None
    total_tokens: int | None
    # Reported zero cost is NOT an execution grant or evidence of eligibility.
    cost_status: Literal["unknown", "zero_reported"] = "unknown"


@dataclass(frozen=True, slots=True)
class TextDelta:
    text: str
    type: Literal["text_delta"] = "text_delta"


@dataclass(frozen=True, slots=True)
class Finish:
    reason: FinishReason
    usage: TokenUsage | None
    type: Literal["finish"] = "finish"


StreamEvent = TextDelta | Finish


@dataclass(frozen=True, slots=True)
class ExecutionResponse:
    text: str
    finish: Finish


class ProviderStreamError(Exception):
    def __init__(self, code: StreamErrorCode):
        self.code = code
        super().__init__(code)


class CatalogMetadata(Protocol):
    @property
    def discoveredAt(self) -> str: ...
    @property
    def totalDiscovered(self) -> int: ...
    @property
    def verifiedHostedFree(self) -> Literal[0]: ...
    @property
    def models(self) -> Sequence[object]: ...


CatalogDiscovery = Callable[[], Awaitable[CatalogMetadata]]


class ExecutionAdapter(Protocol):
    @property
    def provider_id(self) -> ProviderId: ...
    def stream(self, request: ExecutionRequest) -> AsyncGenerator[StreamEvent, None]: ...


@dataclass(frozen=True, slots=True)
class ExecutionDecision:
    allowed: bool
    code: Literal["AUTHORIZED", "LIVE_EXECUTION_DISABLED", "FREE_PROVIDER_NOT_VERIFIED", "FORBIDDEN", "FREE_CAPACITY_EXHAUSTED", "ALREADY_RESERVED", "IDEMPOTENCY_CONFLICT"]


class ExecutionPolicy(Protocol):
    async def authorize(self, request: ExecutionRequest) -> ExecutionDecision: ...
