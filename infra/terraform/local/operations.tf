variable "operations_token_file" {
  type = string
  description = "Optional private dashboard token path on the dedicated host. Set an independent scrape token separately."
  default = ""
  validation {
    condition = var.operations_token_file == "" || (
      startswith(var.operations_token_file, "/") && var.operations_token_file != "/" &&
      !contains(split("/",var.operations_token_file),"..") && var.metrics_token_file != "" &&
      var.operations_token_file != var.metrics_token_file &&
      !contains(values(var.worker_secret_files),var.operations_token_file)
    )
    error_message = "Use distinct, private, absolute host paths for the operator and metrics credentials."
  }
}

variable "operations_history_directory" {
  type        = string
  description = "Optional pre-provisioned private directory for local alert history, writable by UID 65532."
  default     = ""
  validation {
    condition = var.operations_history_directory == "" || (
      var.operations_token_file != "" && startswith(var.operations_history_directory, "/") &&
      var.operations_history_directory != "/" &&
      abspath(var.operations_history_directory) == var.operations_history_directory
    )
    error_message = "Enable operations and supply an absolute private alert history directory."
  }
}

locals {
  worker_metrics_env = var.metrics_token_file == "" ? {} : {
    THINKFRAME_WORKER_METRICS_ENABLED = "true"
    THINKFRAME_METRICS_TOKEN_FILE = "/run/secrets/metrics-token"
  }
  operations_service = var.operations_token_file == "" ? {} : {
    operations = {
      network = "host"
      command = ["python","-m","uvicorn","ops_dashboard:app","--host","127.0.0.1","--port","8060","--no-access-log","--no-proxy-headers"]
      env = merge({
        THINKFRAME_OPS_TOKEN_FILE = "/run/secrets/ops-token"
        THINKFRAME_METRICS_TOKEN_FILE = "/run/secrets/metrics-token"
        THINKFRAME_OPS_WORKERS = join(",",compact([
          local.durable_enabled ? "local" : "",
          local.semantic_enabled ? "knowledge" : "",
          var.enable_workflows ? "workflows" : "",
          var.speech != null ? "speech" : "",
          var.neural != null ? "neural" : "",
          var.training != null ? "training" : ""
        ]))
      }, var.operations_history_directory == "" ? {} : {
        THINKFRAME_OPS_HISTORY_DIR = "/var/lib/thinkframe-operations"
      })
      mounts = concat(local.metrics_mount,[{
        source = var.operations_token_file
        target = "/run/secrets/ops-token"
        ro = true
      }], var.operations_history_directory == "" ? [] : [{
        source = var.operations_history_directory
        target = "/var/lib/thinkframe-operations"
        ro     = false
      }])
      memory = 256
    }
  }
}
