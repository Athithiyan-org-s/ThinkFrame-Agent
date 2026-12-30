"""Start the ThinkFrame Next.js frontend and private Python Core API on loopback."""

import argparse
import ipaddress
import os
import signal
import socket
import shutil
import ssl
import subprocess
import sys
import time
from pathlib import Path

import httpx

from runtime_profiles import profiles

CORE = Path(__file__).resolve().parents[1] / "apps" / "core-api"


def port(value):
    number = int(value)
    if not 1024 <= number <= 65535:
        raise argparse.ArgumentTypeError("Use a port between 1024 and 65535")
    return number


def web_bind(value):
    try:
        address = ipaddress.IPv4Address(value)
        if address.is_unspecified or address.is_multicast or address.is_reserved:
            raise ValueError
        if address.is_loopback and str(address) != "127.0.0.1":
            raise ValueError
        return str(address)
    except ValueError:
        raise argparse.ArgumentTypeError("Use one assigned IPv4 interface, never a wildcard") from None


def arguments(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--landing-only", action="store_true", help="Public landing and assets only; no Auth or core")
    parser.add_argument("--web-port", type=port, default=8010, help="Port for the Python compatibility client only")
    parser.add_argument("--core-port", type=port, default=8000)
    parser.add_argument("--enable-workspace-writes", action="store_true", help="Enable profile/workspace mutations (hosted web additionally requires existing explicit write switches)")
    parser.add_argument("--client", choices=("python", "next"),
                        help="Official Next.js frontend (default) or Python compatibility client")
    parser.add_argument("--next-port", type=port, default=3000)
    parser.add_argument("--semantic", action="store_true", help="Start the local embedding model and durable knowledge worker")
    parser.add_argument("--maintenance", action="store_true", help="Start the isolated maintenance API; does not invoke jobs")
    parser.add_argument("--maintenance-port", type=port, default=8020)
    parser.add_argument("--enable-invitations", action="store_true", help="Enable local manual invitation links; no email delivery")
    parser.add_argument("--hosted-invitations", action="store_true", help="Enable configured HTTPS invitation email, only with the hosted web profile")
    parser.add_argument("--web-bind", type=web_bind, default="127.0.0.1", help="Explicit assigned web interface; non-loopback only for the hosted invitation profile")
    parser.add_argument("--gemini-connection", action="store_true", help="Enable configured Gemini BYOK credential management; never grants inference")
    hosted = parser.add_mutually_exclusive_group()
    hosted.add_argument("--hosted-web", action="store_true", help="Operator-configured HTTPS web and private Python core; never starts inference")
    hosted.add_argument("--hosted-gemini", action="store_true", help="Explicit operator-authorized hosted Gemini core, direct-TLS web and isolated queue worker")
    parser.add_argument("--tls-cert", type=Path, help="Owner-provisioned loopback HTTPS certificate")
    parser.add_argument("--tls-key", type=Path, help="Owner-provisioned loopback HTTPS private key")
    parser.add_argument("--tls-ca", type=Path, help="CA used to verify the loopback HTTPS listener")
    parser.add_argument("--web-workers", type=int, default=1, help="Hosted TLS web worker count; shared session store required above one")
    parser.add_argument("--local-model", action="store_true", help="Enable an operator-provisioned loopback model; no model download")
    parser.add_argument("--local-durable", action="store_true", help="Start the separate local chat/team worker")
    parser.add_argument("--managed-training", action="store_true", help="Start the training broker for an existing approved isolated Unix-socket supervisor; never starts or activates a model")
    parser.add_argument("--langgraph", action="store_true", help="Use LangGraph scheduling for the local team worker")
    parser.add_argument("--aai-worker", action="store_true",
                        help="Start an isolated local AAI worker with the existing Rust sandbox")
    parser.add_argument("--workflows", action="store_true", help="Start the pure-tool workflow worker; requires existing Rust socket")
    parser.add_argument("--workflow-langgraph", action="store_true", help="Use the installed LangGraph driver for the workflow worker")
    parser.add_argument("--workflow-schedules", action="store_true", help="Enable bounded pure-tool scheduled runs")
    parser.add_argument("--approvals", action="store_true", help="Enable exact-content knowledge sharing approvals")
    parser.add_argument("--redis-wakeup", action="store_true", help="Use the existing local Unix Redis wakeup socket")
    args = parser.parse_args(argv)
    if args.client is None:
        # Preserve existing standalone landing and hosted TLS entry points.
        args.client = "python" if args.landing_only or args.hosted_web or args.hosted_gemini else "next"
    if args.hosted_invitations:
        if not args.hosted_web or not args.enable_workspace_writes or args.web_bind == "127.0.0.1":
            parser.error("--hosted-invitations requires --hosted-web, explicit workspace writes and a non-loopback --web-bind")
    elif args.web_bind != "127.0.0.1":
        parser.error("Non-loopback web binding requires the explicit hosted invitation profile")
    if not 1 <= args.web_workers <= 8:
        parser.error("--web-workers must be between 1 and 8")
    if args.hosted_gemini or args.hosted_web:
        if (args.landing_only or args.client != "python" or args.semantic or args.maintenance
                or args.local_model or args.local_durable or args.langgraph or args.aai_worker or args.workflows
                or args.workflow_schedules or args.approvals or args.redis_wakeup or args.managed_training
                or args.enable_invitations or (args.hosted_gemini and args.enable_workspace_writes)):
            parser.error("Hosted profiles are isolated from local workers and loopback invitation preview")
        for name in ("tls_cert", "tls_key", "tls_ca"):
            value = getattr(args, name)
            if value is None or not value.expanduser().is_file():
                parser.error("Hosted HTTPS requires --tls-cert, --tls-key and --tls-ca")
            setattr(args, name, value.expanduser().resolve())
    elif args.tls_cert or args.tls_key or args.tls_ca or args.web_workers != 1:
        parser.error("TLS and multiple web workers require the explicit hosted profile")
    if args.workflow_schedules and not args.workflows:
        parser.error('--workflow-schedules requires --workflows')
    if args.workflow_langgraph and not args.workflows:
        parser.error("--workflow-langgraph requires --workflows")
    if args.local_durable and not args.local_model:
        parser.error("--local-durable requires --local-model")
    if args.langgraph and not args.local_durable:
        parser.error("--langgraph requires --local-durable")
    if args.redis_wakeup and not (args.semantic or args.local_durable or args.aai_worker or args.workflows or args.managed_training):
        parser.error("--redis-wakeup requires a worker profile")
    if args.landing_only and (args.enable_workspace_writes or args.enable_invitations or args.semantic
                              or args.maintenance or args.gemini_connection or args.local_model
                              or args.local_durable or args.langgraph or args.aai_worker or args.workflows or args.approvals
                              or args.redis_wakeup or args.managed_training or args.client != "python"):
        parser.error("Optional services require the authenticated local runtime")
    ports = [args.next_port if args.client == "next" else args.web_port]
    if not args.landing_only:
        ports.append(args.core_port)
    if args.semantic:
        ports.append(8030)
    if args.maintenance:
        ports.append(args.maintenance_port)
    if len(set(ports)) != len(ports):
        parser.error("Service ports must differ")
    args.ports = ports
    return args


def environment(args, source=None):
    """Compatibility helper for the standalone Python frontend environment."""
    compatibility = argparse.Namespace(**vars(args))
    compatibility.client = "python"
    return profiles(compatibility, source)["web"]


def require_port(number, *, host="127.0.0.1"):
    try:
        with socket.socket() as sock:
            sock.bind((host, number))
    except OSError:
        raise RuntimeError(f"Local port {number} is already in use") from None


def start(module, number, env, *, workers=1, tls=None, host="127.0.0.1", graceful_seconds=None):
    command = [sys.executable, "-m", "uvicorn", module, "--host", host, "--port", str(number),
               "--workers", str(workers), "--no-access-log", "--no-proxy-headers"]
    if graceful_seconds is not None:
        command += ["--timeout-graceful-shutdown", str(graceful_seconds)]
    if tls:
        certificate, key = tls
        command += ["--ssl-certfile", str(certificate), "--ssl-keyfile", str(key)]
    return subprocess.Popen(command, cwd=CORE, env=env)


def ready(process, number, path, check, *, seconds=30, origin=None, verify=True):
    deadline = time.monotonic() + seconds
    origin = origin or f"http://127.0.0.1:{number}"
    with httpx.Client(timeout=2, trust_env=False, follow_redirects=False, verify=verify) as client:
        while time.monotonic() < deadline:
            if process.poll() is not None:
                raise RuntimeError(f"Service on port {number} stopped during startup")
            try:
                response = client.get(origin + path)
                if response.status_code == 200 and check(response):
                    return
            except (httpx.HTTPError, ValueError):
                pass
            time.sleep(0.25)
    raise RuntimeError(f"Service on port {number} did not become ready; verify local configuration")


def start_worker(module, env):
    return subprocess.Popen([sys.executable, "-m", module], cwd=CORE, env=env)


def start_next(number, env):
    # Invoke Node directly rather than a Windows shell/batch command.
    node = shutil.which("node", path=env.get("PATH", env.get("Path")))
    web = CORE.parent / "web"
    cli = web / "node_modules" / "next" / "dist" / "bin" / "next"
    if not node or not cli.is_file():
        raise RuntimeError("Install the apps/web frontend dependencies before using --client next")
    # Next.js loads local dotenv files itself. Do not claim process isolation
    # if those files can reintroduce the parent application's secrets.
    if any((web / name).exists() for name in (".env", ".env.local", ".env.development", ".env.development.local")):
        raise RuntimeError("Move web dotenv settings to the parent environment for the isolated launcher")
    return subprocess.Popen([node, str(cli), "dev", "--hostname", "127.0.0.1",
                             "--port", str(number)], cwd=web, env=env)


def stop(processes):
    for process in reversed(processes):
        if process.poll() is None:
            process.terminate()
    for process in reversed(processes):
        try:
            process.wait(timeout=5)
        except subprocess.TimeoutExpired:
            process.kill()
            process.wait()


def interrupt(_signal, _frame):
    raise KeyboardInterrupt


def main(argv=None):
    args = arguments(argv)
    processes = []
    signal.signal(signal.SIGTERM, interrupt)
    try:
        environments = profiles(args)
        for number in args.ports:
            require_port(number, host=args.web_bind if args.client == "python" and number == args.web_port else "127.0.0.1")
        if not args.landing_only:
            core = start("main:app", args.core_port, environments["core"])
            processes.append(core)
            ready(core, args.core_port, "/ready", lambda response: response.json() == {"status": "ready"})
        if args.semantic:
            embeddings = start("semantic_service:app", 8030, environments["embeddings"], workers=1, graceful_seconds=20)
            processes.append(embeddings)
            ready(embeddings, 8030, "/health", lambda response: response.json().get("status") == "ready", seconds=45)
            processes.append(start_worker("semantic_worker", environments["knowledge-worker"]))
        if args.local_durable:
            processes.append(start_worker("local_run_worker", environments["local-worker"]))
        if args.aai_worker:
            processes.append(start_worker("aai_worker", environments["aai-worker"]))
        if args.workflows:
            processes.append(start_worker("workflow_worker", environments["workflow-worker"]))
        if args.managed_training:
            processes.append(start_worker("training_worker", environments["training-worker"]))
        if args.maintenance:
            maintenance = start("maintenance_api:app", args.maintenance_port, environments["maintenance"])
            processes.append(maintenance)
            ready(maintenance, args.maintenance_port, "/health", lambda response: response.json().get("status") == "ready")
        if args.client == "next":
            frontend = start_next(args.next_port, environments["next"])
            processes.append(frontend)
            ready(frontend, args.next_port, "/api/health", lambda response: response.json().get("data", {}).get("service") == "web", seconds=120)
            print(f"Official ThinkFrame Next.js frontend: {environments['next']['NEXT_PUBLIC_APP_URL']}", flush=True)
        else:
            tls = (args.tls_cert, args.tls_key) if args.hosted_gemini or args.hosted_web else None
            trust = ssl.create_default_context(cafile=str(args.tls_ca)) if tls else True
            web = start("public_web:app" if args.landing_only else "python_web:app", args.web_port, environments["web"],
                        workers=args.web_workers, tls=tls, host=args.web_bind)
            processes.append(web)
            ready(web, args.web_port, "/" if args.landing_only else "/health",
                  lambda response: "ThinkFrame" in response.text if args.landing_only else response.json().get("service") == "python-web-preview",
                  origin=environments["web"].get("PYTHON_WEB_ORIGIN"), verify=trust)
            if args.hosted_gemini:
                # Start dispatch only after both caller-facing services are ready.
                # The worker still enforces the existing scope, quota, lease,
                # credential claim, evidence and independent receipt boundaries.
                processes.append(start_worker("gemini_chat_worker", environments["gemini-worker"]))
            print("ThinkFrame Python compatibility frontend: " + environments["web"]["PYTHON_WEB_ORIGIN"], flush=True)
        if not args.landing_only:
            print(f"Private Python Core API: http://127.0.0.1:{args.core_port}", flush=True)
        while all(process.poll() is None for process in processes):
            time.sleep(0.5)
        raise RuntimeError("A ThinkFrame service stopped unexpectedly")
    except KeyboardInterrupt:
        return 0
    except (RuntimeError, OSError) as exc:
        # No child environment or credentials are printed.
        print(str(exc), file=sys.stderr)
        return 1
    finally:
        stop(processes)


if __name__ == "__main__":
    sys.exit(main())
