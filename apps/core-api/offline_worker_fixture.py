"""Disposable-only worker process for actual browser acceptance."""
import asyncio
import os
import signal

import httpx

from offline_contracts import offline_enabled
from offline_handlers import OfflineRPC, create_offline_worker


async def main():
    if not offline_enabled():
        raise RuntimeError("Disposable runner required")
    service=os.environ["CORE_TEST_SERVICE_KEY"]
    async with httpx.AsyncClient(base_url=os.environ["SUPABASE_URL"],timeout=5,trust_env=False,follow_redirects=False,
        headers={"apikey":service,"Authorization":"Bearer "+service}) as db:
        engine=create_offline_worker(OfflineRPC(db))
        stop=asyncio.Event()
        for signum in (signal.SIGTERM,signal.SIGINT):
            asyncio.get_running_loop().add_signal_handler(signum,stop.set)
        print("Disposable offline worker ready",flush=True)
        await engine.serve(stop)


if __name__=="__main__":
    asyncio.run(main())
