# Optional managed training on an existing approved host. Profile review and
# exact per-job consent remain backend requirements; no artifact is activated.
variable "training" {
  type = object({
    registry = string
    sha256 = string
    profiles = string
    socket_dir = string
    outputs = string
    memory_mib = number
    storage_bytes = number
  })
  default = null
  validation {
    condition = var.training == null ? true : (
      contains(keys(var.worker_secret_files), "training-worker") &&
      can(regex("^[a-f0-9]{64}$", var.training.sha256)) &&
      var.training.memory_mib == floor(var.training.memory_mib) &&
      var.training.memory_mib >= 512 && var.training.memory_mib <= 32768 &&
      var.training.storage_bytes == floor(var.training.storage_bytes) &&
      var.training.storage_bytes >= 1048576 && var.training.storage_bytes <= 137438953472 &&
      alltrue([for path in [var.training.registry, var.training.profiles, var.training.socket_dir, var.training.outputs] :
        startswith(path, "/") && path != "/" && !endswith(path, "/") &&
        !contains(split("/", path), "..") && !contains(split("/", path), ".") &&
        !strcontains(path, "//")]) &&
      alltrue([for path in [var.training.registry, var.training.profiles, var.training.socket_dir, var.training.outputs] :
        alltrue([for other in [var.training.registry, var.training.profiles, var.training.socket_dir, var.training.outputs] :
          path == other || (!startswith(path, "${other}/") && !startswith(other, "${path}/"))])]) &&
      length(distinct([var.training.registry, var.training.profiles, var.training.socket_dir, var.training.outputs])) == 4 &&
      alltrue([for path in [var.training.socket_dir, var.training.outputs] :
        alltrue([for other in compact(concat(values(var.worker_secret_files), [
          var.redis_socket_dir, var.tool_socket_dir, var.pdf_socket_dir, var.metrics_token_file,
          try(var.speech.socket_dir, ""), try(var.neural.socket_dir, "")
        ])) : path != other && !startswith(other, "${path}/") && !startswith(path, "${other}/")])])
    )
    error_message = "Use a pinned training inventory, independent worker key, separate absolute input/socket/output paths and explicit memory/storage ceilings."
  }
}

locals {
  training_flags = {
    THINKFRAME_TRAINING_ENABLED = tostring(var.training != null)
  }
  training_registry = var.training == null ? [] : [
    { source = var.training.registry, target = "/run/thinkframe/training.json", ro = true }
  ]
  training_services = var.training == null ? {} : {
    "training-worker" = {
      network = "host"
      command = ["python", "-m", "training_worker"]
      env = merge(local.worker_base, local.worker_metrics_env, local.training_flags, {
        THINKFRAME_TRAINING_REGISTRY_SHA256 = var.training.sha256
        THINKFRAME_LOCAL_WORKER_SUPABASE_URL = var.supabase_origin
        THINKFRAME_LOCAL_WORKER_SERVICE_ROLE_KEY_FILE = "/run/secrets/worker-role"
      })
      mounts = concat(local.redis_mount, local.metrics_mount, local.training_registry, [
        { source = var.training.socket_dir, target = "/run/thinkframe/training", ro = true },
        { source = var.worker_secret_files["training-worker"], target = "/run/secrets/worker-role", ro = true }
      ])
      memory = 256
    }
    "training-supervisor" = {
      network = "none"
      command = []
      env = {
        THINKFRAME_TRAINING_REGISTRY_SHA256 = var.training.sha256
        THINKFRAME_TRAINING_DEVICE = "cpu"
        THINKFRAME_TRAINING_HOST_MEMORY_MIB = tostring(var.training.memory_mib)
        THINKFRAME_TRAINING_STORAGE_ROOT_BYTES = tostring(var.training.storage_bytes)
        HF_HUB_OFFLINE = "1"
        TRANSFORMERS_OFFLINE = "1"
        HF_HUB_DISABLE_TELEMETRY = "1"
        TOKENIZERS_PARALLELISM = "false"
      }
      mounts = concat(local.training_registry, [
        { source = var.training.profiles, target = "/inputs/profiles", ro = true },
        { source = var.training.socket_dir, target = "/run/thinkframe/training", ro = false },
        { source = var.training.outputs, target = "/outputs", ro = false }
      ])
      memory = var.training.memory_mib
    }
  }
}
