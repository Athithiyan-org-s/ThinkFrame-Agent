"""Actual authenticated knowledge, memory, fenced local embeddings in disposable DB."""
import asyncio
import os
import secrets
from uuid import UUID, uuid4

import httpx

from main import create_app
from offline_handlers import OfflineRPC, create_offline_worker
from offline_contracts import offline_enabled
from knowledge_ingestion import offline_embedding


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
            email="knowledge-"+secrets.token_hex(12)+"@example.test"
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
                    return await api.post("/v1/knowledge",headers=headers,json={
                        "operation":operation,"workspace_id":workspace,**payload})

                text="Cobalt orchard pineapple."
                payload={"id":str(uuid4()),"title":"Disposable document","content":text,
                         "visibility":"private","media_type":"text/plain"}
                queued=await command(actor,"ingest",**payload)
                require(queued.status_code==200 and queued.json()["data"]["state"]=="queued","Knowledge enqueue failed")
                document=queued.json()["data"]["document_id"]
                same=await command(actor,"ingest",**payload)
                require(same.status_code==200 and same.json()["data"]["document_id"]==document,"Knowledge idempotency failed")
                conflict=await command(actor,"ingest",**{**payload,"content":"Changed"})
                require(conflict.status_code==409,"Knowledge changed payload accepted")
                denied=await command(other,"ingest",**{**payload,"id":str(uuid4())})
                require(denied.status_code==403,"Cross-account ingestion accepted")
                # Competing workers must share the same durable queue, not claim
                # a fixture or unrelated type and silently leave this job pending.
                thread=str(uuid4())
                created=await api.post("/v1/offline/threads",headers=actor,json={
                    "workspace_id":workspace,"id":thread,"title":"Mixed workload"})
                require(created.status_code==200,"Mixed chat thread creation failed")
                chat_id=str(uuid4())
                chat=await api.post("/v1/offline/runs",headers=actor,json={
                    "workspace_id":workspace,"id":chat_id,"thread_id":thread,
                    "prompt":"Concurrent fixture","models":["fixture/alpha"]})
                require(chat.status_code==200 and chat.json()["state"]=="queued","Mixed chat admission failed")
                second=create_offline_worker(OfflineRPC(worker_db))
                require(all(await asyncio.gather(worker.run_once(),second.run_once())),"Mixed worker claims missing")
                chat=await api.get("/v1/offline/runs/"+chat_id,headers=actor,params={"workspace_id":workspace})
                require(chat.status_code==200 and chat.json()["state"]=="succeeded"
                        and len(chat.json()["deltas"])==3,"Concurrent chat was not durable")
                ingestion=await worker.store.read(UUID(payload["id"]))
                require(ingestion is not None and ingestion.state=="succeeded" and ingestion.attempt==1
                        and ingestion.result is not None and ingestion.result["document_id"]==document,
                        "Concurrent knowledge completion missing")
                jobs=await command(actor,"ingests")
                require(jobs.status_code==200 and any(j["document_id"]==document and j["state"]=="succeeded" for j in jobs.json()["data"]),"Knowledge job not committed")
                docs=await command(actor,"documents")
                require(docs.status_code==200,"Document list failed")
                doc=next(d for d in docs.json()["data"] if d["id"]==document)
                for method in ("text","vector"):
                    found=await command(actor,"search",query=text,method=method)
                    require(found.status_code==200,"Retrieval failed")
                    cite=next(c for c in found.json()["data"] if c["document_id"]==document)
                    require(cite["revision"]==doc["revision"] and cite["ordinal"]==0 and cite["start_character"]==0 and cite["content"]==text,"Invalid citation provenance")
                    forbidden=await command(other,"search",query=text,method=method)
                    require(forbidden.status_code==403 or (forbidden.status_code==200 and not forbidden.json()["data"]),"Cross-account citation disclosed")
                memory=await command(actor,"remember",content="Use synthetic cobalt examples",visibility="private",retention_days=7)
                require(memory.status_code==200,"Memory creation failed")
                memory_id=memory.json()["data"]
                memories=await command(actor,"memories")
                require(memories.status_code==200 and any(m["id"]==memory_id for m in memories.json()["data"]),"Memory not durable")
                other_memories=await command(other,"memories")
                require(other_memories.status_code==403 or (other_memories.status_code==200 and not other_memories.json()["data"]),"Private memory disclosed")
                forgotten=await command(actor,"forget_memory",id=memory_id)
                require(forgotten.status_code==200 and forgotten.json()["data"] is True,"Memory deletion failed")
                removed=await command(actor,"forget_document",id=document)
                require(removed.status_code==200 and removed.json()["data"] is True,"Disposable document deletion failed")
                empty=await command(actor,"search",query=text,method="vector")
                require(empty.status_code==200 and not empty.json()["data"],"Deleted document still retrievable")

                # A crashed ingestion worker must not write after lease expiry.
                restart_id=uuid4()
                restart_text="Silver cedar astronomy."
                restart=await command(actor,"ingest",id=str(restart_id),title="Restart document",
                                      content=restart_text,visibility="workspace",media_type="text/plain")
                require(restart.status_code==200,"Restart fixture enqueue failed")
                restart_doc=restart.json()["data"]["document_id"]
                abandoned=uuid4()
                lease=await worker.store.claim(abandoned,2,("knowledge_ingest",))
                require(lease is not None and lease.id==restart_id and lease.fence==1,"Initial ingest lease mismatch")
                binding=worker.store.binding(lease,abandoned)
                context=await worker_db.post("/rest/v1/rpc/read_knowledge_ingest",json=binding)
                require(context.status_code==200 and context.json()["document_id"]==restart_doc,"Lease-bound read failed")
                body=context.json()
                vectors=[offline_embedding(chunk["content"]) for chunk in body["chunks"]]
                await asyncio.sleep(2.2)
                reaped=await worker_db.post("/rest/v1/rpc/reap_durable_jobs",json={"p_limit":10})
                require(reaped.status_code==200 and reaped.json()>=1,"Ingest lease was not recovered")
                stale=await worker_db.post("/rest/v1/rpc/finish_knowledge_ingest",json={
                    **binding,"p_revision":body["revision"],"p_vectors":vectors})
                require(stale.status_code==403,"Stale worker committed embedding batch")
                await asyncio.sleep(2.2)
                require(await second.run_once(),"Replacement knowledge worker found no work")
                recovered=await second.store.read(restart_id)
                require(recovered is not None and recovered.state=="succeeded"
                        and recovered.fence==2 and recovered.attempt==2
                        and recovered.result is not None and recovered.result["document_id"]==restart_doc,
                        "Recovered embedding result not durable")
                retrieval=await command(actor,"search",query=restart_text,method="vector")
                require(retrieval.status_code==200 and any(c["document_id"]==restart_doc
                        and c["content"]==restart_text for c in retrieval.json()["data"]),
                        "Recovered vectors not retrievable")
                require((await command(actor,"forget_document",id=restart_doc)).json()["data"] is True,
                        "Restart fixture removal failed")
    print("Disposable real knowledge queue, fenced local embeddings, citation provenance, private memory, tenant isolation, mixed-worker chat and ingest recovery passed")


if __name__=="__main__":
    asyncio.run(main())
