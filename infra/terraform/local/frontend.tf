# The official application is the existing Next.js BFF and Python Core API.
# The retained Python client requires a separate explicit compatibility option.
variable "enable_python_web_compat" {
  type = bool
  default = false
  description = "Explicitly retain the Python compatibility UI on loopback port8010; it is not the product frontend."
}

locals {
  frontend_origin = var.enable_browser ? local.browser_url : var.enable_python_web_compat ? "http://127.0.0.1:8010" : ""
  compatibility_service = var.enable_python_web_compat ? {
    web = {
      network = "host"
      command = ["python", "-m", "uvicorn", "python_web:app", "--host", "127.0.0.1", "--port", "8010", "--no-access-log", "--no-proxy-headers"]
      env = merge(local.public_env, local.read_flags, local.write_flags, local.invitation_flags, local.local_flags, local.delivery_flags, local.speech_flags, local.training_flags, {
        PYTHON_WEB_ORIGIN                = "http://127.0.0.1:8010"
        PYTHON_WEB_CORE_URL              = "http://127.0.0.1:8000"
        PYTHON_OFFLINE_EXECUTION_ENABLED = "false"
        PYTHON_GEMINI_BYOK_ENABLED       = "false"
      })
      mounts = []
      memory = 512
    }
  } : {}
  browser_service = var.enable_browser ? {
    browser = {
      network = "host"
      command = []
      env = merge(local.read_flags, local.local_flags, local.write_flags, local.invitation_flags,
        local.speech_flags, local.training_flags, {
        HOSTNAME = "127.0.0.1"
        PORT = "3010"
        THINKFRAME_PYTHON_PRIMARY = "true"
        PYTHON_CORE_URL = "http://127.0.0.1:8000"
        NEXT_PUBLIC_APP_URL = local.browser_url
        NEXT_PUBLIC_SUPABASE_URL = var.supabase_origin
        NEXT_PUBLIC_SUPABASE_ANON_KEY = var.supabase_public_key
        THINKFRAME_ORCID_ENABLED = tostring(var.orcid != null)
        THINKFRAME_NEURAL_ENABLED = tostring(var.neural != null)
        PYTHON_OFFLINE_EXECUTION_ENABLED = "false"
        PYTHON_GEMINI_BYOK_ENABLED = "false"
      })
      mounts = []
      memory = 768
    }
  } : {}
}

output "browser_origin" {
  value = var.enable_browser ? local.browser_url : null
}

output "python_compatibility_origin" {
  value = var.enable_python_web_compat ? "http://127.0.0.1:8010" : null
}
