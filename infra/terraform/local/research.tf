# Each public adapter requires an independent opt-in. The credentials never
# enter the browser, gateway, bridge or Terraform variable values.
variable "gemini_parallel_siblings" {
  type = bool
  default = false
  description = "Expose the operator-gated two-sibling Gemini objective path; database policy and effect-capacity limits are independently required."
}

variable "gemini_objective_plan_ledger" {
  type = bool
  default = false
  description = "Enable persisted Gemini objective plan revisions after applying migration 20261214013000."
}

variable "citation_workspaces" {
  type = map(string)
  default = {}
  description = "Optional crossref and datacite workspace UUIDs."
  validation {
    condition = alltrue([for name, id in var.citation_workspaces :
      contains(["crossref","datacite"], name) &&
      can(regex("^[a-f0-9]{8}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{12}$", id))
    ]) && (length(var.citation_workspaces)==0 || var.local_model!=null)
    error_message = "Public metadata adapters require local inference and one explicit workspace UUID per adapter."
  }
}

variable "media_storage" {
  type = bool
  default = false
  description = "Allow private Storage without a speech model."
  validation {
    condition = !var.media_storage || (var.enable_workflows && var.enable_tools)
    error_message = "Private media requires the workflow and tool profiles."
  }
}

variable "browser_tls" {
  type = object({ hostname=string, pem_file=string, config_file=string })
  default = null
  description = "Loopback TLS for the browser. Supply a dedicated certificate bundle and local-browser.cfg."
  validation {
    condition = var.browser_tls==null ? true : (
      var.enable_browser &&
      can(regex("^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\\.localhost$",var.browser_tls.hostname)) &&
      alltrue([for file in [var.browser_tls.pem_file,var.browser_tls.config_file]:
        can(regex("^/[^\\r\\n]+$",file)) && abspath(file)==file]) &&
      var.browser_tls.pem_file!=var.browser_tls.config_file)
    error_message = "Use a single subdomain of localhost with the browser and separate absolute TLS and configuration paths."
  }
}

variable "orcid" {
  type = object({ client_id=string, client_secret_file=string, broker_dsn_file=string, cursor_secret_file=string })
  default = null
  description = "Public ORCID client ID and dedicated client, broker and cursor-signing host file references."
  validation {
    condition = var.orcid==null ? true : (
      var.browser_tls!=null && var.local_model!=null &&
      can(regex("^APP-[A-Za-z0-9]{12,32}$",var.orcid.client_id)) &&
      length(distinct([var.orcid.client_secret_file,var.orcid.broker_dsn_file,var.orcid.cursor_secret_file]))==3 &&
      alltrue([for file in [var.orcid.client_secret_file,var.orcid.broker_dsn_file,var.orcid.cursor_secret_file]:
        can(regex("^/[^\\r\\n]+$",file)) && abspath(file)==file &&
        !contains(values(var.worker_secret_files),file) &&
        !contains([try(var.browser_tls.pem_file,""),try(var.browser_tls.config_file,""),
                   var.metrics_token_file,try(var.local_model.token_file,"")],file)
      ]))
    error_message = "ORCID requires local studios, browser TLS, a registered client and dedicated secret file paths."
  }
}

locals {
  browser_authority = var.browser_tls==null ? "" : "${var.browser_tls.hostname}:9443"
  browser_url = var.browser_tls==null ? "http://127.0.0.1:3010" : "https://${local.browser_authority}"
  browser_edge_service = var.browser_tls==null ? {} : {
    "browser-edge" = {
      network = "host"
      command = ["haproxy","-W","-db","-f","/etc/thinkframe/local-browser.cfg"]
      env = { BROWSER_AUTHORITY=local.browser_authority }
      mounts = [
        {source=var.browser_tls.pem_file,target="/run/tls/browser.pem",ro=true},
        {source=var.browser_tls.config_file,target="/etc/thinkframe/local-browser.cfg",ro=true}
      ]
      memory = 128
    }
  }
  research_flags = merge({
    THINKFRAME_CROSSREF_ENABLED = tostring(contains(keys(var.citation_workspaces),"crossref"))
    THINKFRAME_CROSSREF_WORKSPACE = lookup(var.citation_workspaces,"crossref","")
    THINKFRAME_DATACITE_ENABLED = tostring(contains(keys(var.citation_workspaces),"datacite"))
    THINKFRAME_DATACITE_WORKSPACE = lookup(var.citation_workspaces,"datacite","")
    THINKFRAME_GEMINI_OBJECTIVE_PLAN_LEDGER = tostring(var.gemini_objective_plan_ledger)
    THINKFRAME_GEMINI_PARALLEL_SIBLINGS = tostring(var.gemini_parallel_siblings)
  }, var.orcid==null ? {} : {
    THINKFRAME_ORCID_ENABLED = "true"
    THINKFRAME_ORCID_CALLBACK = "${local.browser_url}/api/ai/orcid/callback"
    THINKFRAME_ORCID_CLIENT_ID = var.orcid.client_id
    THINKFRAME_ORCID_CLIENT_SECRET_FILE = "/run/secrets/orcid-client"
    THINKFRAME_ORCID_DSN_FILE = "/run/secrets/orcid-broker"
    THINKFRAME_ORCID_CURSOR_SECRET_FILE = "/run/secrets/orcid-cursor"
  })
  orcid_mounts = var.orcid==null ? [] : [
    {source=var.orcid.client_secret_file,target="/run/secrets/orcid-client",ro=true},
    {source=var.orcid.broker_dsn_file,target="/run/secrets/orcid-broker",ro=true},
    {source=var.orcid.cursor_secret_file,target="/run/secrets/orcid-cursor",ro=true}
  ]
}
