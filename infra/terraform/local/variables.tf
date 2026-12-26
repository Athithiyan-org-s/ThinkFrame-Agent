variable "environment" {
  type = string
  validation {
    condition     = contains(["development", "staging"], var.environment)
    error_message = "Production hosting requires a separate owner-approved module."
  }
}
variable "docker_host" {
  type        = string
  description = "Dedicated local Linux Docker Unix socket; no remote TCP daemon."
  default     = "unix:///var/run/docker.sock"
  validation {
    condition     = can(regex("^unix:///[^\\r\\n]+$", var.docker_host))
    error_message = "Use the approved local Unix socket."
  }
}
variable "images" {
  description = "Approved immutable image references, never mutable tags."
  type        = map(string)
  validation {
    condition = (alltrue([
      for image in values(var.images) : can(regex("@sha256:[0-9a-f]{64}$", image))
    ]) && alltrue([for k in ["core", "gateway"] : contains(keys(var.images), k)]) &&
      (!var.enable_browser || contains(keys(var.images), "browser")) &&
      (!var.enable_python_web_compat || contains(keys(var.images), "web")))
    error_message = "Supply immutable core/gateway and selected frontend images: browser for Next.js, web only for explicitly enabled Python compatibility."
  }
}
variable "supabase_origin" {
  type    = string
  default = "http://127.0.0.1:55433"
  validation {
    condition     = can(regex("^http://(127\\.0\\.0\\.1|localhost):[0-9]{1,5}$", var.supabase_origin))
    error_message = "The local preview uses a separately provisioned loopback Supabase project."
  }
}
variable "supabase_public_key" {
  type        = string
  description = "Public publishable key only, not a service-role or provider secret."
  validation {
    condition     = startswith(var.supabase_public_key, "sb_publishable_")
    error_message = "Use a modern Supabase publishable key."
  }
}
variable "start_services" {
  type        = bool
  default     = false
  description = "False creates stopped containers only. Any apply/start requires approval."
}
variable "enable_coordination" {
  type    = bool
  default = false
}
variable "enable_tools" {
  type    = bool
  default = false
}
variable "redis_socket_dir" {
  type    = string
  default = ""
}
variable "tool_socket_dir" {
  type    = string
  default = ""
}
variable "metrics_token_file" {
  type        = string
  default     = ""
  description = "Absolute path to an operator-owned secret file. Its contents never enter state."
}

# Explicit opt-in local features. No hosted inference or production resources.
variable "enable_workspace_writes" {
  type    = bool
  default = false
}
variable "enable_invitations" {
  type        = bool
  default     = false
  description = "Loopback manual invitation preview; never sends email. Requires enable_workspace_writes."
}
variable "enable_approvals" {
  type    = bool
  default = false
}
variable "enable_workflows" {
  type    = bool
  default = false
}
variable "enable_workflow_schedules" {
  type    = bool
  default = false
}
variable "local_model" {
  type = object({
    backend = string
    artifact = string
    manifest = optional(string, "")
    sha256 = string
    token_file = string
    durable = optional(bool, false)
    langgraph = optional(bool, false)
  })
  default = null
  validation {
    condition = var.local_model == null ? true : (
      contains(["gguf", "torch"], var.local_model.backend) &&
      startswith(var.local_model.artifact, "/") &&
      startswith(var.local_model.token_file, "/") &&
      can(regex("^[a-f0-9]{64}$", var.local_model.sha256)) &&
      (var.local_model.backend == "gguf" || startswith(var.local_model.manifest, "/")) &&
      (!var.local_model.langgraph || var.local_model.durable)
    )
    error_message = "Supply explicit local model type, absolute mounted paths and approved SHA-256."
  }
}
variable "semantic_model" {
  type = object({
    directory  = string
    revision   = string
    manifest_file = string
    manifest_sha256 = string
    startup_seconds = optional(number, 20)
    request_seconds = optional(number, 25)
    cpu_seconds = optional(number, 120)
    memory_mib = optional(number, 3584)
  })
  default = null
  validation {
    condition = var.semantic_model == null ? true : (
      startswith(var.semantic_model.directory, "/") &&
      startswith(var.semantic_model.manifest_file, "/") &&
      abspath(var.semantic_model.directory) == var.semantic_model.directory &&
      abspath(var.semantic_model.manifest_file) == var.semantic_model.manifest_file &&
      var.semantic_model.directory != var.semantic_model.manifest_file &&
      can(regex("^[0-9a-f]{40}$", var.semantic_model.revision)) &&
      can(regex("^[0-9a-f]{64}$", var.semantic_model.manifest_sha256)) &&
      var.semantic_model.startup_seconds == floor(var.semantic_model.startup_seconds) &&
      var.semantic_model.startup_seconds >= 5 && var.semantic_model.startup_seconds <= 30 &&
      var.semantic_model.request_seconds == floor(var.semantic_model.request_seconds) &&
      var.semantic_model.request_seconds >= 5 && var.semantic_model.request_seconds <= 30 &&
      var.semantic_model.startup_seconds + var.semantic_model.request_seconds <= 50 &&
      var.semantic_model.cpu_seconds == floor(var.semantic_model.cpu_seconds) &&
      var.semantic_model.cpu_seconds >= 10 && var.semantic_model.cpu_seconds <= 180 &&
      var.semantic_model.memory_mib == floor(var.semantic_model.memory_mib) &&
      var.semantic_model.memory_mib >= 1024 && var.semantic_model.memory_mib <= 4096
    )
    error_message = "Supply the approved embedding directory/revision/manifest, startup and request ceilings 5..30 seconds each totaling at most50, CPU10..180 seconds and memory1024..4096 MiB."
  }
}
variable "worker_secret_files" {
  type        = map(string)
  description = "Absolute mounted service-role token file references; secret contents never enter Terraform."
  default     = {}
  validation {
    condition = alltrue([for key, path in var.worker_secret_files :
      contains(["workflow-worker", "local-worker", "local-specialist", "speech-worker", "neural-worker", "knowledge-worker", "dispatch-worker", "training-worker"], key) && startswith(path, "/")
    ])
    error_message = "Only designated worker secret file paths are accepted."
  }
}
variable "grpc_tls" {
  type = object({
    ca          = string
    client_cert = string
    client_key  = string
    server_cert = string
    server_key  = string
  })
  default = null
  validation {
    condition = var.grpc_tls == null ? true : alltrue([
      for path in values(var.grpc_tls) : startswith(path, "/")
    ])
    error_message = "Supply absolute operator-provisioned mTLS file paths."
  }
}

variable "enable_dispatch" {
  type = bool
  default = false
  description = "Enable the local transactional outbox relay after the generated schema migration is installed."
}

variable "redis_cache_revision" {
  type = string
  default = ""
  description = "Optional SHA-256 deployment generation for five-second display health cache."
  validation {
    condition = var.redis_cache_revision == "" || can(regex("^[a-f0-9]{64}$",var.redis_cache_revision))
    error_message = "Use an approved deployment generation or leave caching disabled."
  }
}

variable "enable_scheduled_objectives" {
  type = bool
  default = false
  validation {
    condition = !var.enable_scheduled_objectives || (
      var.enable_workflows && var.enable_workflow_schedules && var.enable_tools && try(var.local_model.durable,false)
    )
    error_message = "Scheduled objectives require durable local inference, schedules and isolated tools."
  }
}

variable "pdf_socket_dir" {
  type = string
  default = ""
  description = "An absolute private directory owned by UID 65532 enables isolated PDF conversion."
  validation {
    condition = var.pdf_socket_dir == "" || (
      startswith(var.pdf_socket_dir, "/") && var.pdf_socket_dir != "/" &&
      !contains([var.redis_socket_dir, var.tool_socket_dir], var.pdf_socket_dir) && var.semantic_model != null
    )
    error_message = "PDF extraction requires semantic Knowledge and a dedicated socket directory."
  }
}

variable "local_registry" {
  type = object({ path = string, sha256 = string })
  default = null
  validation {
    condition = var.local_registry == null ? true : (
      var.local_model != null && startswith(var.local_registry.path, "/") &&
      can(regex("^[0-9a-f]{64}$", var.local_registry.sha256))
    )
    error_message = "Supply an absolute registry file, SHA-256 and a configured local model."
  }
}

variable "distributed_specialists" {
  type = bool
  default = false
  validation {
    condition = !var.distributed_specialists || (
      try(var.local_model.durable, false) && contains(keys(var.worker_secret_files), "local-specialist")
    )
    error_message = "The specialist consumer needs durable local inference and its own worker secret reference."
  }
}

variable "enable_browser" {
  type        = bool
  default     = true
  description = "Run the official Next.js BFF on loopback3010. False selects a headless profile; it never enables a Python frontend."
}

variable "speech" {
  type = object({
    workspace  = string
    sha256     = string
    directory  = string
    manifest   = string
    socket_dir = string
    receipt_key = optional(string)
  })
  default = null
  validation {
    condition = var.speech == null ? true : (
      var.enable_workflows && contains(keys(var.worker_secret_files), "speech-worker") &&
      can(regex("^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$", var.speech.workspace)) &&
      can(regex("^[0-9a-f]{64}$", var.speech.sha256)) &&
      alltrue([for path in [var.speech.directory, var.speech.manifest, var.speech.socket_dir] :
        startswith(path, "/") && path != "/" && !strcontains(path, "/../")]) &&
      (var.speech.receipt_key == null ? true : startswith(var.speech.receipt_key, "/") && var.speech.receipt_key != "/") &&
      !contains([var.pdf_socket_dir, var.tool_socket_dir, var.redis_socket_dir, var.speech.directory], var.speech.socket_dir)
    )
    error_message = "Speech requires workflows, an independent worker secret, an approved workspace, a model digest and separate local mounts."
  }
}

variable "png_ocr" {
  description = "Allow English image text extraction via the isolated preview socket"
  type = bool
  default = false
}

variable "pdf_ocr" {
  description = "Allow English OCR for textless PDFs of up to three pages via the private parser socket"
  type = bool
  default = false
}

variable "workflow_langgraph" {
  type        = bool
  default     = false
  description = "Use the existing LangGraph driver in the workflow worker image built with INCLUDE_LANGGRAPH=true."
  validation {
    condition     = !var.workflow_langgraph || var.enable_workflows
    error_message = "Workflow LangGraph requires the workflow worker."
  }
}

variable "workflow_checkpoints" {
  type = bool
  default = false
  description = "Save each pure workflow node after installing the workflow_progress migration"
}

variable "durable_tool_grants" {
  type = bool
  default = false
  description = "Enable one-use prompt inspection by the local coordinator after the durable_tool_grants migration"
}
