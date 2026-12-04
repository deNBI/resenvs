packer {
  required_plugins {
    openstack = {
      version = ">= 1.1.1"
      source  = "github.com/hashicorp/openstack"
    }
    ansible = {
      version = "~> 1"
      source  = "github.com/hashicorp/ansible"
    }
  }
}

variable "resenv" { type = string }
variable "resenv_tag" { type = string }
variable "os_distro" { type = string }
variable "os_version" { type = string }
variable "source_image_name" { type = string }
variable "network" { type = string }
variable "flavor" { type = string }
variable "location" { type = string }
variable "github_hash" { type = string }
variable "md5_hash" { type = string }

variable "github_token" {
  type      = string
  default   = ""
  sensitive = true
}

# content of <resenv>_metadata.yml, values already converted to strings
variable "resenv_metadata" {
  type    = map(string)
  default = {}
}

locals {
  image_prefix = lookup(var.resenv_metadata, "template_name", var.resenv)

  # keys of <resenv>_metadata.yml that become image properties
  metadata_keys = [
    "template_name", "is_maintained", "port", "needs_forc_support", "forc_versions",
    "incompatible_versions", "direction", "protocol", "securitygroup_name",
    "securitygroup_description", "securitygroup_ssh", "title", "description",
    "logo_url", "info_url", "information_for_display", "community_driven", "wiki_link",
  ]

  metadata = merge(
    { for k, v in var.resenv_metadata : k => v if contains(local.metadata_keys, k) },
    contains(keys(var.resenv_metadata), "min_ram") ? { minram = var.resenv_metadata["min_ram"] } : {},
    {
      github_hash = var.github_hash
      md5_hash    = var.md5_hash
    }
  )
}

source "openstack" "resenv" {
  image_name                = "${local.image_prefix}-${var.os_distro}${var.os_version} de.NBI (${formatdate("YYYY-MM-DD", timestamp())})"
  source_image_name         = var.source_image_name
  networks                  = [var.network]
  flavor                    = var.flavor
  ssh_username              = "ubuntu"
  ssh_clear_authorized_keys = true
  image_tags                = [var.resenv_tag, "deNBI"]
  metadata                  = local.metadata
}

build {
  sources = ["source.openstack.resenv"]

  provisioner "ansible" {
    playbook_file = "${path.root}/packer_resenvs.yml"
    use_proxy     = false
    extra_arguments = [
      "-v",
      "--extra-vars",
      "resenv=${var.resenv} os_version=${var.os_version} location=${var.location} github_token=${var.github_token}",
    ]
  }

  provisioner "shell" {
    inline = [
      "echo '--- Cleaning package cache and cloud-init ---'",
      "sudo apt-get clean",
      "sudo rm -rf /var/lib/apt/lists/* /var/lib/cloud/* /tmp/* /var/tmp/*",
      "sudo cloud-init clean --logs",
      "sudo truncate -s 0 /etc/machine-id",
      "echo '--- Truncating log files ---'",
      "sudo find /var/log -type f -exec truncate -s 0 {} +",
      "echo '--- Setting ext4 reserved blocks to 0 ---'",
      "sudo tune2fs -m 0 $(df --output=source / | tail -1)",
      "echo '--- Fstrim to mark free space ---'",
      "sudo fstrim -av || true",
      "echo '--- Zeroing free space (sparse friendly) ---'",
      "sudo dd if=/dev/zero of=/EMPTY bs=64M oflag=direct || true",
      "sudo rm -f /EMPTY",
      "sync",
      "echo '--- Shrink-ready cleanup completed ---'",
    ]
  }
}
