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

variable "os_distro" { type = string }
variable "os_version" { type = string }
variable "source_image_name" { type = string }
variable "network" { type = string }
variable "flavor" { type = string }
variable "location" { type = string }
variable "github_hash" { type = string }
variable "md5_hash" { type = string }
variable "base_image_tag" { type = string }

# local syft binary, uploaded into the build VM
variable "syft_bin" { type = string }

variable "grype_bin" {
  type    = string
  default = "grype"
}

# grype severity threshold that fails the build, e.g. "critical"; empty = report only
variable "grype_fail_on" {
  type    = string
  default = ""
}

locals {
  report_name = "base-${var.os_distro}${var.os_version}"
  report_dir  = "${path.root}/../packer/reports"
}

source "openstack" "base" {
  image_name                = "${var.os_distro}${var.os_version} de.NBI (${formatdate("YYYY-MM-DD", timestamp())})"
  source_image_name         = var.source_image_name
  networks                  = [var.network]
  security_groups           = ["default", "defaultSimpleVM"]
  flavor                    = var.flavor
  ssh_username              = "ubuntu"
  ssh_clear_authorized_keys = true
  ssh_timeout               = "15m"
  ssh_handshake_attempts    = 60
  image_tags                = [var.base_image_tag, "deNBI"]
  metadata = {
    github_hash = var.github_hash
    md5_hash    = var.md5_hash
    description = "Ubuntu is a free and open source operating system and Linux distribution based on Debian."
  }
}

build {
  sources = ["source.openstack.base"]

  provisioner "ansible" {
    playbook_file = "${path.root}/base.yml"
    use_proxy     = false
    extra_arguments = [
      "-vv",
      "--extra-vars",
      "location=${var.location}",
    ]
  }

  # boot the upgraded kernel, otherwise the old running one stays in the image
  provisioner "shell" {
    inline            = ["sudo systemctl reboot"]
    expect_disconnect = true
  }

  # autoremove keeps a fallback kernel; purge all but the running and the newest one
  provisioner "shell" {
    pause_before = "30s"
    inline       = [
      "running=$(uname -r | sed 's/-[a-z]*$//')",
      "newest=$(dpkg-query -W -f='$${Package}\\n' 'linux-image-[0-9]*' | sed 's/^linux-image-//;s/-[a-z]*$//' | sort -V | tail -1)",
      "old=$(dpkg-query -W -f='$${db:Status-Status} $${Package}\\n' | awk '$1==\"installed\"{print $2}' | grep -E -- '^linux-.*-[0-9]+\\.[0-9]+\\.[0-9]+-[0-9]+(-|$)' | grep -vE -- \"-($running|$newest)(-|$)\" || true)",
      "echo \"--- Kernel cleanup: running=$running newest=$newest\"",
      "if [ -n \"$old\" ]; then echo \"Purging: $old\"; sudo DEBIAN_FRONTEND=noninteractive apt-get -o DPkg::Lock::Timeout=600 purge -y $old; fi",
    ]
  }

  provisioner "file" {
    source      = var.syft_bin
    destination = "/tmp/syft"
  }

  provisioner "shell" {
    inline = [
      "echo '--- Generating SBOM with syft ---'",
      # cached .deb files would be scanned too but are removed before the image is saved
      "sudo apt-get clean",
      "chmod +x /tmp/syft",
      # /snap and container storage are excluded: grype matches their packages against the host distro
      # pom cataloger is off: loose pom.xml files list build deps, not installed ones
      "sudo /tmp/syft scan dir:/ --source-name '${local.report_name}' --select-catalogers -linux-kernel-cataloger,-java-pom-cataloger --exclude './proc/**' --exclude './sys/**' --exclude './dev/**' --exclude './run/**' --exclude './tmp/**' --exclude './snap/**' --exclude './var/lib/docker/**' --exclude './var/lib/containerd/**' -o syft-json=/tmp/${local.report_name}-sbom.json",
      "sudo chown $(id -u):$(id -g) /tmp/${local.report_name}-sbom.json",
    ]
  }

  provisioner "file" {
    direction   = "download"
    source      = "/tmp/${local.report_name}-sbom.json"
    destination = "${local.report_dir}/"
  }

  provisioner "shell-local" {
    inline = [
      "if ! command -v ${var.grype_bin} >/dev/null; then echo 'grype not found, skipping scan'; exit 0; fi",
      "${var.grype_bin} sbom:${local.report_dir}/${local.report_name}-sbom.json -o table -o json=${local.report_dir}/${local.report_name}-grype.json ${var.grype_fail_on != "" ? "--fail-on ${var.grype_fail_on}" : ""}",
    ]
  }

  provisioner "shell" {
    inline = [
      "echo 'Cleaning cloud-init and OS cache...'",
      "> /home/ubuntu/.ssh/authorized_keys",
      "sudo cloud-init clean --logs",
      "sudo truncate -s 0 /etc/machine-id",
      "sudo apt-get clean",
      "sudo rm -rf /var/lib/cloud/* /var/lib/apt/lists/* /tmp/* /var/tmp/*",
      "sudo find /var/log -type f -exec truncate -s 0 {} +",
      "sync",
      "echo 'Zeroing free space for compression...'",
      "sudo dd if=/dev/zero of=/EMPTY bs=1M || true",
      "sudo rm -f /EMPTY",
      "sync",
      "echo 'Cleanup and shrink step completed.'",
    ]
  }
}
