# Optional single-listener pool on the existing Docker host. The operator
# provisions the three directories and an initial selection/target file.
variable "residency" {
  type = object({
    pool_dir       = string
    state_dir      = string
    selection_dir  = string
    digests        = set(string)
    catalog_actors = set(string)
    switch_actors  = set(string)
    roles          = map(string)
    automatic      = optional(object({
      actor     = string
      workspace = string
      digests   = set(string)
    }))
  })
  default = null
  validation {
    condition = var.residency == null ? true : try(
      var.local_registry != null && var.local_model.durable &&
      length(var.residency.digests) <= 32 &&
      contains(var.residency.digests, var.local_model.sha256) &&
      alltrue([for d in var.residency.digests : can(regex("^[0-9a-f]{64}$", d))]) &&
      alltrue([for actor in var.residency.catalog_actors : can(regex("^[a-f0-9]{8}(-[a-f0-9]{4}){3}-[a-f0-9]{12}$", actor))]) &&
      length(setsubtract(var.residency.switch_actors, var.residency.catalog_actors)) == 0 &&
      alltrue([for role, digest in var.residency.roles :
        contains(["instruction", "coding", "reasoning"], role) && contains(var.residency.digests, digest)]) &&
      alltrue([for path in [var.residency.pool_dir, var.residency.state_dir, var.residency.selection_dir] :
        can(regex("^/[a-zA-Z0-9_./-]+$", path)) && abspath(path) == path]) &&
      length(distinct([var.residency.pool_dir, var.residency.state_dir, var.residency.selection_dir])) == 3 &&
      (var.residency.automatic == null ? true : (
        contains(var.residency.switch_actors, var.residency.automatic.actor) &&
        can(regex("^[a-f0-9]{8}(-[a-f0-9]{4}){3}-[a-f0-9]{12}$", var.residency.automatic.workspace)) &&
        length(var.residency.automatic.digests) >= 2 &&
        length(setsubtract(var.residency.automatic.digests, var.residency.digests)) == 0
      )), false)
    error_message = "Supply a durable registered model, separate canonical directories, approved digests and scoped actor UUIDs."
  }
}

locals {
  pool_env = var.residency == null ? tomap({}) : tomap({
    (local.local_engine == "llama.cpp" ? "THINKFRAME_GGUF_POOL" : "THINKFRAME_TORCH_POOL") = join(",", sort(tolist(var.residency.digests)))
  })
  pool_access = var.residency == null ? tomap({}) : tomap({
    THINKFRAME_MODEL_CATALOG_ACTORS = join(",", sort(tolist(var.residency.catalog_actors)))
    THINKFRAME_SWITCH_ACTORS = join(",", sort(tolist(var.residency.switch_actors)))
  })
  pool_roles = var.residency == null ? tomap({}) : tomap({
    for role, digest in var.residency.roles : "THINKFRAME_POOL_${upper(role)}" => digest
  })
  auto_scope = try(var.residency.automatic, null)
  worker_pool_env = local.auto_scope == null ? {} : {
    THINKFRAME_AUTO_SWITCH_SCOPE = join(":", [local.auto_scope.workspace, local.auto_scope.actor,
      join(",", sort(tolist(local.auto_scope.digests)))])
  }
  state_reader = var.residency == null ? [] : [
    { source = var.residency.state_dir, target = "/run/thinkframe/residency", ro = true }
  ]
  selection_writer = var.residency == null ? [] : [
    { source = var.residency.selection_dir, target = "/run/thinkframe/selection", ro = false }
  ]
  pool_mounts = var.residency == null ? [] : concat([
    { source = var.residency.pool_dir, target = "/models/pool", ro = true },
    { source = var.residency.state_dir, target = "/run/thinkframe/residency", ro = false },
    { source = var.residency.selection_dir, target = "/run/thinkframe/selection", ro = true }
  ], local.local_engine == "llama.cpp" ? [
    { source = abspath("${path.module}/../../../services/model-training/residency.py"), target = "/opt/thinkframe/residency.py", ro = true },
    { source = abspath("${path.module}/../../../apps/core-api/gguf_metadata.py"), target = "/opt/thinkframe/gguf_metadata.py", ro = true }
  ] : [])
}
