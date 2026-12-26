"""Independent Python-rendered public web entrypoint; no domain API exposure."""

from pathlib import Path

from fastapi import FastAPI
from fastapi.responses import FileResponse, HTMLResponse, Response

ASSETS = Path(__file__).resolve().parent / "public_web_assets"
HEADERS = {
    "Cache-Control": "no-store",
    "Content-Security-Policy": (
        "default-src 'none'; style-src 'self'; img-src 'self'; "
        "base-uri 'none'; form-action 'none'; frame-ancestors 'none'"
    ),
    "X-Content-Type-Options": "nosniff",
    "Referrer-Policy": "no-referrer",
}

PAGE = """<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta name="description" content="A unified workspace for AI models, agents, and workflows.">
<title>ThinkFrame</title>
<link rel="icon" href="/brand/thinkframe.svg" type="image/svg+xml">
<link rel="stylesheet" href="/assets/thinkframe-landing.css">
</head>
<body>
<div class="frame">
<header>
<a class="brand" href="/" aria-label="ThinkFrame home">
<img src="/brand/thinkframe.svg" width="36" height="36" alt="">ThinkFrame</a>
<nav aria-label="Account"><a class="button secondary" href="/login">Sign in</a>
<a class="button primary" href="/signup">Create account</a></nav>
</header>
<main>
<p class="eyebrow">Think beyond boundaries.</p>
<h1>Your AI stack.<br><span>One intelligent space.</span></h1>
<p class="description">Bring models, agents, and workflows into one workspace\u2014designed
for transparent capabilities, bounded execution, and control of your data.</p>
<div class="actions"><a class="button primary" href="/signup">Get started</a>
<a class="button secondary" href="/login">Sign in</a></div>
<section class="features" aria-label="Workspace features">
<article><h2>Model freedom</h2><p>Connect eligible models with your own API key.</p></article>
<article><h2>Agent workspace</h2><p>Bounded execution with tools, budgets, and approvals.</p></article>
<article><h2>Unified workflows</h2><p>Bring conversations, knowledge, and automation together.</p></article>
</section>
</main>
<footer><span>Privacy, safety, and provider choice in mind.</span>
<span>Early development</span></footer>
</div>
</body>
</html>
"""

CSS = """:root { color-scheme: light dark; --bg:#f7f8fc; --fg:#0f172a;
  --muted:#475569; --border:#d8deeb; --surface:#fff; --accent:#5b36b8;
  --button-text:#fff; --highlight:#0759bf; }
@media (prefers-color-scheme: dark) { :root { --bg:#101522; --fg:#e2e8f0;
  --muted:#b3bfd0; --border:#374151; --surface:#192030; --accent:#b6a2ff;
  --button-text:#171126; --highlight:#8ac1ff; } }
* { box-sizing:border-box; }
body { margin:0; background:var(--bg); color:var(--fg);
  font:1rem/1.5 system-ui,sans-serif; }
.frame { max-width:80rem; min-height:100dvh; margin:auto;
  padding:clamp(1rem,3vw,2rem); display:flex; flex-direction:column; }
header,footer,nav,.actions,.brand { display:flex; align-items:center; gap:.75rem; }
header,footer { justify-content:space-between; flex-wrap:wrap; }
.brand { font-weight:700; }
a { color:inherit; text-decoration:none; }
a:focus-visible { outline:3px solid var(--highlight); outline-offset:4px; }
.button { display:inline-flex; justify-content:center; align-items:center;
  min-height:44px; padding:.65rem 1rem; border:1px solid var(--border);
  border-radius:.75rem; font-weight:600; }
.primary { background:var(--accent); color:var(--button-text); border-color:transparent; }
.secondary { background:var(--surface); }
main { flex:1; display:flex; flex-direction:column; justify-content:center;
  text-align:center; max-width:56rem; width:100%; margin:auto; padding:1.5rem 0; }
.eyebrow { color:var(--accent); font-weight:650; margin:0; }
h1 { font-size:clamp(2.3rem,6vw,4.5rem); line-height:1.06;
  letter-spacing:-.045em; margin:.65rem 0; }
h1 span { color:var(--highlight); }
.description { max-width:38rem; margin:.75rem auto 1.25rem; color:var(--muted); }
.actions { justify-content:center; flex-wrap:wrap; }
.features { display:grid; grid-template-columns:repeat(3,minmax(0,1fr));
  gap:1rem; text-align:left; margin:clamp(1.25rem,4vh,2.5rem) 0 0; }
article { border-left:1px solid var(--border); padding-left:1rem; }
article h2 { font-size:.95rem; margin:0; }
article p { font-size:.88rem; color:var(--muted); margin:.35rem 0 0; }
footer { border-top:1px solid var(--border); padding-top:.8rem;
  font-size:.8rem; color:var(--muted); }
@media (max-width:40rem) { .features { grid-template-columns:1fr; }
  header { justify-content:center; } nav { flex-wrap:wrap; justify-content:center; } }
"""

app = FastAPI(openapi_url=None, docs_url=None, redoc_url=None)


@app.api_route("/", methods=["GET", "HEAD"], include_in_schema=False)
def landing() -> HTMLResponse:
    return HTMLResponse(PAGE, headers=HEADERS)


@app.api_route("/assets/thinkframe-landing.css", methods=["GET", "HEAD"])
def stylesheet() -> Response:
    return Response(CSS, media_type="text/css", headers=HEADERS)


@app.api_route("/brand/thinkframe.svg", methods=["GET", "HEAD"])
def logo() -> FileResponse:
    return FileResponse(
        ASSETS / "thinkframe.svg", media_type="image/svg+xml", headers=HEADERS
    )
