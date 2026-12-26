terraform {
  required_version = ">= 1.9.0, < 2.0.0"
  required_providers {
    docker = {
      source  = "kreuzwerker/docker"
      version = "3.6.2"
    }
  }
}

# One isolated, explicitly selected Linux Docker host per environment.
provider "docker" {
  host = var.docker_host
}
