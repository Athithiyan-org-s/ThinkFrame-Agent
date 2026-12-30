"""Serialize spend decisions and persist liability before external dispatch."""
import re
import os
from pathlib import Path
from execution_json import decode_execution_json
import time
from dataclasses import dataclass
from decimal import Decimal, ROUND_UP

from fastapi import HTTPException
from admin_control_api import _db_conn, local_endpoint


@dataclass(frozen=True)
class Tariff:
    input_per_million: Decimal
    output_per_million: Decimal
    max_input_tokens: int
    max_output_tokens: int

    def cost(self, inputs, outputs):
        return ((inputs * self.input_per_million + outputs * self.output_per_million)
                / 1000000).quantize(Decimal("0.000001"), rounding=ROUND_UP)


PAID_PROVIDERS = frozenset({"openai","anthropic","gemini","openrouter","compatible"})


def read_tariffs():
    name = "THINKFRAME_PROVIDER_USD_TARIFFS"
    raw = os.getenv(name,"")
    filename = os.getenv(name+"_FILE","")
    try:
        if filename:
            path = Path(filename)
            if raw or not path.is_absolute() or not path.is_file():
                raise ValueError
            with path.open("rb") as source:
                raw = source.read(262145)
        if not raw or len(raw)>262144:
            raise ValueError
        catalog = decode_execution_json(raw)
        if (not isinstance(catalog,dict) or set(catalog)-PAID_PROVIDERS
                or any(not isinstance(items,dict) for items in catalog.values())
                or sum(len(items) for items in catalog.values())>512):
            raise ValueError
        for items in catalog.values():
            for model in items:
                if not re.fullmatch(r"[a-zA-Z0-9][a-zA-Z0-9._:/-]{0,159}",model) or ".." in model:
                    raise ValueError
        return catalog
    except (ValueError,OSError):
        raise HTTPException(403,"Provider rate catalog unavailable") from None


def tariff(provider, model, catalog=None):
    # Operator-supplied upper rates including long context and hidden reasoning.
    try:
        item = (read_tariffs() if catalog is None else catalog)[provider][model]
        def integer(name):
            value = item[name]
            if not re.fullmatch("[0-9]{1,12}",str(value)):
                raise ValueError
            return int(value)
        now = time.time()
        if not now < integer("expires_unix") <= now + 31 * 86400:
            raise ValueError
        price = Tariff(Decimal(str(item["input_per_million"])), Decimal(str(item["output_per_million"])),
                       integer("max_input_tokens"),integer("max_output_tokens"))
        if not all(rate.is_finite() and 0 < rate <= 100000 and rate.as_tuple().exponent >= -12 for rate in
                   (price.input_per_million, price.output_per_million)):
            raise ValueError
        if not 0 < price.max_input_tokens <= 10000000 or not 0 < price.max_output_tokens <= 1000000:
            raise ValueError
        if price.cost(price.max_input_tokens,price.max_output_tokens)>=10000:
            raise ValueError
        return price
    except (KeyError, ValueError, ArithmeticError, TypeError):
        raise HTTPException(403, "Current model billing limits required") from None


def rate_inventory():
    try:
        catalog = read_tariffs()
    except HTTPException:
        return {"configured":False,"rates":[]}
    rates=[]
    for provider,models in catalog.items():
        for model,item in models.items():
            entry={"provider":provider,"model":model}
            try:
                price=tariff(provider,model,catalog)
                entry.update(state="Current",expires_unix=int(item["expires_unix"]),
                    input_usd_per_million=str(price.input_per_million),
                    output_usd_per_million=str(price.output_per_million),
                    input_tokens=price.max_input_tokens,output_tokens=price.max_output_tokens,
                    maximum_usd=str(price.cost(price.max_input_tokens,price.max_output_tokens)))
            except HTTPException:
                entry.update(state="Expired or invalid")
            rates.append(entry)
    return {"configured":True,"rates":rates}


async def workspace_org(conn, uid, workspace):
    if workspace is None:
        return None
    row = await conn.fetchrow("""
        select w.organization_id from public.workspaces w
        join public.workspace_members m on m.workspace_id=w.id
        where w.id=$1 and m.user_id=$2 and m.status='active' for share of m,w
    """, workspace, uid)
    if not row:
        raise HTTPException(403, "Workspace membership required")
    return row["organization_id"]


async def provider_admission(conn, uid, workspace, *, comparison=False):
    org = await workspace_org(conn, uid, workspace)
    if not await conn.fetchval(
        """select private.workload_admitted($1,$2,'provider_chat_enabled')
             and private.workload_admitted($1,$2,'chat_response_enabled')
             and ($2::uuid is null or (private.job_actor_allowed($2,$1)
              and private.workspace_feature_allowed($2,'chat')))""", uid, workspace
    ):
        raise HTTPException(503, "Provider requests paused")
    if comparison and (not workspace or not await conn.fetchval("""
        select private.workload_admitted($1,$2,'comparison_enabled')
          and private.workspace_feature_allowed($2,'comparisons')
    """,uid,workspace)):
        raise HTTPException(403,"Comparison unavailable in this workspace")
    return org


async def local_provider_available(conn, uid, workspace):
    # Direct llama.cpp cannot supply the durable compute receipts required
    # by a managed workspace. Its registered worker route remains separate.
    return workspace is not None and await conn.fetchval("""
        select private.workload_admitted($1,$2,'local_chat_enabled')
          and private.workspace_feature_allowed($2,'local_inference')
          and private.entitlement_subscription($2) is null
    """,uid,workspace)


async def require_local_provider(conn, uid, workspace, model_id, *, comparison=False):
    if not workspace:
        raise HTTPException(422,"Select the active local model in a workspace")
    async with conn.transaction():
        await provider_admission(conn,uid,workspace,comparison=comparison)
        if not await local_provider_available(conn,uid,workspace):
            raise HTTPException(403,"Direct local provider unavailable for this workspace")
        endpoint = await local_endpoint(conn,uid)
        if not endpoint or (model_id is not None and model_id != endpoint.model_id):
            raise HTTPException(409,"Local model unavailable or changed")
        return endpoint


async def _policies(conn, uid, workspace, org, *, lock):
    return await conn.fetch("""
        select * from private.provider_routing_policies
        where (scope_type='platform' and scope_id='global')
           or (scope_type='user' and scope_id=$1)
           or (scope_type='workspace' and scope_id=$2)
           or (scope_type='organization' and scope_id=$3)
        order by scope_type,scope_id
    """ + (" for update" if lock else ""), str(uid), str(workspace) if workspace else None, str(org) if org else None)


@dataclass(frozen=True)
class Remaining:
    usd: Decimal
    tokens: int | None

    def allows(self, amount, tokens):
        return 0<amount<=self.usd and (self.tokens is None or tokens is not None and 0<tokens<=self.tokens)


async def _remaining(conn, uid, workspace, org, policy):
    scope = policy["scope_type"]
    totals = await conn.fetchrow("""
        select coalesce(sum(estimated_cost_usd) filter
          (where created_at >= current_date),0) as daily,
          coalesce(sum(estimated_cost_usd),0) as monthly,
          bool_or(settlement_status='overrun') as overrun,
          coalesce(sum(case when settlement_status='reported' then input_tokens+output_tokens
                            else coalesce(reservation_tokens::bigint,1000000000001) end)
                   filter(where created_at>=current_date),0) as daily_tokens,
          coalesce(sum(case when settlement_status='reported' then input_tokens+output_tokens
                            else coalesce(reservation_tokens::bigint,1000000000001) end),0) as monthly_tokens
        from private.provider_usage_receipts
        where is_paid_execution and created_at >= date_trunc('month',now())
        and ($1::text='platform' or ($1='user' and user_id=$2)
          or ($1='workspace' and workspace_id=$3)
          or ($1='organization' and organization_id=$4))
    """, scope, uid, workspace, org)
    periods=("daily","monthly")
    usd=min(policy[k+"_spend_limit_usd"]-totals[k] for k in periods)
    tokens=min((policy[k+"_token_limit"]-int(totals[k+"_tokens"]) for k in periods
                if policy[k+"_token_limit"] is not None),default=None)
    return Remaining(Decimal(0) if totals["overrun"] else usd,tokens)


def _consented(rows, uid, provider):
    return {"platform", "user"} <= {r["scope_type"] for r in rows} and all(
        r["paid_enabled"] and r["explicit_consent_at"] and r["explicit_consent_by"]
        and provider in r["allowed_providers"]
        and (r["scope_type"] != "user" or r["explicit_consent_by"] == uid)
        for r in rows
    )


async def discovery_limits(conn, uid, workspace, org, providers):
    # Read once for the entire catalog. Dispatch always rechecks under locks.
    rows = await _policies(conn, uid, workspace, org, lock=False)
    approved = {p for p in providers if _consented(rows, uid, p)}
    if not approved:
        return {}
    budgets=[await _remaining(conn,uid,workspace,org,r) for r in rows]
    available=Remaining(min(b.usd for b in budgets),min((b.tokens for b in budgets if b.tokens is not None),default=None))
    return {p: available for p in approved}


async def reserve(uid, workspace, provider, model, amount, request_id, *, credential_id=None, expected_price=None, comparison=False):
    conn = await _db_conn()
    try:
        async with conn.transaction():
            await conn.execute("set local time zone 'UTC'")
            org = await provider_admission(conn, uid, workspace,comparison=comparison)
            # Acquire before the scoped SELECT so its snapshot includes any
            # newly created organization or workspace policy.
            await conn.execute("select id from private.provider_routing_policies where scope_type='platform' and scope_id='global' for update")
            rows = await _policies(conn, uid, workspace, org, lock=True)
            if not _consented(rows, uid, provider):
                raise HTTPException(403, "Paid provider disabled by policy")
            tokens=(expected_price.max_input_tokens+expected_price.max_output_tokens) if expected_price else None
            for policy in rows:
                available=await _remaining(conn,uid,workspace,org,policy)
                if not available.allows(amount,tokens):
                    raise HTTPException(403, "Provider budget unavailable")
            if request_id is None:  # Advisory preview only.
                return
            # Recheck after waiting on policy locks. A revoked or superseded
            # personal key must never authorize a fresh reservation.
            current = await conn.fetchrow("""
                select id,is_paid from private.provider_byok_credentials
                where scope_type='user' and owner_user_id=$1 and provider_key=$2
                  and revoked_at is null
                order by created_at desc,id desc limit 1 for share
            """, uid, provider)
            if not current or current["id"] != credential_id or not current["is_paid"]:
                raise HTTPException(409, "Personal provider credential changed")
            price = tariff(provider, model)
            if price != expected_price or price.cost(price.max_input_tokens, price.max_output_tokens) != amount:
                raise HTTPException(409, "Provider rates changed")
            receipt = await conn.fetchval("""
                insert into private.provider_usage_receipts
                  (user_id,workspace_id,organization_id,provider_key,model_id,is_paid_execution,
                   estimated_cost_usd,reservation_usd,request_id,settlement_status,reservation_tokens)
                values ($1,$2,$3,$4,$5,true,$6,$6,$7,'reserved',$8)
                on conflict (user_id,request_id) do nothing returning id
            """, uid, workspace, org, provider, model, amount, request_id, tokens)
            if not receipt:
                raise HTTPException(409, "Request already reserved")
            return receipt
    finally:
        await conn.close()


async def require_paid_release(uid, workspace, provider, credential_id, receipt, *, comparison=False):
    # Accounting must commit even if the caller loses access during execution.
    conn = await _db_conn()
    try:
        async with conn.transaction():
            org = await provider_admission(conn, uid, workspace,comparison=comparison)
            rows = await _policies(conn, uid, workspace, org, lock=False)
            if not _consented(rows, uid, provider) or not await conn.fetchval("""
                select 1 from private.provider_usage_receipts r
                join private.provider_byok_credentials c on c.owner_user_id=r.user_id
                  and c.provider_key=r.provider_key and c.scope_type='user'
                where r.id=$1 and r.user_id=$2 and r.workspace_id=$3
                  and r.organization_id is not distinct from $4::uuid and r.provider_key=$5
                  and c.id=$6 and c.is_paid and c.revoked_at is null
                  and r.is_paid_execution and r.settlement_status='reported'
            """, receipt,uid,workspace,org,provider,credential_id):
                raise HTTPException(403, "Provider release unavailable. Review the usage receipt.")
    finally:
        await conn.close()


async def settle(receipt, price, inputs, outputs):
    if any(type(v) is not int or not 0 <= v <= 100000000 for v in (inputs, outputs)) or not inputs:
        raise HTTPException(502, "Usage unavailable, reservation retained")
    cost = price.cost(inputs, outputs)
    conn = await _db_conn()
    try:
        updated = await conn.fetchval("""
            update private.provider_usage_receipts set input_tokens=$2,output_tokens=$3,
              estimated_cost_usd=$4,settlement_status=case when $4>reservation_usd
                or $2::integer+$3::integer>reservation_tokens then 'overrun' else 'reported' end
            where id=$1 and settlement_status='reserved' returning id
        """, receipt, inputs, outputs, cost)
        if updated != receipt:
            raise HTTPException(409, "Provider settlement unconfirmed")
    finally:
        await conn.close()
    return float(cost)
