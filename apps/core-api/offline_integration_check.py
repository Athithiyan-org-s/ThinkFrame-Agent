"""Actual authenticated Chat/Compare, queue, gateway and cancellation in disposable DB."""
import asyncio
import os
import secrets
from uuid import UUID, uuid4

import httpx

from main import create_app
from offline_handlers import OfflineRPC, create_offline_worker
from offline_contracts import offline_enabled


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
            email="offline-"+secrets.token_hex(12)+"@example.test"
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
                prefix="/v1/offline"
                thread=str(uuid4())
                created=await api.post(prefix+"/threads",headers=actor,json={"workspace_id":workspace,"id":thread,"title":"Disposable chat"})
                require(created.status_code==200,"Chat creation failed")
                payload={"workspace_id":workspace,"id":str(uuid4()),"thread_id":thread,"prompt":"First fixture","models":["fixture/alpha"]}
                response=await api.post(prefix+"/runs",headers=actor,json=payload)
                require(response.status_code==200 and response.json()["state"]=="queued","Chat enqueue failed")
                duplicate=await api.post(prefix+"/runs",headers=actor,json=payload)
                require(duplicate.status_code==200 and duplicate.json()["id"]==payload["id"],"Chat idempotency failed")
                conflict=await api.post(prefix+"/runs",headers=actor,json={**payload,"prompt":"Changed"})
                require(conflict.status_code==409,"Changed idempotency payload accepted")
                path=prefix+"/runs/"+payload["id"]
                forbidden=await api.get(path,headers=other,params={"workspace_id":workspace})
                require(forbidden.status_code==403,"Cross-tenant run access")
                require(await worker.run_once(),"Chat worker found no eligible work")
                persisted=await worker.store.read(UUID(payload["id"]))
                result=(await api.get(path,headers=actor,params={"workspace_id":workspace})).json()
                diagnostic="missing" if persisted is None else (
                    f"state={persisted.state}, attempt={persisted.attempt}, fence={persisted.fence}, error={persisted.error_code}"
                )
                require(result["state"]=="succeeded" and len(result["deltas"])==3,
                        "Chat response not durable: "+diagnostic)
                lane=result["result"]["lanes"][0]
                require(lane["text"]=="".join(x["text"] for x in result["deltas"]) and lane["usage"]["cost_status"]=="not_applicable_synthetic","Invalid fixture usage or delta")
                next_payload={**payload,"id":str(uuid4()),"prompt":"Second fixture"}
                require((await api.post(prefix+"/runs",headers=actor,json=next_payload)).status_code==200,"Second turn enqueue")
                await worker.run_once()
                result=(await api.get(prefix+"/runs/"+next_payload["id"],headers=actor,params={"workspace_id":workspace})).json()
                require("3 context messages" in result["result"]["lanes"][0]["text"],"Persisted context not assembled")
                regen={**next_payload,"id":str(uuid4()),"regenerate_id":next_payload["id"]}
                require((await api.post(prefix+"/runs",headers=actor,json=regen)).status_code==200,"Regeneration enqueue")
                await worker.run_once()
                result=(await api.get(prefix+"/runs/"+regen["id"],headers=actor,params={"workspace_id":workspace})).json()
                require("3 context messages" in result["result"]["lanes"][0]["text"],"Regeneration duplicated context")
                compare={"workspace_id":workspace,"id":str(uuid4()),"prompt":"Compare fixture","models":["fixture/alpha","fixture/slow"]}
                require((await api.post(prefix+"/runs",headers=actor,json=compare)).status_code==200,"Comparison enqueue")
                task=asyncio.create_task(worker.run_once())
                await asyncio.sleep(0.3)
                cancel=await api.post(prefix+"/runs/"+compare["id"]+"/cancel",headers=actor,json={"workspace_id":workspace,"model":"fixture/slow"})
                require(cancel.status_code==200,"Lane cancellation")
                await asyncio.wait_for(task,timeout=15)
                result=(await api.get(prefix+"/runs/"+compare["id"],headers=actor,params={"workspace_id":workspace})).json()
                require(result["state"]=="succeeded" and result["result"]["lanes"][0]["text"] is not None
                    and result["result"]["lanes"][1]["error_code"]=="PROVIDER_STREAM_CANCELLED","Independent lane cancellation failed")
                history=(await api.get(prefix+"/runs",headers=actor,params={"workspace_id":workspace,"thread_id":thread})).json()
                require(len(history)==3,"Conversation reload lost messages")
    print("Disposable real authenticated conversation creation, idempotency, context, streaming delta persistence, regeneration, cross-account denial and independent comparison cancellation passed")


if __name__=="__main__":
    asyncio.run(main())
