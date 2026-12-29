locals {
  public_env = {
    SUPABASE_URL        = var.supabase_origin
    SUPABASE_PUBLIC_KEY = var.supabase_public_key
  }
  metrics_env = var.metrics_token_file == "" ? {} : {
    THINKFRAME_METRICS_ENABLED    = "true"
    THINKFRAME_METRICS_TOKEN_FILE = "/run/secrets/metrics-token"
  }
  metrics_mount = var.metrics_token_file == "" ? [] : [{
    source = var.metrics_token_file
    target = "/run/secrets/metrics-token"
    ro     = true
  }]
  local_model_enabled = var.local_model != null
  durable_enabled = try(var.local_model.durable, false)
  semantic_enabled = var.semantic_model != null
  local_engine = try(var.local_model.backend == "gguf" ? "llama.cpp" : "transformers", "")
  registry_env = var.local_registry == null ? {} : {
    THINKFRAME_LOCAL_REGISTRY_FILE = "/run/secrets/model-registry"
    THINKFRAME_LOCAL_REGISTRY_SHA256 = var.local_registry.sha256
  }
  listener_env = var.local_registry == null ? {} : {
    THINKFRAME_BIND_ARTIFACT = "true"
    THINKFRAME_REGISTRY_ENGINE = local.local_engine
    THINKFRAME_REGISTRY_DEVICE = local.model_device
    THINKFRAME_REGISTRY_ARTIFACT = try(var.local_model.sha256, "")
  }
  registry_mount = var.local_registry == null ? [] : [
    {source=var.local_registry.path,target="/run/secrets/model-registry",ro=true}
  ]
  local_flags = {
    THINKFRAME_DISTRIBUTED_SPECIALISTS = tostring(var.distributed_specialists)
    THINKFRAME_PNG_OCR = tostring(var.png_ocr && var.pdf_socket_dir != "")
    THINKFRAME_PDF_OCR = tostring(var.pdf_ocr && var.pdf_socket_dir != "")
    THINKFRAME_PDF_PREVIEW = tostring(var.pdf_socket_dir != "")
    THINKFRAME_SCHEDULED_OBJECTIVES = tostring(var.enable_scheduled_objectives)
    THINKFRAME_LOCAL_INFERENCE_ENABLED = tostring(local.local_model_enabled)
    THINKFRAME_LOCAL_DURABLE_ENABLED   = tostring(local.durable_enabled)
    THINKFRAME_DURABLE_TOOL_GRANTS = tostring(local.durable_enabled && var.enable_tools && var.durable_tool_grants)
    THINKFRAME_LANGGRAPH_ENABLED       = tostring(try(var.local_model.langgraph, false))
    THINKFRAME_WORKFLOWS_ENABLED       = tostring(var.enable_workflows)
    THINKFRAME_WORKFLOW_SCHEDULES_ENABLED = tostring(var.enable_workflow_schedules)
    THINKFRAME_RUST_TOOLS_ENABLED      = tostring(var.enable_tools)
    THINKFRAME_APPROVALS_ENABLED       = tostring(var.enable_approvals)
    PYTHON_SEMANTIC_KNOWLEDGE_ENABLED   = tostring(local.semantic_enabled)
    AI_EMBEDDING_MODEL_REVISION         = try(var.semantic_model.revision, "")
    AI_EMBEDDING_MODEL_MANIFEST_SHA256   = try(var.semantic_model.manifest_sha256, "")
  }
  read_flags = {
    PYTHON_WORKSPACE_READS_ENABLED = "true"
    PYTHON_ACTIVE_WORKSPACE_ENABLED = "true"
    PYTHON_ACTIVITY_READS_ENABLED = "true"
    PYTHON_DASHBOARD_READS_ENABLED = "true"
    PYTHON_ORG_ACTIVITY_READS_ENABLED = "true"
    PYTHON_USAGE_READS_ENABLED = "true"
  }
  write_flags = {
    PYTHON_CORE_WRITES_ENABLED = tostring(var.enable_workspace_writes)
    PYTHON_WORKSPACE_MUTATIONS_ENABLED = tostring(var.enable_workspace_writes)
    PYTHON_AVATAR_MUTATIONS_ENABLED = tostring(var.enable_workspace_writes)
  }
  invitation_flags = {
    PYTHON_INVITATIONS_ENABLED = tostring(var.enable_invitations)
    PYTHON_WEB_INVITATIONS_ENABLED = tostring(var.enable_invitations)
  }
  redis_mount = var.enable_coordination ? [{source=var.redis_socket_dir,target="/run/thinkframe/redis",ro=true}] : []
  token_mount = local.local_model_enabled ? [{source=var.local_model.token_file,target="/run/secrets/local-model-token",ro=true}] : []
  local_token_env = local.local_model_enabled ? merge(local.registry_env, local.pool_env, local.pool_access, {
    THINKFRAME_LOCAL_MODEL_TOKEN_FILE = "/run/secrets/local-model-token"
    THINKFRAME_LOCAL_ENGINE = local.local_engine
    THINKFRAME_LOCAL_DEVICE = local.model_device
    THINKFRAME_GPU_UUID = try(var.accelerators["local-model"].uuid,"")
    THINKFRAME_LOCAL_ARTIFACT_SHA256 = var.local_model.sha256
  }) : {}
  worker_base = {
    PYTHON_OFFLINE_EXECUTION_ENABLED = "false"
    THINKFRAME_REDIS_ENABLED = tostring(var.enable_coordination)
    THINKFRAME_REDIS_NAMESPACE = var.environment
  }
  grpc_client_mounts = var.grpc_tls == null ? [] : [
    {source=var.grpc_tls.ca,target="/run/tls/ca.pem",ro=true},
    {source=var.grpc_tls.client_cert,target="/run/tls/client.pem",ro=true},
    {source=var.grpc_tls.client_key,target="/run/tls/client.key",ro=true}
  ]
  grpc_client_env = var.grpc_tls == null ? {} : {
    THINKFRAME_GRPC_ADDRESS = "127.0.0.1:50051"
    THINKFRAME_GRPC_CA = "/run/tls/ca.pem"
    THINKFRAME_GRPC_CLIENT_CERT = "/run/tls/client.pem"
    THINKFRAME_GRPC_CLIENT_KEY = "/run/tls/client.key"
  }
  core_mounts = concat(local.orcid_mounts, local.metrics_mount, local.token_mount, local.registry_mount, local.state_reader, local.selection_writer,
    var.pdf_socket_dir != "" ? [{source=var.pdf_socket_dir,target="/run/thinkframe/pdf",ro=true}] : [],
    var.enable_coordination ? [{ source = var.redis_socket_dir, target = "/run/thinkframe/redis", ro = true }] : [],
    var.enable_tools ? [{ source = var.tool_socket_dir, target = "/run/thinkframe/tools", ro = true }] : []
  )
  base_services = {
    core = {
      network = "host"
      command = ["python", "-m", "uvicorn", "main:app", "--host", "127.0.0.1", "--port", "8000", "--no-access-log", "--no-proxy-headers"]
      env = merge(local.public_env, local.training_flags, local.neural_flags, local.research_flags, local.delivery_flags, local.speech_flags, local.metrics_env, local.read_flags, local.write_flags, local.invitation_flags, local.local_flags, local.local_token_env, local.pool_roles, {
        PYTHON_INVITATION_EMAIL_MODE = "preview"
        PYTHON_INVITATION_APP_URL = local.frontend_origin
        PYTHON_OFFLINE_EXECUTION_ENABLED      = "false"
        PYTHON_GEMINI_BYOK_ENABLED            = "false"
        PYTHON_GEMINI_LIVE_EXECUTION_ENABLED  = "false"
        PYTHON_VAULT_RUNTIME_ENABLED         = "false"
        THINKFRAME_REDIS_ENABLED             = tostring(var.enable_coordination)
        THINKFRAME_REDIS_NAMESPACE           = var.environment
        THINKFRAME_REDIS_CACHE_REVISION      = var.redis_cache_revision
        THINKFRAME_RUST_TOOLS_ENABLED        = tostring(var.enable_tools)
      })
      mounts = concat(local.core_mounts,local.neural_registry)
      memory = 512
    }
    gateway = {
      network = "host"
      command = []
      env = merge(local.metrics_env, local.grpc_client_env, {
        THINKFRAME_GATEWAY_LISTEN          = "127.0.0.1:8080"
        THINKFRAME_GATEWAY_UPSTREAM        = "http://127.0.0.1:8000"
        THINKFRAME_GATEWAY_TRANSPORT       = var.grpc_tls == null ? "http" : "grpc"
        THINKFRAME_GATEWAY_WRITES_ENABLED  = tostring(var.enable_workspace_writes || var.enable_approvals || var.enable_workflows || local.local_model_enabled || local.semantic_enabled || var.training != null)
        THINKFRAME_GATEWAY_STREAMS_ENABLED = "true"
        THINKFRAME_GATEWAY_LOCAL_AI_ENABLED = tostring(local.local_model_enabled)
      })
      mounts = concat(local.metrics_mount,local.grpc_client_mounts)
      memory = 128
    }
  }
  optional_services = {
    for name, service in {
      redis = {
        network = "none"
        command = ["redis-server", "--port", "0", "--unixsocket", "/run/thinkframe/redis/redis.sock", "--unixsocketperm", "600", "--save", "", "--appendonly", "no", "--maxmemory", "16mb", "--maxmemory-policy", "allkeys-lru",
          "--user", "default", "reset", "on", "nopass", "+ping", "+client|setinfo", "+multi", "+exec", "+discard",
          "(~thinkframe:${var.environment}:job-wakeup:v1 +lpush +ltrim +expire +blpop)",
          "(~thinkframe:${var.environment}:display-health:v1:* +getrange +set)"]
        env     = {}
        mounts  = [{ source = var.redis_socket_dir, target = "/run/thinkframe/redis", ro = false }]
        memory  = 64
      }
      pdf = {
        network = "none"
        command = []
        env = {}
        mounts = [{source=var.pdf_socket_dir,target="/run/thinkframe/pdf",ro=false}]
        memory = 192
      }
      tools = {
        network = "none"
        command = []
        env     = {}
        mounts  = [{ source = var.tool_socket_dir, target = "/run/thinkframe/tools", ro = false }]
        memory  = 64
      }
    } : name => service if (name == "redis" && var.enable_coordination) || (name == "tools" && var.enable_tools) || (name == "pdf" && var.pdf_socket_dir != "")
  }
  ai_services = merge(
    local.local_model_enabled ? {
      "local-model" = {
        network = "host"
        command = []
        env = merge(local.listener_env, local.pool_env, var.local_model.backend == "gguf" ? {
          THINKFRAME_LOCAL_MODEL_SHA256 = var.local_model.sha256
          THINKFRAME_LOCAL_GPU_LAYERS = "0"
        } : {
          THINKFRAME_TORCH_MODEL_MANIFEST_SHA256 = var.local_model.sha256
          THINKFRAME_TORCH_DEVICE = "cpu"
        })
        mounts = concat(local.token_mount, local.pool_mounts, var.local_model.backend == "gguf" ? [
          {source=var.local_model.artifact,target="/models/model.gguf",ro=true}
        ] : [
          {source=var.local_model.artifact,target="/models/approved",ro=true},
          {source=var.local_model.manifest,target="/models/manifest.json",ro=true}
        ])
        memory = 8192
      }
    } : {},
    local.durable_enabled ? {
      "local-worker" = {
        network = "host"
        command = ["python","-m","local_run_worker"]
        env = merge(local.worker_base,local.worker_metrics_env, local.local_flags, local.local_token_env, local.worker_pool_env, {
          THINKFRAME_LOCAL_WORKER_SUPABASE_URL = var.supabase_origin
          THINKFRAME_LOCAL_WORKER_SERVICE_ROLE_KEY_FILE = "/run/secrets/worker-role"
        })
        mounts = concat(local.redis_mount,local.metrics_mount,local.token_mount,local.registry_mount,local.state_reader,
          local.auto_scope == null ? [] : local.selection_writer,
          var.enable_tools && var.durable_tool_grants ? [{source=var.tool_socket_dir,target="/run/thinkframe/tools",ro=true}] : [],[
          {source=lookup(var.worker_secret_files,"local-worker",""),target="/run/secrets/worker-role",ro=true}
        ])
        memory = 512
      }
    } : {},
    var.distributed_specialists ? {
      "local-specialist" = {
        network = "host"
        command = ["python","-m","specialist_worker"]
        env = merge(local.worker_base,local.local_flags,local.local_token_env,{
          THINKFRAME_LOCAL_WORKER_SUPABASE_URL = var.supabase_origin
          THINKFRAME_LOCAL_WORKER_SERVICE_ROLE_KEY_FILE = "/run/secrets/worker-role"
        })
        mounts = concat(local.token_mount,local.registry_mount,local.state_reader,[
          {source=lookup(var.worker_secret_files,"local-specialist",""),target="/run/secrets/worker-role",ro=true}
        ])
        memory = 384
      }
    } : {},
    var.enable_workflows ? {
      "workflow-worker" = {
        network = "host"
        command = ["python","-m","workflow_worker"]
        env = merge(local.worker_base,local.worker_metrics_env,local.local_flags,{
          THINKFRAME_WORKFLOW_CHECKPOINTS = tostring(var.workflow_checkpoints)
          THINKFRAME_LANGGRAPH_ENABLED = tostring(var.workflow_langgraph)
          THINKFRAME_MEDIA_STORAGE_ENABLED = local.speech_flags.THINKFRAME_MEDIA_STORAGE_ENABLED
          THINKFRAME_WORKFLOW_WORKER_SUPABASE_URL = var.supabase_origin
          THINKFRAME_WORKFLOW_WORKER_SERVICE_ROLE_KEY_FILE = "/run/secrets/worker-role"
        })
        mounts = concat(local.redis_mount,local.metrics_mount,[
          {source=var.tool_socket_dir,target="/run/thinkframe/tools",ro=true},
          {source=lookup(var.worker_secret_files,"workflow-worker",""),target="/run/secrets/worker-role",ro=true}
        ])
        memory = 256
      }
    } : {},
    local.semantic_enabled ? {
      embeddings = {
        network = "host"
        command = ["python","-m","uvicorn","semantic_service:app","--host","127.0.0.1","--port","8030","--workers","1","--timeout-graceful-shutdown","20","--no-access-log","--no-proxy-headers"]
        env = {
          AI_EMBEDDING_MODEL_REVISION = var.semantic_model.revision
          AI_EMBEDDING_MODEL_DIR = "/models/${var.semantic_model.revision}"
          AI_EMBEDDING_MODEL_MANIFEST_FILE = "/run/thinkframe/embedding-manifest.json"
          AI_EMBEDDING_MODEL_MANIFEST_SHA256 = var.semantic_model.manifest_sha256
          THINKFRAME_EMBEDDING_STARTUP_SECONDS = tostring(var.semantic_model.startup_seconds)
          THINKFRAME_EMBEDDING_REQUEST_SECONDS = tostring(var.semantic_model.request_seconds)
          THINKFRAME_EMBEDDING_CPU_SECONDS = tostring(var.semantic_model.cpu_seconds)
          THINKFRAME_EMBEDDING_MEMORY_MIB = tostring(var.semantic_model.memory_mib)
          HF_HUB_OFFLINE = "1"
          TRANSFORMERS_OFFLINE = "1"
          HF_HUB_DISABLE_TELEMETRY = "1"
          OMP_NUM_THREADS = "2"
          MKL_NUM_THREADS = "2"
        }
        mounts = [
          {source=var.semantic_model.directory,target="/models/${var.semantic_model.revision}",ro=true},
          {source=var.semantic_model.manifest_file,target="/run/thinkframe/embedding-manifest.json",ro=true}
        ]
        memory = 4096
      }
      "knowledge-worker" = {
        network = "host"
        command = ["python","-m","semantic_worker"]
        env = merge(local.worker_base,local.worker_metrics_env,local.local_flags,{
          THINKFRAME_KNOWLEDGE_WORKER_SUPABASE_URL = var.supabase_origin
          THINKFRAME_KNOWLEDGE_WORKER_SERVICE_ROLE_KEY_FILE = "/run/secrets/worker-role"
        })
        mounts = concat(local.redis_mount,local.metrics_mount,[
          {source=lookup(var.worker_secret_files,"knowledge-worker",""),target="/run/secrets/worker-role",ro=true}
        ])
        memory = 512
      }
    } : {},
    var.grpc_tls != null ? {
      "grpc-bridge" = {
        network = "host"
        command = []
        env = {
          THINKFRAME_GRPC_ENABLED = "true"
          THINKFRAME_GRPC_CA = "/run/tls/ca.pem"
          THINKFRAME_GRPC_SERVER_CERT = "/run/tls/server.pem"
          THINKFRAME_GRPC_SERVER_KEY = "/run/tls/server.key"
          THINKFRAME_GRPC_WRITES_ENABLED = tostring(var.enable_workspace_writes || var.enable_approvals || var.enable_workflows || local.local_model_enabled || local.semantic_enabled || var.training != null)
          THINKFRAME_GRPC_STREAMS_ENABLED = "true"
          THINKFRAME_GRPC_LOCAL_AI_ENABLED = tostring(local.local_model_enabled)
          THINKFRAME_GRPC_ORCID_PROFILE_ENABLED = tostring(var.orcid!=null)
          THINKFRAME_GRPC_GEMINI_CONNECTION_ENABLED = "false"
          THINKFRAME_GRPC_GEMINI_CHAT_ENABLED = "false"
        }
        mounts = [
          {source=var.grpc_tls.ca,target="/run/tls/ca.pem",ro=true},
          {source=var.grpc_tls.server_cert,target="/run/tls/server.pem",ro=true},
          {source=var.grpc_tls.server_key,target="/run/tls/server.key",ro=true}
        ]
        memory = 256
      }
    } : {}
  )
  dispatch_services = var.enable_dispatch ? {
    "dispatch-worker" = {
      network = "host"
      command = []
      env = {
        THINKFRAME_DISPATCH_ENABLED = "true"
        THINKFRAME_DISPATCH_SUPABASE_URL = var.supabase_origin
        THINKFRAME_REDIS_NAMESPACE = var.environment
      }
      mounts = concat(local.redis_mount,[
        {source=lookup(var.worker_secret_files,"dispatch-worker",""),target="/run/secrets/dispatch-role",ro=true}
      ])
      memory = 64
    }
  } : {}
  services = merge(local.base_services, local.optional_services, local.ai_services, local.dispatch_services, local.delivery_service, local.compatibility_service, local.browser_service, local.browser_edge_service, local.speech_services, local.neural_services, local.training_services, local.operations_service)
}

resource "docker_image" "service" {
  for_each     = local.services
  name         = lookup(var.images,each.key,"")
  lifecycle {
    precondition {
      condition = contains(keys(var.images),each.key)
      error_message = "Every selected service requires its own immutable image digest."
    }
    precondition {
      condition     = !var.enable_invitations || (var.enable_workspace_writes && local.frontend_origin != "")
      error_message = "Local invitation preview requires explicit workspace writes and a selected frontend."
    }
    precondition {
      condition = ((!var.enable_workflows || var.enable_tools) && (!var.enable_workflow_schedules || var.enable_workflows) &&
        (!local.durable_enabled || contains(keys(var.worker_secret_files),"local-worker")) &&
        (!var.enable_workflows || contains(keys(var.worker_secret_files),"workflow-worker")) &&
        (!local.semantic_enabled || contains(keys(var.worker_secret_files),"knowledge-worker")) &&
        (!var.enable_dispatch || (var.enable_coordination && contains(keys(var.worker_secret_files),"dispatch-worker"))))
      error_message = "Select the required tool profile and worker-only secret file for each enabled workload."
    }
  }
  keep_locally = true
}

resource "docker_container" "service" {
  for_each     = local.services
  name         = "thinkframe-${var.environment}-${each.key}"
  image        = docker_image.service[each.key].image_id
  network_mode = each.value.network
  user         = "65532:65532"
  command      = length(each.value.command) == 0 ? null : each.value.command
  runtime      = contains(keys(var.accelerators),each.key) ? "nvidia" : null
  env          = [for name, value in merge(each.value.env,try(local.gpu_environment[each.key],{})) : "${name}=${value}"]
  read_only    = true
  privileged   = false
  init         = contains(["speech-recognizer", "neural-generator", "training-supervisor", "embeddings"], each.key)
  security_opts = ["no-new-privileges:true"]
  memory        = each.value.memory
  pids_limit    = each.key == "embeddings" ? 64 : 128
  cpu_period    = contains(["training-supervisor", "embeddings"], each.key) ? 100000 : null
  cpu_quota     = each.key == "embeddings" ? 200000 : each.key == "training-supervisor" ? 400000 : null
  entrypoint    = each.key == "speech-recognizer" ? ["python", "/app/speech.py"] : each.key == "training-supervisor" ? ["python", "/app/training_server.py"] : null
  tmpfs         = (contains(["core", "neural-worker"], each.key) && var.neural != null) ? { "/tmp" = "rw,noexec,nosuid,nodev,size=64m" } : each.key == "embeddings" ? { "/tmp" = "rw,noexec,nosuid,nodev,size=128m" } : each.key == "training-supervisor" ? { "/tmp" = "rw,noexec,nosuid,nodev,size=256m" } : each.key == "neural-generator" ? { "/tmp" = "rw,noexec,nosuid,nodev,size=64m" } : each.key == "browser" ? { "/tmp" = "rw,noexec,nosuid,size=16m", "/app/apps/web/.next/cache" = "rw,nosuid,nodev,uid=65532,gid=65532,mode=0700,size=128m" } : each.key == "redis" ? { "/tmp" = "rw,noexec,nosuid,size=16m", "/data" = "rw,noexec,nosuid,size=16m" } : { "/tmp" = "rw,noexec,nosuid,size=16m" }
  stop_timeout  = each.key == "local-model" && var.residency != null ? 110 : null
  restart       = each.key == "tools" ? "on-failure" : "no"
  max_retry_count = each.key == "tools" ? 3 : 0
  start         = var.start_services
  must_run      = var.start_services
  remove_volumes = false

  capabilities { drop = ["ALL"] }

  labels {
    label = "com.thinkframe.environment"
    value = var.environment
  }

  dynamic "mounts" {
    for_each = concat(each.value.mounts,contains(keys(var.accelerators),each.key) ? [{
      source = var.accelerators[each.key].lock_file
      target = "/run/thinkframe/device.lock"
      ro = true
    }] : [])
    content {
      type      = "bind"
      source    = mounts.value.source
      target    = mounts.value.target
      read_only = mounts.value.ro
    }
  }

  lifecycle {
    precondition {
      condition     = terraform.workspace == var.environment
      error_message = "Select a dedicated Terraform workspace matching the environment."
    }
    precondition {
      condition = (!var.enable_coordination || startswith(var.redis_socket_dir, "/")) &&
                  (!var.enable_tools || startswith(var.tool_socket_dir, "/")) &&
                  (var.metrics_token_file == "" || startswith(var.metrics_token_file, "/"))
      error_message = "Socket and secret references must be operator-provisioned absolute paths."
    }
  }
}

output "preview" {
  value = {
    environment = var.environment
    web         = var.enable_browser ? local.browser_url : null
    python_compatibility = var.enable_python_web_compat ? "http://127.0.0.1:8010" : null
    gateway     = "http://127.0.0.1:8080"
    started     = var.start_services
  }
}
