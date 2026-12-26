"""Actual disposable authenticated agent definition and worker acceptance."""
import asyncio
import os
import secrets
from uuid import uuid4

import httpx

from main import create_app
from offline_contracts import offline_enabled
from offline_handlers import OfflineRPC, create_offline_worker


def require(value,message):
    if not value:
        raise RuntimeError(message)


async def main():
    os.environ["PYTHON_OFFLINE_EXECUTION_ENABLED"]="true"
    require(offline_enabled(),"Disposable offline guard")
    origin=os.environ["SUPABASE_URL"]
    public=os.environ["SUPABASE_PUBLIC_KEY"]
    service=os.environ["CORE_TEST_SERVICE_KEY"]
    service_headers={"apikey":service,"Authorization":"Bearer "+service}
    async with httpx.AsyncClient(base_url=origin,timeout=10,trust_env=False,follow_redirects=False) as db:
        accounts=[]
        for _ in range(2):
            email="agent-"+secrets.token_hex(12)+"@example.test"
            password=secrets.token_urlsafe(32)
            user=await db.post("/auth/v1/admin/users",headers=service_headers,
                json={"email":email,"password":password,"email_confirm":True})
            require(user.is_success,"Fixture registration failed")
            auth=await db.post("/auth/v1/token",params={"grant_type":"password"},headers={"apikey":public},
                json={"email":email,"password":password})
            require(auth.is_success,"Fixture login failed")
            token=auth.json()["access_token"]
            workspaces=await db.get("/rest/v1/workspaces",headers={"apikey":public,"Authorization":"Bearer "+token},
                params={"select":"id","kind":"eq.personal"})
            require(workspaces.is_success and len(workspaces.json())==1,"Personal workspace missing")
            accounts.append(({"Authorization":"Bearer "+token},workspaces.json()[0]["id"]))
        actor,workspace=accounts[0]
        other,_=accounts[1]
        async with httpx.AsyncClient(base_url=origin,timeout=5,trust_env=False,follow_redirects=False,headers=service_headers) as worker_db:
            worker=create_offline_worker(OfflineRPC(worker_db))
            async with httpx.AsyncClient(transport=httpx.ASGITransport(app=create_app()),base_url="http://core.test",timeout=15) as api:
                async def command(headers,operation,**payload):
                    return await api.post("/v1/agents",headers=headers,json={"operation":operation,"workspace_id":workspace,**payload})
                agent=str(uuid4())
                config={"id":agent,"expected_version":0,"title":"Synthetic agent","instructions":"Use short examples",
                    "model":"fixture/alpha","step_limit":3,"unit_limit":16000,"timeout_seconds":60}
                saved=await command(actor,"save",**config)
                require(saved.status_code==200 and saved.json()["data"]["version"]==1,"Agent save failed")
                same=await command(actor,"save",**config)
                require(same.status_code==200 and same.json()["data"]["version"]==1,"Save idempotency")
                revised=await command(actor,"save",**{**config,"title":"Updated","expected_version":1})
                require(revised.status_code==200 and revised.json()["data"]["version"]==2,"Version update failed")
                denied=await command(other,"agents")
                require(denied.status_code==403,"Cross-account definition disclosure")
                run_id=str(uuid4())
                body={"id":run_id,"agent_id":agent,"agent_version":1,"prompt":"Draft a fixture"}
                queued=await command(actor,"submit",**body)
                require(queued.status_code==200 and queued.json()["data"]["state"]=="queued","Agent admission failed")
                require((await command(actor,"submit",**body)).status_code==200,"Run idempotency failed")
                require(await worker.run_once(),"Agent job not claimed")
                done=await command(actor,"read",id=run_id)
                result=done.json().get("data",{})
                require(done.status_code==200 and result["state"]=="succeeded" and result["agent_version"]==1
                    and [s["action"] for s in result["steps"]]==["draft","review","finalize"]
                    and result["result"]["completed_steps"]==3,"Agent run not durable")
                require((await command(other,"read",id=run_id)).status_code==403,"Cross-account run disclosure")
                cancelled_id=str(uuid4())
                require((await command(actor,"submit",**{**body,"id":cancelled_id})).status_code==200,"Cancel fixture failed")
                cancelled=await command(actor,"cancel",id=cancelled_id)
                require(cancelled.status_code==200 and cancelled.json()["data"]["status"]=="CANCELLED","Agent cancellation failed")
                limited=await command(actor,"save",**{**config,"id":str(uuid4()),"unit_limit":1024})
                require(limited.status_code==200,"Budget fixture save failed")
                budget_id=str(uuid4())
                require((await command(actor,"submit",id=budget_id,agent_id=limited.json()["data"]["id"],
                    agent_version=1,prompt="Budget bound")).status_code==200,"Budget fixture enqueue failed")
                require(await worker.run_once(),"Budget job not claimed")
                exhausted=await command(actor,"read",id=budget_id)
                require(exhausted.status_code==200 and exhausted.json()["data"]["state"]=="failed"
                    and exhausted.json()["data"]["error_code"]=="AGENT_BUDGET_EXHAUSTED"
                    and not exhausted.json()["data"]["steps"],"Agent budget not enforced before dispatch")
    print("Disposable versioned agent, synthetic gateway DAG, fenced steps, budget, cancellation and tenant isolation passed.")


if __name__=="__main__":
    asyncio.run(main())
