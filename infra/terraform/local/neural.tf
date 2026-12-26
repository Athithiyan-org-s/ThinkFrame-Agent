# Optional CPU-only offline neural media for an approved local Docker host.
variable "neural" {
  type = object({
    registry = string
    sha256 = string
    models = string
    manifests = string
    socket_dir = string
    receipt_key = string
  })
  default = null
  validation {
    condition = var.neural == null ? true : (
      var.media_storage && var.enable_workflows && var.enable_tools &&
      contains(keys(var.worker_secret_files),"neural-worker") &&
      can(regex("^[a-f0-9]{64}$",var.neural.sha256)) &&
      alltrue([for path in [var.neural.registry,var.neural.models,var.neural.manifests,var.neural.socket_dir,var.neural.receipt_key] :
        startswith(path,"/") && path != "/" && !contains(split("/",path),"..")]) &&
      !contains([var.pdf_socket_dir,var.tool_socket_dir,var.redis_socket_dir,try(var.speech.socket_dir,""),
        var.neural.models,var.neural.manifests],var.neural.socket_dir)
    )
    error_message = "Use dedicated neural media paths, a pinned inventory and an independent worker key with private storage enabled."
  }
}
locals {
  neural_flags = var.neural == null ? {} : {
    THINKFRAME_NEURAL_ENABLED = "true"
    THINKFRAME_NEURAL_REGISTRY_SHA256 = var.neural.sha256
  }
  neural_registry = var.neural == null ? [] : [
    {source=var.neural.registry,target="/run/thinkframe/neural.json",ro=true}
  ]
  neural_services = var.neural == null ? {} : {
    "neural-worker" = {
      network = "host"
      command = ["python","-m","neural_worker"]
      env = merge(local.worker_base,local.neural_flags,local.metrics_env,{
        THINKFRAME_LOCAL_WORKER_SUPABASE_URL = var.supabase_origin
        THINKFRAME_LOCAL_WORKER_SERVICE_ROLE_KEY_FILE = "/run/secrets/worker-role"
        THINKFRAME_WORKER_METRICS_ENABLED = tostring(var.metrics_token_file!="")
      })
      mounts = concat(local.redis_mount,local.metrics_mount,local.neural_registry,[
        {source=var.neural.socket_dir,target="/run/thinkframe/neural",ro=true},
        {source=var.worker_secret_files["neural-worker"],target="/run/secrets/worker-role",ro=true}
      ], var.speech == null ? [] : [{ source = var.speech.socket_dir, target = "/run/thinkframe/speech", ro = true }])
      memory = 256
    }
    "neural-generator" = {
      network = "none"
      command = []
      env = merge(local.neural_flags,{
        THINKFRAME_NEURAL_SUPERVISOR_RECEIPT_KEY_FILE = "/run/secrets/neural-supervisor-receipt"
      })
      mounts = concat(local.neural_registry,[
        {source=var.neural.socket_dir,target="/run/thinkframe/neural",ro=false},
        {source=var.neural.receipt_key,target="/run/secrets/neural-supervisor-receipt",ro=true},
        {source=var.neural.models,target="/models",ro=true},
        {source=var.neural.manifests,target="/manifests",ro=true}
      ],var.speech == null ? [] : [
        {source=var.speech.socket_dir,target="/run/thinkframe/speech",ro=true}
      ])
      memory = 12288
    }
  }
}
