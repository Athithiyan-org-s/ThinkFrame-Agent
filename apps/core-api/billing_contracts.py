"""Exact internal-invoice contracts shared by authenticated application clients.

Amounts are owner-configured allocations in integer minor units. They never
represent payable balances, tax determinations, provider rates or settlement.
"""
import base64
from hashlib import sha256
import json
from typing import Annotated, Literal
from uuid import UUID

from pydantic import AwareDatetime, BaseModel, ConfigDict, Field, StrictBool, model_validator


DIGEST = r"^[0-9a-f]{64}$"
AMOUNT = r"^(0|[1-9][0-9]{0,27})$"
SIGNED_AMOUNT = r"^(0|-?[1-9][0-9]{0,27})$"
TEXT = r"^[^\x00-\x1f\x7f]+$"
CURRENCIES = {"USD": 2, "EUR": 2, "GBP": 2, "INR": 2}
MAX_ADJUSTMENT_MINOR = 10000000000000
MAX_ADJUSTMENTS = 32


class Strict(BaseModel):
    model_config = ConfigDict(extra="forbid")


class TaxInformation(Strict):
    jurisdiction: str | None = Field(default=None, min_length=1, max_length=80, pattern=TEXT)
    reference: str | None = Field(default=None, min_length=1, max_length=80, pattern=TEXT)
    note: str | None = Field(default=None, min_length=1, max_length=240, pattern=TEXT)

    @model_validator(mode="after")
    def supplied(self):
        values = [value for value in (self.jurisdiction, self.reference, self.note) if value is not None]
        if not values or any(value != value.strip() for value in values):
            raise ValueError("Tax information must be explicit, nonblank owner-supplied text")
        return self


class Change(Strict):
    id: UUID
    revision: int = Field(strict=True, ge=0, le=2147483646)
    consent: StrictBool

    @model_validator(mode="after")
    def accepted(self):
        if not self.consent:
            raise ValueError("Explicit owner consent required")
        return self


class Subscribe(Change):
    action: Literal["subscribe"]
    quote_id: UUID
    tax_label: str = Field(min_length=1, max_length=80, pattern=TEXT)
    tax_bps: int = Field(strict=True, ge=0, le=10000)
    rate_minor: int = Field(strict=True, ge=0, le=100000000)
    tax_information: TaxInformation | None = None

    @model_validator(mode="after")
    def exact_label(self):
        if self.tax_label != self.tax_label.strip():
            raise ValueError("Tax label must be nonblank and contain no surrounding whitespace")
        return self


class Cancel(Change):
    action: Literal["cancel"]


class Draft(Change):
    action: Literal["draft"]
    document_id: UUID


class InvoiceChange(Change):
    invoice_id: UUID
    expected_digest: str = Field(pattern=DIGEST)


class Review(InvoiceChange):
    action: Literal["issue", "void"]


class AdjustmentChange(InvoiceChange):
    reason: str = Field(min_length=1, max_length=240, pattern=TEXT)

    @model_validator(mode="after")
    def exact_reason(self):
        if self.reason != self.reason.strip():
            raise ValueError("Adjustment reason must be explicit and contain no surrounding whitespace")
        return self


class Adjust(AdjustmentChange):
    action: Literal["adjust"]
    amount_minor: str = Field(pattern=r"^-?[1-9][0-9]{0,13}$")
    tax_treatment: Literal["taxable", "non_taxable"]

    @model_validator(mode="after")
    def bounded_amount(self):
        if abs(int(self.amount_minor)) > MAX_ADJUSTMENT_MINOR:
            raise ValueError("Adjustment exceeds the internal minor-unit ceiling")
        return self


class ReverseAdjustment(AdjustmentChange):
    action: Literal["reverse_adjustment"]
    adjustment_id: UUID


class Command(Strict):
    workspace_id: UUID
    change: Annotated[Subscribe | Cancel | Draft | Review | Adjust | ReverseAdjustment,
                      Field(discriminator="action")] | None = None
    invoice_id: UUID | None = None
    before_invoice_id: UUID | None = None
    before_history_revision: int | None = Field(default=None, strict=True, ge=1, le=2147483647)
    export: Literal["json"] | None = None

    @model_validator(mode="after")
    def read_or_change(self):
        selectors = (self.invoice_id, self.before_invoice_id, self.before_history_revision)
        if (self.change is not None and (any(value is not None for value in selectors) or self.export is not None)
                or sum(value is not None for value in selectors) > 1
                or self.export is not None and self.invoice_id is None):
            raise ValueError("Select one invoice for private export separately from a mutation")
        return self


class Statement(Strict):
    month: str = Field(pattern=r"^[0-9]{4}-(0[1-9]|1[0-2])$")
    receipts: int = Field(strict=True, ge=1)
    input_tokens: str = Field(pattern=r"^(0|[1-9][0-9]{0,19})$")
    output_tokens: str = Field(pattern=r"^(0|[1-9][0-9]{0,19})$")
    total_tokens: str = Field(pattern=r"^(0|[1-9][0-9]{0,19})$")
    cost_status: Literal["zero_verified"]

    @model_validator(mode="after")
    def reconciled(self):
        # Preserve the existing independently reported provider total. It is
        # not reconstructed by adding categories with provider-specific scope.
        if int(self.total_tokens) < max(int(self.input_tokens), int(self.output_tokens)):
            raise ValueError("Statement token receipt totals changed")
        return self


class InvoiceTerms(Strict):
    kind: Literal["internal_invoice"]
    month: str
    statement: Statement
    plan: str = Field(min_length=1, max_length=80, pattern=TEXT)
    currency: Literal["USD", "EUR", "GBP", "INR"]
    seats: int = Field(strict=True, ge=1, le=100000)
    unit_minor: int = Field(strict=True, ge=0, le=100000000)
    seat_minor: str = Field(pattern=AMOUNT)
    rate_minor: int = Field(strict=True, ge=0, le=100000000)
    usage_minor: str = Field(pattern=AMOUNT)
    tax_label: str = Field(min_length=1, max_length=80, pattern=TEXT)
    tax_bps: int = Field(strict=True, ge=0, le=10000)
    tax_minor: str = Field(pattern=AMOUNT)
    total_minor: str = Field(pattern=AMOUNT)
    amount_due_minor: Literal[0]
    currency_precision: Literal[2] | None = None
    rounding: Literal["half_up_minor_unit"] | None = None
    tax_information: TaxInformation | None = None

    @model_validator(mode="after")
    def fixed_terms(self):
        seats = self.seats * self.unit_minor
        usage = (int(self.statement.total_tokens) * self.rate_minor + 500000) // 1000000
        tax = ((seats + usage) * self.tax_bps + 5000) // 10000
        if (self.month != self.statement.month
                or (self.seat_minor, self.usage_minor, self.tax_minor, self.total_minor)
                    != tuple(str(value) for value in (seats, usage, tax, seats + usage + tax))
                or (self.currency_precision is None) != (self.rounding is None)):
            raise ValueError("Immutable invoice terms do not match the verified statement")
        return self


class Reversal(Strict):
    id: UUID
    revision: int = Field(strict=True, ge=1, le=2147483647)
    actor: UUID | None
    reason: str = Field(min_length=1, max_length=240, pattern=TEXT)
    created_at: AwareDatetime


class Adjustment(Strict):
    id: UUID
    revision: int = Field(strict=True, ge=1, le=2147483647)
    actor: UUID | None
    amount_minor: str = Field(pattern=r"^-?[1-9][0-9]{0,13}$")
    tax_treatment: Literal["taxable", "non_taxable"]
    reason: str = Field(min_length=1, max_length=240, pattern=TEXT)
    created_at: AwareDatetime
    reversal: Reversal | None

    @model_validator(mode="after")
    def append_only(self):
        if (abs(int(self.amount_minor)) > MAX_ADJUSTMENT_MINOR
                or self.reversal is not None and (self.reversal.revision <= self.revision
                    or self.reversal.id == self.id or self.reversal.created_at < self.created_at)):
            raise ValueError("Adjustment history is invalid")
        return self


class InvoiceTotals(Strict):
    seat_minor: str = Field(pattern=AMOUNT)
    usage_minor: str = Field(pattern=AMOUNT)
    base_subtotal_minor: str = Field(pattern=AMOUNT)
    taxable_adjustment_minor: str = Field(pattern=SIGNED_AMOUNT)
    non_taxable_adjustment_minor: str = Field(pattern=SIGNED_AMOUNT)
    adjustment_minor: str = Field(pattern=SIGNED_AMOUNT)
    subtotal_minor: str = Field(pattern=AMOUNT)
    taxable_minor: str = Field(pattern=AMOUNT)
    tax_minor: str = Field(pattern=AMOUNT)
    total_minor: str = Field(pattern=AMOUNT)
    amount_due_minor: Literal["0"]


class InvoiceEvent(Strict):
    id: UUID
    revision: int = Field(strict=True, ge=1, le=2147483647)
    actor: UUID | None
    action: Literal["draft", "adjust", "reverse_adjustment", "issue", "void"]
    created_at: AwareDatetime
    reviewed_digest: str | None = Field(pattern=DIGEST)


def adjusted_totals(terms: InvoiceTerms, adjustments: list[Adjustment]) -> dict[str, str]:
    seats, usage = int(terms.seat_minor), int(terms.usage_minor)
    taxable = sum(int(item.amount_minor) for item in adjustments
                  if item.reversal is None and item.tax_treatment == "taxable")
    non_taxable = sum(int(item.amount_minor) for item in adjustments
                      if item.reversal is None and item.tax_treatment == "non_taxable")
    base = seats + usage
    if min(base + taxable, base + taxable + non_taxable) < 0:
        raise ValueError("Adjustments cannot make the subtotal or taxable base negative")
    tax = ((base + taxable) * terms.tax_bps + 5000) // 10000
    return {key: str(value) for key, value in {
        "seat_minor": seats, "usage_minor": usage, "base_subtotal_minor": base,
        "taxable_adjustment_minor": taxable, "non_taxable_adjustment_minor": non_taxable,
        "adjustment_minor": taxable + non_taxable, "subtotal_minor": base + taxable + non_taxable,
        "taxable_minor": base + taxable, "tax_minor": tax,
        "total_minor": base + taxable + non_taxable + tax, "amount_due_minor": 0,
    }.items()}


class Invoice(Strict):
    id: UUID
    workspace_id: UUID
    plan_revision: int = Field(strict=True, ge=1, le=2147483647)
    document_id: UUID
    snapshot: InvoiceTerms
    state: Literal["draft", "issued", "void"]
    created_at: AwareDatetime
    issued_at: AwareDatetime | None
    voided_at: AwareDatetime | None
    issued_review_digest: str | None = Field(pattern=DIGEST)
    voided_review_digest: str | None = Field(pattern=DIGEST)
    currency_precision: Literal[2]
    rounding: Literal["half_up_minor_unit"]
    adjustment_revision: int = Field(strict=True, ge=0, le=2147483647)
    adjustment_limit: Literal[32]
    adjustments: list[Adjustment] = Field(max_length=MAX_ADJUSTMENTS)
    totals: InvoiceTotals
    history: list[InvoiceEvent] = Field(min_length=1, max_length=67)
    history_complete: StrictBool
    review_digest: str = Field(pattern=DIGEST)

    @model_validator(mode="after")
    def exact_totals(self):
        adjustment_ids = {row.id for row in self.adjustments}
        event_ids = {row.id for row in self.history}
        revisions = [value for row in self.adjustments for value in
                     ([row.revision] + ([row.reversal.revision] if row.reversal is not None else []))]
        if (len(adjustment_ids) != len(self.adjustments) or len(event_ids) != len(self.history)
                or self.adjustment_revision != max(revisions, default=0)
                or self.totals.model_dump() != adjusted_totals(self.snapshot, self.adjustments)
                or any(row.id not in event_ids or row.reversal is not None and row.reversal.id not in event_ids
                       for row in self.adjustments)
                or self.state == "draft" and any(value is not None for value in
                    (self.issued_at, self.voided_at, self.issued_review_digest, self.voided_review_digest))
                or self.state == "issued" and (self.issued_at is None or self.voided_at is not None)
                or self.state == "void" and self.voided_at is None
                or self.issued_review_digest is not None and self.issued_at is None
                or self.voided_review_digest is not None and self.voided_at is None):
            raise ValueError("Invoice lifecycle, adjustments or totals changed")
        return self


class InvoiceExport(Strict):
    workspace_id: UUID
    invoice_id: UUID
    review_digest: str = Field(pattern=DIGEST)
    filename: str
    mime: Literal["application/json"]
    bytes: int = Field(strict=True, ge=1, le=131072)
    sha256: str = Field(pattern=DIGEST)
    data: str = Field(max_length=174764, repr=False)

    @model_validator(mode="after")
    def exact_file(self):
        raw = base64.b64decode(self.data, validate=True)
        if (len(raw) != self.bytes or sha256(raw).hexdigest() != self.sha256
                or self.filename != f"thinkframe-internal-invoice-{self.invoice_id}.json"):
            raise ValueError("Private invoice export integrity changed")
        return self


class PlanChoice(Strict):
    id: UUID
    name: str = Field(min_length=1, max_length=80, pattern=TEXT)
    seats: int = Field(strict=True, ge=1, le=100000)
    currency: Literal["USD", "EUR", "GBP", "INR"]
    currency_precision: Literal[2]
    unit_minor: int = Field(strict=True, ge=0, le=100000000)


class CurrentPlan(Strict):
    revision: int = Field(strict=True, ge=1, le=2147483647)
    quote_id: UUID
    name: str = Field(min_length=1, max_length=80, pattern=TEXT)
    seats: int = Field(strict=True, ge=1, le=100000)
    unit_minor: int = Field(strict=True, ge=0, le=100000000)
    currency: Literal["USD", "EUR", "GBP", "INR"]
    currency_precision: Literal[2]
    tax_label: str = Field(min_length=1, max_length=80, pattern=TEXT)
    tax_bps: int = Field(strict=True, ge=0, le=10000)
    tax_information: TaxInformation | None
    rate_minor: int = Field(strict=True, ge=0, le=100000000)
    withdrawn: StrictBool


class Period(Strict):
    id: UUID
    month: str = Field(pattern=r"^[0-9]{4}-(0[1-9]|1[0-2])$")
    tokens: str = Field(pattern=r"^(0|[1-9][0-9]{0,19})$")


class BillingEvent(Strict):
    id: UUID
    revision: int = Field(strict=True, ge=1, le=2147483647)
    actor: UUID | None
    action: Literal["subscribe", "cancel", "draft", "issue", "void", "adjust", "reverse_adjustment",
                    "define_entitlements", "withdraw_entitlements", "subscribe_entitlements", "suspend_entitlements",
                    "cancel_entitlements", "restore_entitlements", "renew_entitlements", "expire_entitlements",
                    "configure_entitlement_renewal"]
    created_at: AwareDatetime
    details: dict


class CommandReceipt(Strict):
    id: UUID
    revision: int = Field(strict=True, ge=1, le=2147483647)
    action: Literal["subscribe", "cancel", "draft", "issue", "void", "adjust", "reverse_adjustment"]
    actor: UUID
    created_at: AwareDatetime
    invoice_id: UUID | None
    reviewed_digest: str | None = Field(pattern=DIGEST)
    request_digest: str = Field(pattern=DIGEST)
    reused: StrictBool


class Offer(Strict):
    label: str = Field(min_length=1, max_length=512)
    change: dict[str, str]


class BillingReport(Strict):
    workspace_id: UUID
    actor_id: UUID
    revision: int = Field(strict=True, ge=0, le=2147483647)
    members: int = Field(strict=True, ge=0)
    can_edit: StrictBool
    reporting: StrictBool
    entitled: StrictBool
    payments_enabled: Literal[False]
    currency_precision: dict[str, Literal[2]]
    rounding: Literal["half_up_minor_unit"]
    adjustment_limit: Literal[32]
    max_adjustment_minor: Literal["10000000000000"]
    invoice_limit: Literal[10]
    next_invoice_id: UUID | None
    next_history_revision: int | None = Field(strict=True, ge=1, le=2147483647)
    history_limit: Literal[50]
    invoice_count: int = Field(strict=True, ge=0)
    history_count: int = Field(strict=True, ge=0)
    history_complete: StrictBool
    current_plan: CurrentPlan | None
    plans: list[PlanChoice] = Field(max_length=500)
    periods: list[Period] = Field(max_length=120)
    invoices: list[Invoice] = Field(max_length=10)
    history: list[BillingEvent] = Field(max_length=50)
    selected_invoice: Invoice | None
    command_receipt: CommandReceipt | None
    actions: list[Offer] = Field(default_factory=list, max_length=1024)
    export: InvoiceExport | None = None

    @model_validator(mode="after")
    def scoped_history(self):
        if (self.currency_precision != CURRENCIES or self.invoice_count < len(self.invoices)
                or self.history_count < len(self.history)
                or self.history_complete != (self.history_count == len(self.history))
                or self.next_invoice_id is not None and (len(self.invoices) != 10 or self.invoices[-1].id != self.next_invoice_id)
                or self.next_history_revision is not None and (len(self.history) != 50 or self.history[-1].revision != self.next_history_revision)
                or self.entitled and (not self.reporting or self.current_plan is None
                    or self.current_plan.withdrawn or self.current_plan.seats < self.members)
                or self.current_plan is not None and self.current_plan.revision > self.revision
                or len({row.id for row in self.invoices}) != len(self.invoices)
                or len({row.id for row in self.history}) != len(self.history)
                or any(row.workspace_id != self.workspace_id for row in self.invoices)
                or self.selected_invoice is not None and self.selected_invoice.workspace_id != self.workspace_id
                or any(row.revision > self.revision for row in self.history)
                or [row.revision for row in self.history] != sorted((row.revision for row in self.history), reverse=True)
                or self.command_receipt is not None and (self.command_receipt.actor != self.actor_id
                    or self.command_receipt.revision > self.revision)
                or self.export is not None and (self.selected_invoice is None
                    or (self.export.workspace_id, self.export.invoice_id, self.export.review_digest)
                       != (self.workspace_id, self.selected_invoice.id, self.selected_invoice.review_digest))):
            raise ValueError("Billing report scope, currency or history changed")
        return self


def read_invoice(value: dict, workspace: UUID | str) -> Invoice:
    # Verify the raw JSON digest before datetime parsing changes its spelling.
    digest = value.get("review_digest")
    contract = {"schema": "thinkframe.internal-invoice-review.v1", "invoice": {
        key: item for key, item in value.items() if key not in {"review_digest", "history", "history_complete"}}}
    encoded = json.dumps(contract, sort_keys=True, separators=(",", ":"), ensure_ascii=False).encode("utf-8")
    invoice = Invoice.model_validate(value)
    if str(invoice.workspace_id) != str(workspace) or sha256(encoded).hexdigest() != digest:
        raise ValueError("Invoice workspace or exact review digest changed")
    return invoice


def export_invoice(value: dict, workspace: UUID | str) -> InvoiceExport:
    invoice = read_invoice(value, workspace)
    artifact = {"schema": "thinkframe.internal-invoice-export.v1", "payments_enabled": False,
                "amount_due_minor": "0", "invoice": value}
    raw = json.dumps(artifact, sort_keys=True, separators=(",", ":"), ensure_ascii=False).encode("utf-8")
    return InvoiceExport(workspace_id=invoice.workspace_id, invoice_id=invoice.id,
                         review_digest=invoice.review_digest,
                         filename=f"thinkframe-internal-invoice-{invoice.id}.json", mime="application/json",
                         bytes=len(raw), sha256=sha256(raw).hexdigest(), data=base64.b64encode(raw).decode("ascii"))
