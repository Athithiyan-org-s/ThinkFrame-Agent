"""Local migration profiles; only explicitly scoped secrets reach each service."""
import base64
import binascii
import json
import ipaddress
import os
import re
import sys
from pathlib import Path
from urllib.parse import urlsplit
from uuid import UUID

# Keep the OS process environment required for Python, Node and Windows.
# In particular, do not inherit provider, database, cloud or operator secrets.
OS_NAMES = frozenset({
    "PATH", "PATHEXT", "SYSTEMROOT", "WINDIR", "SYSTEMDRIVE", "COMSPEC",
    "HOME", "USERPROFILE", "APPDATA", "LOCALAPPDATA", "TEMP", "TMP", "TMPDIR",
    "LANG", "LC_ALL", "LC_CTYPE", "TERM", "COLORTERM", "PROCESSOR_ARCHITECTURE",
    "NUMBER_OF_PROCESSORS", "SSL_CERT_FILE", "SSL_CERT_DIR", "REQUESTS_CA_BUNDLE",
    "VIRTUAL_ENV", "PROGRAMFILES", "PROGRAMFILES(X86)", "PROGRAMDATA",
    "HOMEDRIVE", "HOMEPATH", "USER", "USERNAME", "LOGNAME", "XDG_CACHE_HOME",
})
READ_FLAGS = (
    "PYTHON_WORKSPACE_READS_ENABLED", "PYTHON_ACTIVE_WORKSPACE_ENABLED",
    "PYTHON_ACTIVITY_READS_ENABLED", "PYTHON_DASHBOARD_READS_ENABLED",
    "PYTHON_ORG_ACTIVITY_READS_ENABLED", "PYTHON_USAGE_READS_ENABLED",
)
WRITE_FLAGS = (
    "PYTHON_CORE_WRITES_ENABLED", "PYTHON_WORKSPACE_MUTATIONS_ENABLED",
    "PYTHON_AVATAR_MUTATIONS_ENABLED",
)
DISABLED_FLAGS = (
    "PYTHON_OFFLINE_EXECUTION_ENABLED", "PYTHON_OFFLINE_COMMANDS_ENABLED",
    "PYTHON_GEMINI_LIVE_EXECUTION_ENABLED", "PYTHON_VAULT_RUNTIME_ENABLED",
    "PYTHON_GEMINI_BYOK_ENABLED", "PYTHON_MODEL_HUB_ENABLED",
    "PYTHON_MODEL_HUB_PREFERENCES_ENABLED", "PYTHON_VAULT_CATALOG_ENABLED",
    "PYTHON_OPENROUTER_DISCOVERY_ENABLED", "PYTHON_GEMINI_DISCOVERY_ENABLED",
    "PYTHON_GROQ_DISCOVERY_ENABLED", "PYTHON_DEEPSEEK_DISCOVERY_ENABLED",
    "AI_PERSISTENT_CATALOG_ENABLED", "AI_DIRECT_DISCOVERY_ENABLED",
    "PYTHON_CATALOG_MAINTENANCE_ENABLED",
)


def local_origin(value: str) -> str:
    value = value.rstrip("/")
    try:
        url = urlsplit(value)
        if (url.scheme == "http" and url.hostname in ("127.0.0.1", "localhost")
                and url.port and not (url.username or url.password or url.path or url.query or url.fragment)):
            return value
    except ValueError:
        pass
    raise RuntimeError("An explicit loopback HTTP origin with a port is required")


def public_key(value):
    if isinstance(value, str) and value.startswith("sb_publishable_") and len(value) > 15:
        return value
    try:
        _, payload, _ = value.split(".")
        claims = json.loads(base64.urlsafe_b64decode(payload + "=" * (-len(payload) % 4)))
        if isinstance(claims, dict) and claims.get("role") == "anon":
            return value
    except (ValueError, TypeError, UnicodeError, AttributeError, binascii.Error):
        pass
    raise RuntimeError("Supply a Supabase public/anon key, never a privileged key")


def service_key(value):
    try:
        _, payload, _ = value.split(".")
        claims = json.loads(base64.urlsafe_b64decode(payload + "=" * (-len(payload) % 4)))
        if (isinstance(claims, dict) and claims.get("role") == "service_role"
                and re.fullmatch(r"[A-Za-z0-9_.-]{1,8192}", value)):
            return value
    except (ValueError, TypeError, UnicodeError, AttributeError, binascii.Error):
        pass
    raise RuntimeError("The selected private worker requires its own service-role JWT")


def base_environment(source):
    return {k: v for k, v in source.items() if k.upper() in OS_NAMES} | {
        "PYTHONUNBUFFERED": "1", "PYTHONDONTWRITEBYTECODE": "1",
    }


def operator_secret(source, name):
    value = source.get(name, "")
    if not 32 <= len(value) <= 1017 or re.fullmatch(r"[!-~]+", value) is None:
        raise RuntimeError("Configure the selected operator secret: " + name)
    return value


def maintenance_secret(source, name, *, service=False):
    """Keep mounted maintenance credentials outside caller-facing processes."""
    filename = source.get(name + "_FILE", "")
    if filename:
        path = Path(filename).expanduser()
        if source.get(name) or path.is_symlink() or not path.is_file():
            raise RuntimeError("Use one existing private maintenance credential file for " + name)
        return {name + "_FILE": str(path.resolve())}
    return {name: service_key(source.get(name, "")) if service else operator_secret(source, name)}


def https_origin(value: str) -> str:
    value = value.rstrip("/")
    try:
        url = urlsplit(value)
        host, port = url.hostname, url.port
        if (url.scheme == "https" and host
                and re.fullmatch(r"[a-z0-9](?:[a-z0-9.-]{0,251}[a-z0-9])?", host)
                and all(label and not label.startswith("-") and not label.endswith("-")
                        and len(label) <= 63 for label in host.split("."))
                and not (url.username or url.password or url.path or url.query or url.fragment)):
            canonical = "https://" + host + (f":{port}" if port not in (None, 443) else "")
            if value == canonical or (port == 443 and value == canonical + ":443"):
                return canonical
    except ValueError:
        pass
    raise RuntimeError("An explicit canonical HTTPS origin is required")


def required_value(source, name):
    value = source.get(name, "")
    if not value or len(value) > 16384 or any(c in value for c in ("\0", "\r", "\n")):
        raise RuntimeError("Configure the isolated hosted setting: " + name)
    return value


def hosted_web_profiles(args, source):
    """Independent direct-TLS Python web; no model worker or inference permission."""
    origin = https_origin(required_value(source, "SUPABASE_URL"))
    public = public_key(required_value(source, "SUPABASE_PUBLIC_KEY"))
    web_origin = https_origin(source.get("PYTHON_WEB_ORIGIN") or f"https://127.0.0.1:{args.web_port}")
    endpoint = urlsplit(web_origin)
    bind = getattr(args, "web_bind", "127.0.0.1")
    hosted_invitations = getattr(args, "hosted_invitations", False)
    if endpoint.port != args.web_port:
        raise RuntimeError("Hosted web origin must use the selected HTTPS port")
    if bind == "127.0.0.1":
        if endpoint.hostname not in ("127.0.0.1", "localhost") or hosted_invitations:
            raise RuntimeError("Hosted invitation email requires an explicitly reachable HTTPS web origin")
    else:
        try:
            address = ipaddress.IPv4Address(bind)
            if address.is_loopback or address.is_unspecified or address.is_multicast or address.is_reserved:
                raise ValueError
        except ValueError:
            raise RuntimeError("Configure one assigned IPv4 web interface") from None
        host = endpoint.hostname or ""
        if (not hosted_invitations or not getattr(args, "hosted_web", False)
                or "." not in host or host.endswith((".localhost", ".invalid", ".example", ".test"))
                or re.fullmatch(r"[0-9.]+", host)):
            raise RuntimeError("An explicit hosted invitation profile and recipient-reachable DNS origin are required")
    path = source.get("PYTHON_WEB_SESSION_DB")
    shared = source.get("PYTHON_WEB_SESSION_SHARED_DB")
    postgres = source.get("PYTHON_WEB_SESSION_POSTGRES_DSN")
    key = required_value(source, "PYTHON_WEB_SESSION_KEY")
    if sum(map(bool, (path, shared, postgres))) != 1 or not re.fullmatch(r"[0-9a-fA-F]{64}", key):
        raise RuntimeError("Configure one private encrypted session database and its 256-bit key")
    if args.web_workers > 1 and not (shared or postgres):
        raise RuntimeError("Multiple web workers require coordinated session storage")
    if postgres:
        session_env = {"PYTHON_WEB_SESSION_POSTGRES_DSN": postgres}
        if source.get("PYTHON_WEB_SESSION_POSTGRES_CA_FILE"):
            ca = Path(source["PYTHON_WEB_SESSION_POSTGRES_CA_FILE"]).expanduser().resolve()
            if not ca.is_file():
                raise RuntimeError("Configure the session database CA file")
            session_env["PYTHON_WEB_SESSION_POSTGRES_CA_FILE"] = str(ca)
    else:
        session_path = Path(shared or path).expanduser()
        if not session_path.is_absolute():
            raise RuntimeError("Session storage must be an absolute private path")
        session_name = "PYTHON_WEB_SESSION_SHARED_DB" if shared else "PYTHON_WEB_SESSION_DB"
        session_env = {session_name: str(session_path)}
    base = base_environment(source)
    common = base | {"SUPABASE_URL": origin, "SUPABASE_PUBLIC_KEY": public}
    common.update({name: "true" for name in READ_FLAGS})
    common.update({name: "false" for name in WRITE_FLAGS + DISABLED_FLAGS})
    common.update(PYTHON_GEMINI_BYOK_ENABLED="true", THINKFRAME_GEMINI_CHAT_ENABLED="false",
                  THINKFRAME_GEMINI_CONTEXT_ENABLED="false",
                  PYTHON_SEMANTIC_KNOWLEDGE_ENABLED="false", PYTHON_WEB_INVITATIONS_ENABLED="false",
                  PYTHON_INVITATIONS_ENABLED="false", THINKFRAME_LOCAL_INFERENCE_ENABLED="false",
                  THINKFRAME_LOCAL_DURABLE_ENABLED="false", THINKFRAME_WORKFLOWS_ENABLED="false",
                  THINKFRAME_APPROVALS_ENABLED="false")
    if args.enable_workspace_writes:
        # Explicit CLI selection plus existing operator write gates. Never
        # enable hosted data writes merely because the HTTPS profile is used.
        if any(source.get(name) != "true" for name in WRITE_FLAGS):
            raise RuntimeError("Hosted account writes require all existing explicit write switches")
        common.update({name: "true" for name in WRITE_FLAGS})
    core = common.copy()
    if hosted_invitations:
        if (not args.enable_workspace_writes
                or source.get("PYTHON_WEB_INVITATIONS_ENABLED") != "true"
                or source.get("PYTHON_INVITATIONS_ENABLED") != "true"
                or source.get("PYTHON_INVITATION_EMAIL_MODE") != "required"
                or https_origin(required_value(source, "PYTHON_INVITATION_APP_URL")) != web_origin):
            raise RuntimeError("Hosted invitations require explicit write, invitation, and matching HTTPS delivery settings")
        # Only the private core receives the fixed mail-provider credential.
        core.update(PYTHON_INVITATIONS_ENABLED="true",
                    PYTHON_INVITATION_EMAIL_MODE="required",
                    PYTHON_INVITATION_APP_URL=web_origin,
                    RESEND_API_KEY=required_value(source, "RESEND_API_KEY"),
                    INVITATION_FROM_EMAIL=required_value(source, "INVITATION_FROM_EMAIL"))
        common["PYTHON_WEB_INVITATIONS_ENABLED"] = "true"
    if args.gemini_connection:
        model = required_value(source, "AI_GEMINI_MODEL_ID")
        if not re.fullmatch(r"models/[A-Za-z0-9._-]{1,193}", model):
            raise RuntimeError("Configure the dedicated Gemini connection model")
        core.update(AI_GEMINI_BYOK_DSN=required_value(source, "AI_GEMINI_BYOK_DSN"), AI_GEMINI_MODEL_ID=model)
    web = common | {
        "PYTHON_WEB_HTTPS_ENABLED": "true",
        "PYTHON_WEB_ORIGIN": web_origin,
        "PYTHON_WEB_CORE_URL": f"http://127.0.0.1:{args.core_port}",
        **session_env,
        "PYTHON_WEB_SESSION_KEY": key,
    }
    return {"core": core, "web": web}


def hosted_gemini_profiles(args, source):
    """Explicit owner-provisioned hosted execution; never a local fallback."""
    flags = ("THINKFRAME_GEMINI_CHAT_ENABLED", "PYTHON_GEMINI_BYOK_ENABLED",
             "PYTHON_GEMINI_LIVE_EXECUTION_ENABLED", "PYTHON_VAULT_RUNTIME_ENABLED")
    if any(source.get(name) != "true" for name in flags):
        raise RuntimeError("Hosted Gemini requires all four existing explicit execution switches")
    if source.get("PYTHON_OFFLINE_EXECUTION_ENABLED") == "true":
        raise RuntimeError("Hosted Gemini and disposable execution must remain separate")
    origin = https_origin(required_value(source, "SUPABASE_URL"))
    worker_origin = https_origin(required_value(source, "THINKFRAME_GEMINI_WORKER_SUPABASE_URL"))
    if worker_origin != origin:
        raise RuntimeError("Hosted worker and caller core must use the same Supabase origin")
    public = public_key(required_value(source, "SUPABASE_PUBLIC_KEY"))
    service = service_key(required_value(source, "THINKFRAME_GEMINI_WORKER_SERVICE_ROLE_KEY"))
    model = required_value(source, "AI_GEMINI_MODEL_ID")
    if not re.fullmatch(r"models/[A-Za-z0-9._-]{1,193}", model):
        raise RuntimeError("Configure the existing authorized Gemini model")
    scope = {}
    for name in ("AI_GEMINI_LIVE_USER_ID", "AI_GEMINI_LIVE_WORKSPACE_ID",
                 "AI_GEMINI_LIVE_ACCOUNT_ID", "AI_GEMINI_LIVE_CREDENTIAL_ID"):
        try:
            value = UUID(required_value(source, name))
            if value.int == 0:
                raise ValueError
            scope[name] = str(value)
        except ValueError:
            raise RuntimeError("Configure the existing authorized Gemini scope: " + name) from None
    profile = Path(required_value(source, "THINKFRAME_GEMINI_TOKEN_PROFILE_FILE")).expanduser().resolve()
    if not profile.is_file():
        raise RuntimeError("Supply the operator-owned Gemini token evidence file")
    result = hosted_web_profiles(args, source)
    core, web = result["core"], result["web"]
    core.update(AI_GEMINI_MODEL_ID=model,
                AI_GEMINI_LIVE_USER_ID=scope["AI_GEMINI_LIVE_USER_ID"],
                AI_GEMINI_LIVE_WORKSPACE_ID=scope["AI_GEMINI_LIVE_WORKSPACE_ID"])
    context_flag = "true" if source.get("THINKFRAME_GEMINI_CONTEXT_ENABLED") == "true" else "false"
    for caller_environment in (core, web):
        caller_environment.update(THINKFRAME_GEMINI_CHAT_ENABLED="true", THINKFRAME_GEMINI_CONTEXT_ENABLED=context_flag)
    base = base_environment(source)
    worker = base | {name: "true" for name in flags}
    worker.update(scope)
    worker.update(
        PYTHON_OFFLINE_EXECUTION_ENABLED="false",
        THINKFRAME_GEMINI_WORKER_SUPABASE_URL=worker_origin,
        THINKFRAME_GEMINI_WORKER_SERVICE_ROLE_KEY=service,
        AI_RUNTIME_BROKER_DSN=required_value(source, "AI_RUNTIME_BROKER_DSN"),
        AI_GEMINI_MODEL_ID=model,
        THINKFRAME_GEMINI_TOKEN_PROFILE_FILE=str(profile),
    )
    return {"core": core, "web": web, "gemini-worker": worker}


def next_origin(source, port):
    local = f"http://127.0.0.1:{port}"
    # Bind locally even when the browser uses a private Codespaces forward.
    name = source.get("CODESPACE_NAME", "")
    domain = source.get("GITHUB_CODESPACES_PORT_FORWARDING_DOMAIN", "")
    forwarded = None
    if source.get("CODESPACES") == "true" and re.fullmatch(r"[a-z0-9-]+", name) and domain:
        forwarded = https_origin(f"https://{name}-{port}.{domain}")
    configured = (source.get("NEXT_PUBLIC_APP_URL") or forwarded or local).rstrip("/")
    if configured not in (local, f"http://localhost:{port}", forwarded):
        raise RuntimeError("Use the selected loopback frontend port or its Codespaces HTTPS origin for NEXT_PUBLIC_APP_URL")
    return configured


def profiles(args, source=None):
    source = dict(os.environ if source is None else source)
    if getattr(args, "hosted_gemini", False):
        return hosted_gemini_profiles(args, source)
    if getattr(args, "hosted_web", False):
        return hosted_web_profiles(args, source)
    base = base_environment(source)
    web_origin = f"http://127.0.0.1:{args.web_port}"
    core_origin = f"http://127.0.0.1:{args.core_port}"
    web = base | {"PYTHON_WEB_ORIGIN": web_origin, "PYTHON_WEB_CORE_URL": core_origin}
    if args.landing_only:
        return {"web": web}
    origin = local_origin(source.get("SUPABASE_URL") or source.get("NEXT_PUBLIC_SUPABASE_URL") or "")
    key = public_key(source.get("SUPABASE_PUBLIC_KEY") or source.get("NEXT_PUBLIC_SUPABASE_ANON_KEY") or "")
    common = base | {"SUPABASE_URL": origin, "SUPABASE_PUBLIC_KEY": key}
    common.update({name: "true" for name in READ_FLAGS})
    common.update({name: "true" if args.enable_workspace_writes else "false" for name in WRITE_FLAGS})
    common.update({name: "false" for name in DISABLED_FLAGS})
    common.update(PYTHON_SEMANTIC_KNOWLEDGE_ENABLED="true" if args.semantic else "false",
                  PYTHON_WEB_INVITATIONS_ENABLED="true" if args.enable_invitations else "false",
                  PYTHON_INVITATIONS_ENABLED="true" if args.enable_invitations else "false")
    # Gemini-only mode prevents the legacy multi-provider catalog path
    # from being implicitly enabled by the local development launcher.
    common["PYTHON_GEMINI_BYOK_ENABLED"] = "true"
    core = common.copy()
    web = common | web
    if getattr(args, "gemini_connection", False):
        dsn = source.get("AI_GEMINI_BYOK_DSN", "")
        model = source.get("AI_GEMINI_MODEL_ID", "")
        if not dsn or not re.fullmatch(r"models/[A-Za-z0-9._-]{1,193}", model):
            raise RuntimeError("Configure the dedicated Gemini BYOK writer DSN and model")
        # The existing writer validates its dedicated role and requires
        # verified TLS. Its DSN never reaches either browser-facing process.
        core.update(AI_GEMINI_BYOK_DSN=dsn, AI_GEMINI_MODEL_ID=model)
    if args.enable_invitations:
        if not args.enable_workspace_writes:
            raise RuntimeError("Invitation mutations require --enable-workspace-writes")
        core.update(PYTHON_INVITATION_EMAIL_MODE="preview",
                    PYTHON_INVITATION_APP_URL=f"http://127.0.0.1:{args.next_port}" if args.client == "next" else web_origin)
    if args.client == "python":
        path, session_key = source.get("PYTHON_WEB_SESSION_DB"), source.get("PYTHON_WEB_SESSION_KEY")
        if bool(path) != bool(session_key):
            raise RuntimeError("Configure both session storage variables or neither")
        if path:
            web.update(PYTHON_WEB_SESSION_DB=str(Path(path).expanduser().resolve()),
                       PYTHON_WEB_SESSION_KEY=session_key)
    # New Python-only modules use explicit, matching core/web flags.
    feature_flags = {
        "THINKFRAME_LOCAL_INFERENCE_ENABLED": getattr(args, "local_model", False),
        "THINKFRAME_LOCAL_DURABLE_ENABLED": getattr(args, "local_durable", False),
        "THINKFRAME_WORKFLOWS_ENABLED": getattr(args, "workflows", False),
        "THINKFRAME_WORKFLOW_SCHEDULES_ENABLED": getattr(args, "workflow_schedules", False),
        "THINKFRAME_RUST_TOOLS_ENABLED": getattr(args, "workflows", False),
        "THINKFRAME_MEDIA_STORAGE_ENABLED": bool(getattr(args, "workflows", False) and source.get("THINKFRAME_MEDIA_STORAGE_ENABLED") == "true"),
        "THINKFRAME_APPROVALS_ENABLED": getattr(args, "approvals", False),
        "THINKFRAME_TRAINING_ENABLED": getattr(args, "managed_training", False),
    }
    for flag, enabled in feature_flags.items():
        core[flag] = web[flag] = "true" if enabled else "false"
    result = {"core": core}
    if source.get("THINKFRAME_MODEL_CATALOG_ACTORS"):
        try:
            actors = [str(UUID(value.strip())) for value in source["THINKFRAME_MODEL_CATALOG_ACTORS"].split(",")]
        except ValueError:
            raise RuntimeError("Model catalog actors must be comma-separated UUIDs") from None
        core["THINKFRAME_MODEL_CATALOG_ACTORS"] = ",".join(actors)
        for name in ("THINKFRAME_MODEL_DIRS", "HF_HOME", "HF_HUB_CACHE",
                     "TRANSFORMERS_CACHE", "SENTENCE_TRANSFORMERS_HOME"):
            if source.get(name):
                core[name] = source[name]
    if getattr(args, "aai_worker", False):
        if not sys.platform.startswith("linux") or not Path("/run/thinkframe/tools/tool.sock").is_socket():
            raise RuntimeError("The AAI worker requires the isolated Linux Rust sandbox socket")
        if local_origin(source.get("THINKFRAME_AAI_WORKER_SUPABASE_URL", origin)) != origin:
            raise RuntimeError("The AAI worker must use the same local database")
        try:
            host_id = UUID(source.get("THINKFRAME_AAI_HOST_ID") or str(UUID(int=0)))
        except ValueError:
            raise RuntimeError("THINKFRAME_AAI_HOST_ID must be a physical host UUID") from None
        result["aai-worker"] = base | {
            "THINKFRAME_AAI_WORKER_ENABLED": "true",
            "THINKFRAME_RUST_TOOLS_ENABLED": "true",
            "THINKFRAME_AAI_HOST_ID": str(host_id),
            "THINKFRAME_AAI_WORKER_SUPABASE_URL": origin,
            "THINKFRAME_AAI_WORKER_SERVICE_ROLE_KEY": service_key(
                source.get("THINKFRAME_AAI_WORKER_SERVICE_ROLE_KEY", "")),
        }
    if args.client == "python":
        result["web"] = web
    if getattr(args, "local_model", False):
        # The model listener is deliberately not launched or downloaded here.
        # Supply a file path, not the token itself. Only the Python caller and
        # its isolated worker receive that path.
        token = source.get("THINKFRAME_LOCAL_MODEL_TOKEN_FILE", "")
        if not token:
            raise RuntimeError("Configure the existing local model token file")
        token_path = Path(token).expanduser().resolve()
        if not token_path.is_file():
            raise RuntimeError("Configure the existing local model token file")
        core["THINKFRAME_LOCAL_MODEL_TOKEN_FILE"] = str(token_path)
        if getattr(args, "local_durable", False):
            worker_origin = local_origin(source.get("THINKFRAME_LOCAL_WORKER_SUPABASE_URL", origin))
            if worker_origin != origin:
                raise RuntimeError("Local AI worker must use the same local database")
            result["local-worker"] = base | {
                "THINKFRAME_MODEL_CATALOG_ACTORS": core.get("THINKFRAME_MODEL_CATALOG_ACTORS", ""),
                "THINKFRAME_LOCAL_INFERENCE_ENABLED": "true",
                "THINKFRAME_LOCAL_DURABLE_ENABLED": "true",
                "THINKFRAME_LOCAL_MODEL_TOKEN_FILE": str(token_path),
                "THINKFRAME_LANGGRAPH_ENABLED": "true" if getattr(args, "langgraph", False) else "false",
                "THINKFRAME_LOCAL_WORKER_SUPABASE_URL": worker_origin,
                "THINKFRAME_LOCAL_WORKER_SERVICE_ROLE_KEY": service_key(source.get("THINKFRAME_LOCAL_WORKER_SERVICE_ROLE_KEY", "")),
            }
    if getattr(args, "workflows", False):
        if os.name == "nt":
            raise RuntimeError("Native Rust Unix-socket workflows require Linux or the existing Compose/WSL setup")
        if not Path("/run/thinkframe/tools/tool.sock").is_socket():
            raise RuntimeError("Start the existing isolated Rust tool listener first")
        worker_origin = local_origin(source.get("THINKFRAME_WORKFLOW_WORKER_SUPABASE_URL", origin))
        if worker_origin != origin:
            raise RuntimeError("Workflow worker must use the same local database")
        result["workflow-worker"] = base | {
            "THINKFRAME_WORKFLOWS_ENABLED": "true",
            "THINKFRAME_LANGGRAPH_ENABLED": "true" if getattr(args, "workflow_langgraph", False) else "false",
            "THINKFRAME_WORKFLOW_SCHEDULES_ENABLED": "true" if getattr(args,"workflow_schedules",False) else "false",
            "THINKFRAME_RUST_TOOLS_ENABLED": "true",
            "THINKFRAME_WORKFLOW_WORKER_SUPABASE_URL": worker_origin,
            "THINKFRAME_WORKFLOW_WORKER_SERVICE_ROLE_KEY": service_key(source.get("THINKFRAME_WORKFLOW_WORKER_SERVICE_ROLE_KEY", "")),
        }
        result["workflow-worker"]["THINKFRAME_MEDIA_STORAGE_ENABLED"] = core["THINKFRAME_MEDIA_STORAGE_ENABLED"]
    if getattr(args, "managed_training", False):
        if os.name == "nt" or not Path("/run/thinkframe/training/trainer.sock").is_socket():
            raise RuntimeError("Managed training requires the existing isolated supervisor socket on Linux/WSL")
        inventory = Path("/run/thinkframe/training.json")
        digest = source.get("THINKFRAME_TRAINING_REGISTRY_SHA256", "")
        secret = source.get("THINKFRAME_TRAINING_WORKER_SECRET", "")
        if (inventory.is_symlink() or not inventory.is_file() or not re.fullmatch(r"[a-f0-9]{64}", digest)
                or not secret or Path(secret).expanduser().is_symlink()):
            raise RuntimeError("Managed training requires its pinned inventory and independent worker secret file")
        secret_path = Path(secret).expanduser().resolve()
        if not secret_path.is_file():
            raise RuntimeError("Configure the existing private training worker secret file")
        worker_origin = local_origin(source.get("THINKFRAME_LOCAL_WORKER_SUPABASE_URL", origin))
        if worker_origin != origin:
            raise RuntimeError("Training worker must use the same local database")
        result["training-worker"] = base | {
            "THINKFRAME_TRAINING_ENABLED": "true", "THINKFRAME_TRAINING_REGISTRY_SHA256": digest,
            "THINKFRAME_LOCAL_WORKER_SUPABASE_URL": worker_origin,
            "THINKFRAME_LOCAL_WORKER_SERVICE_ROLE_KEY_FILE": str(secret_path),
            "PYTHON_OFFLINE_EXECUTION_ENABLED": "false",
        }
    if args.semantic:
        if sys.platform != "linux":
            raise RuntimeError("Run supervised semantic computation in the approved Linux/WSL service environment")
        semantic_limits = {}
        for name, default, low, high in (
            ("STARTUP_SECONDS", 20, 5, 30),
            ("REQUEST_SECONDS", 25, 5, 30),
            ("CPU_SECONDS", 120, 10, 180),
            ("MEMORY_MIB", 3584, 1024, 4096),
        ):
            key_name = "THINKFRAME_EMBEDDING_" + name
            raw = source.get(key_name, str(default))
            if not re.fullmatch(r"[0-9]{1,5}", raw) or not low <= int(raw) <= high:
                raise RuntimeError("Invalid configured embedding process limit")
            semantic_limits[key_name] = raw
        if int(semantic_limits["THINKFRAME_EMBEDDING_STARTUP_SECONDS"]) + int(semantic_limits["THINKFRAME_EMBEDDING_REQUEST_SECONDS"]) > 50:
            raise RuntimeError("Embedding startup plus request limits must total at most50 seconds")
        revision = source.get("AI_EMBEDDING_MODEL_REVISION", "")
        if not re.fullmatch(r"[0-9a-f]{40}", revision):
            raise RuntimeError("Configure the approved local embedding model revision")
        selected_directory = Path(source.get("AI_EMBEDDING_MODEL_DIR", "")).expanduser()
        directory = selected_directory.resolve()
        manifest_digest = source.get("AI_EMBEDDING_MODEL_MANIFEST_SHA256", "")
        manifest_path = Path(source.get("AI_EMBEDDING_MODEL_MANIFEST_FILE", "")).expanduser()
        if (selected_directory.is_symlink() or not directory.is_dir() or directory.name != revision
                or not re.fullmatch(r"[0-9a-f]{64}", manifest_digest)
                or manifest_path.is_symlink() or not manifest_path.is_file()):
            raise RuntimeError("Configure the approved local model directory and independently reviewed artifact manifest")
        manifest_path = manifest_path.resolve()
        if manifest_path == directory or directory in manifest_path.parents:
            raise RuntimeError("Keep the approved embedding manifest separate from the immutable model directory")
        worker_origin = local_origin(source.get("THINKFRAME_KNOWLEDGE_WORKER_SUPABASE_URL", origin))
        if worker_origin != origin:
            raise RuntimeError("Knowledge worker must use the same local database")
        core["AI_EMBEDDING_MODEL_REVISION"] = revision
        core["AI_EMBEDDING_MODEL_MANIFEST_SHA256"] = manifest_digest
        web["AI_EMBEDDING_MODEL_REVISION"] = revision
        web["AI_EMBEDDING_MODEL_MANIFEST_SHA256"] = manifest_digest
        result["embeddings"] = base | semantic_limits | {
            "AI_EMBEDDING_MODEL_REVISION": revision, "AI_EMBEDDING_MODEL_DIR": str(directory),
            "AI_EMBEDDING_MODEL_MANIFEST_FILE": str(manifest_path), "AI_EMBEDDING_MODEL_MANIFEST_SHA256": manifest_digest,
            "OMP_NUM_THREADS": "2", "MKL_NUM_THREADS": "2",
            "PYTHON_SEMANTIC_KNOWLEDGE_ENABLED": "true", "HF_HUB_OFFLINE": "1",
            "TRANSFORMERS_OFFLINE": "1", "HF_HUB_DISABLE_TELEMETRY": "1",
        }
        result["knowledge-worker"] = base | {
            "PYTHON_SEMANTIC_KNOWLEDGE_ENABLED": "true", "PYTHON_OFFLINE_EXECUTION_ENABLED": "false",
            "AI_EMBEDDING_MODEL_REVISION": revision, "AI_EMBEDDING_MODEL_MANIFEST_SHA256": manifest_digest,
            "THINKFRAME_KNOWLEDGE_WORKER_SUPABASE_URL": worker_origin,
            "THINKFRAME_KNOWLEDGE_WORKER_SERVICE_ROLE_KEY": service_key(source.get("THINKFRAME_KNOWLEDGE_WORKER_SERVICE_ROLE_KEY", "")),
        }
    if getattr(args, "redis_wakeup", False):
        if os.name == "nt" or not Path("/run/thinkframe/redis/redis.sock").is_socket():
            raise RuntimeError("Use the existing Redis Unix socket on Linux/WSL or Compose")
        namespace = source.get("THINKFRAME_REDIS_NAMESPACE", "local")
        if not re.fullmatch(r"[a-z0-9-]{1,40}", namespace):
            raise RuntimeError("Invalid Redis wakeup namespace")
        for service in ("core", "knowledge-worker", "local-worker", "workflow-worker", "training-worker", "aai-worker"):
            if service in result:
                result[service].update(THINKFRAME_REDIS_ENABLED="true", THINKFRAME_REDIS_NAMESPACE=namespace)
        revision=source.get("THINKFRAME_REDIS_CACHE_REVISION","")
        if revision:
            if not re.fullmatch(r"[a-f0-9]{64}",revision):
                raise RuntimeError("Invalid display cache deployment revision")
            core["THINKFRAME_REDIS_CACHE_REVISION"]=revision
    if args.maintenance:
        maintenance_origin = local_origin(source.get("PYTHON_MAINTENANCE_SUPABASE_URL", origin))
        if maintenance_origin != origin:
            raise RuntimeError("Maintenance must use the same local database")
        maintenance = base | {
            "PYTHON_MAINTENANCE_SUPABASE_URL": origin,
            "PYTHON_CATALOG_MAINTENANCE_ENABLED": "false",
        } | maintenance_secret(source, "PYTHON_MAINTENANCE_SERVICE_ROLE_KEY", service=True)
        # Only enable explicitly selected operator operations. The process
        # never schedules itself or invokes the RPCs at startup.
        for flag, secret, prerequisite in (
            ("PYTHON_AVATAR_CLEANUP_ENABLED", "AVATAR_CLEANUP_SECRET", None),
            ("PYTHON_AI_RECOVERY_ENABLED", "AI_GATEWAY_RECOVERY_SECRET", "AI_GATEWAY_RECOVERY_ENABLED"),
            ("PYTHON_DURABLE_REAPER_ENABLED", "WORKER_SECRET", "WORKER_ENABLED"),
            ("THINKFRAME_LOCAL_RETENTION_ENABLED", "THINKFRAME_LOCAL_RETENTION_SECRET", None),
            ("THINKFRAME_KNOWLEDGE_RETENTION_ENABLED", "THINKFRAME_KNOWLEDGE_RETENTION_SECRET", None),
        ):
            enabled = source.get(flag) == "true"
            maintenance[flag] = "true" if enabled else "false"
            if enabled:
                maintenance.update(maintenance_secret(source, secret))
                if prerequisite:
                    maintenance[prerequisite] = "true"
        result["maintenance"] = maintenance
    if args.client == "next":
        # The Next.js BFF receives only public Supabase configuration and
        # server adapter switches. Do not put broker or worker secrets here.
        client = base | {name: common[name] for name in READ_FLAGS + WRITE_FLAGS + DISABLED_FLAGS}
        client.update(THINKFRAME_PYTHON_PRIMARY="true", NODE_ENV="development", NEXT_PUBLIC_APP_URL=next_origin(source, args.next_port),
                      NEXT_PUBLIC_SUPABASE_URL=origin, NEXT_PUBLIC_SUPABASE_ANON_KEY=key,
                      PYTHON_CORE_URL=core_origin, PYTHON_SEMANTIC_KNOWLEDGE_ENABLED=common["PYTHON_SEMANTIC_KNOWLEDGE_ENABLED"],
                      PYTHON_INVITATIONS_ENABLED=common["PYTHON_INVITATIONS_ENABLED"])
        for name, value in feature_flags.items():
            # Availability only, never model listener tokens or worker credentials.
            client[name] = "true" if value else "false"
        if args.maintenance:
            client["PYTHON_MAINTENANCE_URL"] = f"http://127.0.0.1:{args.maintenance_port}"
            for name in ("PYTHON_AVATAR_CLEANUP_ENABLED", "PYTHON_AI_RECOVERY_ENABLED",
                         "AI_GATEWAY_RECOVERY_ENABLED", "AVATAR_CLEANUP_SECRET", "AI_GATEWAY_RECOVERY_SECRET"):
                if name in maintenance:
                    client[name] = maintenance[name]
        for name in ("THINKFRAME_WORKFLOWS_ENABLED", "THINKFRAME_WORKFLOW_SCHEDULES_ENABLED", "THINKFRAME_RUST_TOOLS_ENABLED"):
            client[name] = core.get(name, "false")
        if args.enable_invitations and client["NEXT_PUBLIC_APP_URL"].startswith("http://"):
            core["PYTHON_INVITATION_APP_URL"] = client["NEXT_PUBLIC_APP_URL"]
        result["next"] = client
    return result
