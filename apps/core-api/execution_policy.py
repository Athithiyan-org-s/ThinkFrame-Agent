"""Strict-free eligibility and durable quota RPC contracts. No execution grant."""

import asyncio
import re
from dataclasses import dataclass
from datetime import UTC, datetime, timedelta
from typing import Literal, Protocol
from uuid import UUID

from pydantic import BaseModel, ConfigDict

from provider_contracts import CredentialReference, ExecutionDecision, ExecutionRequest, HostedProvider, TokenUsage


class GeminiProjectEvidence(BaseModel):
    """Operator-attested project billing status, not catalog metadata."""
    model_config = ConfigDict(strict=True, frozen=True, extra="forbid")
    account_id: UUID
    credential_id: UUID
    billing_disabled: bool
    verified_at: datetime
    expires_at: datetime


class AccountEvidence(BaseModel):
    model_config = ConfigDict(strict=True, frozen=True, extra="forbid")
    account_id: UUID
    provider_id: HostedProvider
    enabled: bool
    free_only_confirmed: bool
    no_payment_required: bool
    paid_overage_disabled: bool
    auto_topup_disabled: bool
    verified_at: datetime
    expires_at: datetime
    credential_id: UUID
    credential_verified_at: datetime
    credential_expires_at: datetime
    gemini_project: GeminiProjectEvidence | None = None


class ModelEvidence(BaseModel):
    model_config = ConfigDict(strict=True, frozen=True, extra="forbid")
    provider_id: HostedProvider
    account_id: UUID
    model_id: str
    catalog_discovered_at: datetime
    zero_price_candidate: bool
    access_class: Literal["permanent_free", "limited_free", "trial", "local", "paid", "unknown"]
    enabled: bool
    callable_verified: bool
    pricing_zero: bool
    terms_approved: bool
    data_policy_approved: bool
    verified_at: datetime
    expires_at: datetime


@dataclass(frozen=True, slots=True)
class Eligibility:
    state: Literal["discovered", "zero_price_candidate", "verified_free_eligible"]
    code: Literal["FREE_PROVIDER_NOT_VERIFIED", "LIVE_EXECUTION_DISABLED"]
    executable: Literal[False] = False


def _fresh(verified: datetime, expiry: datetime, now: datetime) -> bool:
    return (verified.tzinfo is not None and verified.utcoffset() is not None
            and expiry.tzinfo is not None and expiry.utcoffset() is not None
            and now - timedelta(hours=24) <= verified <= now < expiry)


def evaluate_eligibility(request: ExecutionRequest, account: AccountEvidence | None, model: ModelEvidence | None, *, now: datetime | None = None) -> Eligibility:
    """Trusted server-side evidence only; never infer permission from metadata."""
    now = now or datetime.now(UTC)
    if now.tzinfo is None or now.utcoffset() is None:
        raise ValueError("Timezone-aware clock required")
    discovered = Eligibility("discovered", "FREE_PROVIDER_NOT_VERIFIED")
    candidate = Eligibility("zero_price_candidate", "FREE_PROVIDER_NOT_VERIFIED")
    if (model is None or model.provider_id != request.model.provider_id or model.model_id != request.model.model_id
            or (not model.zero_price_candidate and not (model.provider_id == "gemini" and model.pricing_zero))
            or model.catalog_discovered_at.tzinfo is None
            or model.catalog_discovered_at.utcoffset() is None
            or not now - timedelta(minutes=15) <= model.catalog_discovered_at <= now):
        return discovered
    credential = request.credential
    if (account is None or credential is None or request.model.provider_id not in ("openrouter", "gemini")
            or account.provider_id != request.model.provider_id or credential.provider_id != account.provider_id
            or account.account_id != credential.account_id or model.account_id != account.account_id
            or account.credential_id != credential.credential_id):
        return candidate
    if not (account.enabled and account.free_only_confirmed and account.no_payment_required
            and account.paid_overage_disabled and account.auto_topup_disabled
            and _fresh(account.verified_at, account.expires_at, now)
            and _fresh(account.credential_verified_at, account.credential_expires_at, now)
            and model.enabled and model.callable_verified and model.pricing_zero and model.terms_approved
            and model.data_policy_approved and model.access_class in ("permanent_free", "limited_free")
            and _fresh(model.verified_at, model.expires_at, now)):
        return candidate
    if account.provider_id == "gemini":
        proof = account.gemini_project
        if (proof is None or proof.account_id != account.account_id or proof.credential_id != credential.credential_id
                or proof.billing_disabled is not True or not _fresh(proof.verified_at, proof.expires_at, now)
                or proof.expires_at - proof.verified_at > timedelta(hours=1)
                or not now - timedelta(hours=1) <= proof.verified_at
                or proof.verified_at < account.credential_verified_at
                or re.fullmatch(r"models/[a-zA-Z0-9._-]+", request.model.model_id) is None):
            return candidate
    return Eligibility("verified_free_eligible", "LIVE_EXECUTION_DISABLED")


class FreeExecutionPolicy:
    async def authorize(self, request: ExecutionRequest) -> ExecutionDecision:
        # Eligibility and accounting do not constitute permission to call a provider.
        return ExecutionDecision(False, "LIVE_EXECUTION_DISABLED")


class TrustedQuotaRPC(Protocol):
    """Injected server-side privilege boundary, never a key in the Python core."""
    async def call(self, name: str, parameters: dict[str, object]) -> str: ...


@dataclass(frozen=True, slots=True)
class QuotaResult:
    code: str
    executable: Literal[False] = False


_RESERVE_CODES = frozenset({"RESERVED", "ALREADY_RESERVED", "IDEMPOTENCY_CONFLICT", "FORBIDDEN", "FREE_PROVIDER_NOT_VERIFIED", "FREE_CAPACITY_EXHAUSTED", "INVALID_REQUEST"})
_TRANSITION_CODES = frozenset({"CLAIMED", "ALREADY_CLAIMED", "CANCELLED", "EXPIRED", "AMBIGUOUS", "SETTLED", "ALREADY_SETTLED", "IDEMPOTENCY_CONFLICT", "FORBIDDEN", "FREE_PROVIDER_NOT_VERIFIED", "INVALID_REQUEST", "INVALID_STATE", "NOT_DUE", "NOT_FOUND", "TOKEN_COUNT_USAGE_MISMATCH"})


class QuotaCoordinator:
    """Coordinates existing durable RPCs; does not cache quota, retry or execute."""
    def __init__(self, rpc: TrustedQuotaRPC):
        self._rpc = rpc

    async def _call(self, name: str, parameters: dict[str, object], codes: frozenset[str]) -> QuotaResult:
        try:
            async with asyncio.timeout(5):
                result = await self._rpc.call(name, parameters)
        except Exception:
            # A timeout/network failure might have committed. Never retry here.
            return QuotaResult("RESERVATION_OUTCOME_UNKNOWN")
        return QuotaResult(result if isinstance(result, str) and result in codes else "RESERVATION_OUTCOME_UNKNOWN")

    def _supports(self, request: ExecutionRequest) -> bool:
        return (request.credential is not None and request.model.provider_id == "openrouter"
                and request.credential.provider_id == "openrouter")

    @staticmethod
    def _binding(request: ExecutionRequest, credential: CredentialReference) -> dict[str, object]:
        return {"p_request_id": str(request.request_id), "p_account_id": str(credential.account_id),
                "p_credential_id": str(credential.credential_id), "p_model_id": request.model.model_id,
                "p_workspace_id": str(request.workspace_id), "p_user_id": str(request.user_id)}

    async def reserve(self, request: ExecutionRequest, account: AccountEvidence | None, model: ModelEvidence | None) -> QuotaResult:
        # This legacy path remains OpenRouter-only.
        if not self._supports(request):
            return QuotaResult("FREE_PROVIDER_NOT_VERIFIED")
        if evaluate_eligibility(request, account, model).state != "verified_free_eligible" or request.credential is None:
            return QuotaResult("FREE_PROVIDER_NOT_VERIFIED")
        return await self._call("reserve_ai_free_execution", self._binding(request, request.credential), _RESERVE_CODES)

    async def transition(self, request: ExecutionRequest, action: Literal["claim", "cancel", "expire", "settle", "reconcile"], *, usage: TokenUsage | None = None, reconciliation_id: UUID | None = None) -> QuotaResult:
        if not self._supports(request):
            return QuotaResult("INVALID_REQUEST")
        if action not in ("claim", "cancel", "expire", "settle", "reconcile"):
            return QuotaResult("INVALID_REQUEST")
        if usage is not None and (not isinstance(usage, TokenUsage) or usage.cost_status not in ("unknown", "zero_reported")
                or any(value is not None and (type(value) is not int or not 0 <= value <= 2**53 - 1)
                       for value in (usage.input_tokens, usage.output_tokens, usage.total_tokens))):
            return QuotaResult("INVALID_REQUEST")
        if (usage is not None and action not in ("settle", "reconcile")) or (reconciliation_id is not None and action != "reconcile"):
            return QuotaResult("INVALID_REQUEST")
        parameters = self._binding(request, request.credential)
        parameters.update(p_action=action, p_input_tokens=usage.input_tokens if usage else None,
                          p_output_tokens=usage.output_tokens if usage else None, p_total_tokens=usage.total_tokens if usage else None,
                          p_cost_status=usage.cost_status if usage else "unknown",
                          p_reconciliation_id=str(reconciliation_id) if reconciliation_id else None)
        return await self._call("transition_ai_free_execution", parameters, _TRANSITION_CODES)


class ScopedQuotaCoordinator(QuotaCoordinator):
    """Opt-in strict reservation path for a trusted conservative token bound.

    The caller must supply a provider-aware upper bound for total input and
    output tokens, including overhead. A reserve/claim is never live permission.
    """

    def _supports(self, request: ExecutionRequest) -> bool:
        if super()._supports(request):
            return True
        return (request.credential is not None and request.model.provider_id == "gemini"
                and request.credential.provider_id == "gemini"
                and re.fullmatch(r"models/[a-zA-Z0-9._-]+", request.model.model_id) is not None)

    def __init__(self, rpc: TrustedQuotaRPC, *, token_ceiling: int):
        super().__init__(rpc)
        if type(token_ceiling) is not int or not 1 <= token_ceiling <= 1_000_000:
            raise ValueError("Invalid token ceiling")
        self._token_ceiling = token_ceiling

    async def reserve(self, request: ExecutionRequest, account: AccountEvidence | None, model: ModelEvidence | None) -> QuotaResult:
        if self._token_ceiling < request.max_output_tokens:
            return QuotaResult("INVALID_REQUEST")
        if not self._supports(request):
            return QuotaResult("FREE_PROVIDER_NOT_VERIFIED")
        if evaluate_eligibility(request, account, model).state != "verified_free_eligible" or request.credential is None:
            return QuotaResult("FREE_PROVIDER_NOT_VERIFIED")
        params = self._binding(request, request.credential)
        params["p_token_ceiling"] = self._token_ceiling
        return await self._call("reserve_ai_scoped_execution", params, _RESERVE_CODES | {"SCOPED_QUOTA_NOT_CONFIGURED"})

    async def transition(self, request: ExecutionRequest, action: Literal["claim", "cancel", "expire", "settle", "reconcile"], *, usage: TokenUsage | None = None, reconciliation_id: UUID | None = None) -> QuotaResult:
        if action != "claim":
            if request.model.provider_id == "gemini" and usage is not None and usage.cost_status == "zero_reported":
                return QuotaResult("INVALID_REQUEST")
            return await super().transition(request, action, usage=usage, reconciliation_id=reconciliation_id)
        if (usage is not None or reconciliation_id is not None or request.credential is None
                or not self._supports(request)
                or self._token_ceiling < request.max_output_tokens):
            return QuotaResult("INVALID_REQUEST")
        params = self._binding(request, request.credential)
        params["p_token_ceiling"] = self._token_ceiling
        return await self._call("claim_ai_scoped_execution", params, _TRANSITION_CODES | {"SCOPED_QUOTA_NOT_CONFIGURED"})
