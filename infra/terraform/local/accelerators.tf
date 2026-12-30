# Existing Linux hosts with the NVIDIA container runtime registered as nvidia.
# No GPU resources are purchased or attached by this module.
variable "accelerators" {
  type = map(object({
    uuid = string
    lock_file = string
    memory_mib = number
    layers = optional(number, 0)
  }))
  default = {}
  validation {
    condition = alltrue([for name, gpu in var.accelerators : (
      contains(["local-model","neural-generator","speech-recognizer","training-supervisor"],name) &&
      can(regex("^GPU-[a-f0-9]{8}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{12}$",gpu.uuid)) &&
      gpu.uuid != "GPU-00000000-0000-0000-0000-000000000000" &&
      startswith(gpu.lock_file,"/") && !contains(split("/",gpu.lock_file),"..") &&
      endswith(gpu.lock_file,"/"+gpu.uuid+".lock") &&
      gpu.memory_mib == floor(gpu.memory_mib) && gpu.memory_mib >= 512 && gpu.memory_mib <= 32768 &&
      gpu.layers == floor(gpu.layers) && gpu.layers >= 0 && gpu.layers <= 999 &&
      (name == "local-model" ? (var.local_registry != null && var.local_model != null &&
        (try(var.local_model.backend,"") == "gguf" ? gpu.layers > 0 : gpu.layers == 0)) :
        (gpu.layers == 0 && (name == "neural-generator" ? var.neural != null : name == "training-supervisor" ? var.training != null : var.speech != null)))
    )]) && length(distinct([for gpu in values(var.accelerators) : gpu.uuid])) == length(var.accelerators)
    error_message = "Select distinct physical UUIDs, dedicated /path/GPU-uuid.lock files and matching approved CUDA workloads."
  }
}

locals {
  model_cuda = contains(keys(var.accelerators),"local-model")
  model_device = local.model_cuda ? "cuda" : "cpu"
  gpu_environment = {for name, gpu in var.accelerators : name => merge({
    NVIDIA_VISIBLE_DEVICES = gpu.uuid
    NVIDIA_DRIVER_CAPABILITIES = "compute,utility"
    THINKFRAME_GPU_UUID = gpu.uuid
    THINKFRAME_GPU_LOCK_FILE = "/run/thinkframe/device.lock"
  }, name == "local-model" ? (gpu.layers > 0 ? tomap({
      THINKFRAME_LOCAL_GPU_LAYERS = tostring(gpu.layers)
      THINKFRAME_LOCAL_GPU_MEMORY_MIB = tostring(gpu.memory_mib)
    }) : tomap({
      THINKFRAME_TORCH_DEVICE = "cuda"
      THINKFRAME_TORCH_GPU_MEMORY_MIB = tostring(gpu.memory_mib)
    })) : name == "speech-recognizer" ? tomap({
      THINKFRAME_SPEECH_DEVICE = "cuda"
      THINKFRAME_SPEECH_GPU_MEMORY_MIB = tostring(gpu.memory_mib)
    }) : name == "training-supervisor" ? tomap({
      THINKFRAME_TRAINING_DEVICE = gpu.uuid
      THINKFRAME_TRAINING_GPU_MEMORY_MIB = tostring(gpu.memory_mib)
    }) : tomap({
      THINKFRAME_NEURAL_GPU_MAX_MIB = tostring(gpu.memory_mib)
    }))}
}
