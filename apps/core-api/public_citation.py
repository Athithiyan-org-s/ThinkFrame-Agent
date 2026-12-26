"""Opt-in bibliography lookup. No model-generated argument or supplied URL."""
import asyncio
from hashlib import sha256
import json
import os
from typing import Literal
from urllib.parse import quote

import httpx
from fastapi import HTTPException
from pydantic import BaseModel, ConfigDict, Field, StrictBool, model_validator


DOI_PATTERN = r"^10\.[0-9]{4,9}/[A-Za-z0-9][A-Za-z0-9._():;-]{0,159}$"


class CitationGrant(BaseModel):
    model_config = ConfigDict(extra="forbid", strict=True)
    agent: Literal["answer","analyze"]
    tool: Literal["crossref_work","datacite_record"]
    doi: str = Field(pattern=DOI_PATTERN, repr=False)
    consent: StrictBool

    @model_validator(mode="after")
    def confirmed(self):
        if not self.consent:
            raise ValueError("Public lookup requires consent")
        return self


def display(value, limit):
    if not isinstance(value,str) or not value.strip() or not value.isprintable():
        raise ValueError()
    return " ".join(value.split())[:limit]


# Bound requests even when the external service is slow.
capacity = asyncio.Semaphore(2)


async def citation(workspace, grant: CitationGrant):
    datacite = grant.tool == "datacite_record"
    prefix = "THINKFRAME_DATACITE" if datacite else "THINKFRAME_CROSSREF"
    if os.getenv(prefix+"_ENABLED") != "true" or str(workspace) != os.getenv(prefix+"_WORKSPACE"):
        raise HTTPException(404, "Citation lookup unavailable")
    try:
        async with asyncio.timeout(8), capacity, httpx.AsyncClient(
            timeout=5, follow_redirects=False, trust_env=False,
            headers={"Accept":"application/json","Accept-Encoding":"identity","User-Agent":"ThinkFrame/1.0"},
        ) as http:
            base = "https://api.datacite.org/dois/" if datacite else "https://api.crossref.org/works/"
            url = base + quote(grant.doi,safe="/")
            async with http.stream("GET",url) as response:
                if (response.status_code!=200 or response.headers.get("content-encoding","identity")!="identity"
                        or response.headers.get("content-type","").split(";")[0] not in {"application/json","application/vnd.api+json"}):
                    raise ValueError()
                raw = bytearray()
                async for block in response.aiter_raw():
                    if len(raw)+len(block)>262144:
                        raise ValueError()
                    raw.extend(block)
        result=json.loads(raw)
        record = datacite_record(result,grant) if datacite else crossref_record(result,grant)
        record["snapshot"]=sha256(json.dumps(record,sort_keys=True).encode()).hexdigest()
        return record
    except (TimeoutError,httpx.HTTPError,KeyError,IndexError,AttributeError,ValueError,TypeError,RecursionError):
        raise HTTPException(503,"Public citation unavailable") from None


def crossref_record(result,grant):
    work=result["message"]
    if (result["status"]!="ok" or result["message-type"]!="work"
            or work["DOI"].lower()!=grant.doi.lower() or not isinstance(work["title"],list)):
        raise ValueError()
    record={"doi":grant.doi,"title":display(work["title"][0],300)}
    if work.get("publisher"):
        record["publisher"]=display(work["publisher"],140)
    if work.get("issued"):
        year=work["issued"]["date-parts"][0][0]
        if type(year) is int and 1000<=year<=9999:
            record["year"]=year
    authors=[]
    for person in work.get("author",[])[:4]:
        name=person.get("family") or person.get("name")
        if name:
            authors.append(display(name,70))
    if authors:
        record["authors"]=", ".join(authors)
    return record


def datacite_record(result,grant):
    data = result["data"]
    attrs = data["attributes"]
    if (data["type"]!="dois" or data["id"].lower()!=grant.doi.lower()
            or attrs["doi"].lower()!=grant.doi.lower() or attrs["state"]!="findable"
            or not isinstance(attrs["titles"],list) or not isinstance(attrs["creators"],list)):
        raise ValueError()
    record = {"doi":grant.doi, "title":display(attrs["titles"][0]["title"],300)}
    if attrs.get("publisher"):
        record["publisher"] = display(attrs["publisher"],140)
    year = attrs.get("publicationYear")
    if type(year) is int and 1000<=year<=9999:
        record["year"] = year
    creators = [display(person.get("familyName") or person["name"],70)
                for person in attrs["creators"][:4]]
    if creators:
        record["authors"] = ", ".join(creators)
    return record
