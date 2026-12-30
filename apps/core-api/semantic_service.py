"""Private CPU embedding supervisor; model computation lives in bounded exec children."""
from contextlib import asynccontextmanager
import asyncio

from fastapi import FastAPI, HTTPException, Request
from fastapi.exceptions import RequestValidationError
from fastapi.responses import JSONResponse

from semantic_embeddings import EmbeddingBatch, EmbeddingRequest, embedding_identity
from semantic_process import SemanticHTTPBoundary, SemanticSupervisor, SemanticUnavailable, shutdown_signals


@asynccontextmanager
async def lifespan(app):
    supervisor = SemanticSupervisor(embedding_identity())
    app.state.supervisor = supervisor
    restore_signals = shutdown_signals(supervisor)
    try:
        await supervisor.start()
        yield
    finally:
        try:
            await supervisor.close()
        finally:
            restore_signals()


app = FastAPI(lifespan=lifespan, docs_url=None, redoc_url=None, openapi_url=None)
app.add_middleware(SemanticHTTPBoundary)


@app.exception_handler(RequestValidationError)
async def invalid_request(request, exc):
    # The private protocol never echoes source text in parse-error metadata.
    return JSONResponse({"detail": "Invalid bounded embedding request"}, status_code=400)


@app.get("/health")
async def health():
    if not app.state.supervisor.available():
        raise HTTPException(503, "Embedding capacity unavailable")
    # Startup was independently attested in a reaped child. Each request loads
    # and verifies its artifact again; health does not promise a cached model.
    return {"status": "ready"}


@app.post("/embed", response_model=EmbeddingBatch)
async def embeddings(body: EmbeddingRequest, request: Request):
    closed = getattr(request.state, "semantic_disconnect", None)
    if not isinstance(closed, asyncio.Task):
        raise HTTPException(503, "Embedding disconnect boundary unavailable")
    try:
        return await app.state.supervisor.embed(body, closed)
    except (SemanticUnavailable, TimeoutError, OSError, ValueError, asyncio.IncompleteReadError):
        raise HTTPException(503, "Embedding unavailable") from None

