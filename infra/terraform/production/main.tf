# A separate state and Linux daemon are required. No cloud resources.
terraform {
  required_version = ">= 1.9.0, < 2.0.0"
  required_providers {
    docker = {
      source  = "kreuzwerker/docker"
      version = "3.6.2"
    }
  }
}

provider "docker" {
  host = "unix:///var/run/docker.sock"
}

variable "images" {
  type = object({
    core    = string
    bridge  = string
    gateway = string
    browser = string
    edge    = string
  })
  validation {
    condition = alltrue([for ref in values(var.images) : can(regex("^[a-zA-Z0-9._:/-]+@sha256:[0-9a-f]{64}$",ref))])
    error_message = "Every service requires an immutable, approved image digest."
  }
}
variable "supabase_origin" {
  type = string
  validation {
    condition = can(regex("^https://[a-z0-9.-]+[.][a-z]{2,63}$",var.supabase_origin))
    error_message = "Use the approved Supabase HTTPS origin without a path."
  }
}
variable "publishable_key" {
  type = string
  validation {
    condition = can(regex("^sb_publishable_[a-zA-Z0-9_-]+$",var.publishable_key))
    error_message = "Only the public Auth key belongs in this module."
  }
}
variable "browser_authority" {
  type = string
  validation {
    condition = can(regex("^[a-z0-9.-]+[.][a-z]{2,63}(:9443)?$",var.browser_authority))
    error_message = "Supply a single HTTPS host with optional port 9443."
  }
}
variable "files" {
  description = "Preinstalled paths on the Docker host. No key material enters state."
  type = object({
    browser_bundle = string
    edge_config    = string
    metrics        = string
    ca             = string
    server_cert    = string
    server_key     = string
    client_cert    = string
    client_key     = string
  })
  validation {
    condition = length(distinct(values(var.files))) == length(values(var.files)) && alltrue([
      for file in values(var.files) : can(regex("^/(run|etc)/thinkframe/[a-zA-Z0-9_./-]+$",file)) && !strcontains(file,"..")
    ])
    error_message = "Use distinct, restricted files under /run/thinkframe or /etc/thinkframe."
  }
}
variable "backup_monitoring" {
  description = "Read systemd timer timestamps on the backup host only"
  type = string
  default = "disabled"
  validation {
    condition = contains(["disabled","backup","backup-and-archive"],var.backup_monitoring)
    error_message = "Choose disabled, backup or backup-and-archive."
  }
}
variable "start_services" {
  type    = bool
  default = false
}

locals {
  reads = {
    PYTHON_WORKSPACE_READS_ENABLED  = "true"
    PYTHON_ACTIVE_WORKSPACE_ENABLED = "true"
    PYTHON_DASHBOARD_READS_ENABLED  = "true"
    PYTHON_ACTIVITY_READS_ENABLED   = "true"
    PYTHON_ORG_ACTIVITY_READS_ENABLED = "true"
    PYTHON_USAGE_READS_ENABLED      = "true"
    PYTHON_CORE_WRITES_ENABLED      = "false"
    PYTHON_OFFLINE_EXECUTION_ENABLED = "false"
    PYTHON_GEMINI_BYOK_ENABLED      = "false"
    PYTHON_GEMINI_LIVE_EXECUTION_ENABLED = "false"
    PYTHON_VAULT_RUNTIME_ENABLED    = "false"
  }
  metrics = {
    THINKFRAME_METRICS_ENABLED    = "true"
    THINKFRAME_METRICS_TOKEN_FILE = "/run/secrets/metrics"
  }
  services = {
    core = {
      memory = 512
      command = ["python","-m","uvicorn","main:app","--host","127.0.0.1","--port","8000","--no-proxy-headers","--no-access-log"]
      env = merge(local.reads,local.metrics,{
        SUPABASE_URL = var.supabase_origin
        SUPABASE_PUBLIC_KEY = var.publishable_key
        THINKFRAME_BACKUP_MARKERS = tostring(var.backup_monitoring != "disabled")
        THINKFRAME_ARCHIVE_MARKERS = tostring(var.backup_monitoring == "backup-and-archive")
      })
      files = merge({ "/run/secrets/metrics" = var.files.metrics },var.backup_monitoring != "disabled" ? {
        "/run/thinkframe/backup-status" = "/var/lib/thinkframe-backup-status"
      } : {})
    }
    bridge = {
      memory = 256
      command = []
      env = {
        THINKFRAME_GRPC_ENABLED         = "true"
        THINKFRAME_GRPC_CA              = "/run/tls/ca.pem"
        THINKFRAME_GRPC_SERVER_CERT     = "/run/tls/server.pem"
        THINKFRAME_GRPC_SERVER_KEY      = "/run/tls/server.key"
        THINKFRAME_GRPC_WRITES_ENABLED  = "false"
        THINKFRAME_GRPC_STREAMS_ENABLED = "false"
      }
      files = {
        "/run/tls/ca.pem"     = var.files.ca
        "/run/tls/server.pem" = var.files.server_cert
        "/run/tls/server.key" = var.files.server_key
      }
    }
    gateway = {
      memory = 192
      command = []
      env = merge(local.metrics,{
        THINKFRAME_GATEWAY_LISTEN          = "127.0.0.1:8080"
        THINKFRAME_GATEWAY_UPSTREAM        = "http://127.0.0.1:8000"
        THINKFRAME_GATEWAY_TRANSPORT       = "grpc"
        THINKFRAME_GATEWAY_WRITES_ENABLED  = "false"
        THINKFRAME_GATEWAY_STREAMS_ENABLED = "false"
        THINKFRAME_GRPC_ADDRESS            = "127.0.0.1:50051"
        THINKFRAME_GRPC_CA                 = "/run/tls/ca.pem"
        THINKFRAME_GRPC_CLIENT_CERT        = "/run/tls/client.pem"
        THINKFRAME_GRPC_CLIENT_KEY         = "/run/tls/client.key"
      })
      files = {
        "/run/tls/ca.pem"      = var.files.ca
        "/run/tls/client.pem"  = var.files.client_cert
        "/run/tls/client.key"  = var.files.client_key
        "/run/secrets/metrics" = var.files.metrics
      }
    }
    browser = {
      memory = 768
      command = []
      env = merge(local.reads,{
        HOSTNAME = "127.0.0.1"
        PORT = "3010"
        PYTHON_CORE_URL = "http://127.0.0.1:8000"
        THINKFRAME_WORKSPACE_READ_GATEWAY = "http://127.0.0.1:8080"
        NEXT_PUBLIC_APP_URL = "https://${var.browser_authority}"
        NEXT_PUBLIC_SUPABASE_URL = var.supabase_origin
        NEXT_PUBLIC_SUPABASE_ANON_KEY = var.publishable_key
      })
      files = {}
    }
    edge = {
      memory = 192
      command = ["haproxy","-W","-db","-f","/etc/thinkframe/browser.cfg"]
      env = { BROWSER_AUTHORITY = var.browser_authority }
      files = {
        "/etc/thinkframe/browser.cfg" = var.files.edge_config
        "/run/tls/browser.pem"        = var.files.browser_bundle
      }
    }
  }
}

resource "docker_image" "release" {
  for_each = local.services
  name = var.images[each.key]
  keep_locally = true
  lifecycle {
    precondition {
      condition = terraform.workspace == "production"
      error_message = "Production definitions require their own dedicated state and workspace."
    }
  }
}

resource "docker_container" "service" {
  for_each = local.services
  name = "thinkframe-production-${each.key}"
  image = docker_image.release[each.key].image_id
  command = length(each.value.command) == 0 ? null : each.value.command
  env = [for name,value in each.value.env : "${name}=${value}"]
  network_mode = "host"
  user = "65532:65532"
  read_only = true
  privileged = false
  security_opts = ["no-new-privileges:true"]
  capabilities { drop = ["ALL"] }
  start = var.start_services
  must_run = var.start_services
  restart = var.start_services ? "unless-stopped" : "no"
  remove_volumes = false
  memory = each.value.memory
  cpus = each.key == "edge" ? "1" : "2"
  pids_limit = each.key == "edge" ? 64 : 128
  log_driver = "local"
  log_opts = { "max-size" = "10m", "max-file" = "4" }
  tmpfs = merge({"/tmp" = "rw,noexec,nosuid,nodev,size=16m"},each.key=="browser" ? {
    "/app/apps/web/.next/cache" = "rw,noexec,nosuid,nodev,uid=65532,gid=65532,mode=0700,size=128m"
  } : {})
  dynamic "mounts" {
    for_each = each.value.files
    content {
      type = "bind"
      target = mounts.key
      source = mounts.value
      read_only = true
    }
  }
  labels {
    label = "com.thinkframe.environment"
    value = "production"
  }
}
