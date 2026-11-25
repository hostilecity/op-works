# Debian 13 base image for the homelab (P0-IMAGE-LAYOUT, #12; ADR 0005).
#
# Built from the netinst ISO with the vsphere-iso builder, so the README's manual steps
# (install, export OVF, ovftool) go away. The disk has one root partition, last on the
# disk, and no swap partition; cloud-init grows the root filesystem on first boot (#13).
# The image has no machine identity: each VM makes its own machine-id and SSH keys.
#
# The homelab is a standalone ESXi host, which has no templates or cloning (both need
# vCenter). So the build exports the VM as one OVA, output/<version>/<version>.ova, with a
# SHA-256 file beside it, and deletes the build VM. New VMs are deployed from the OVA with
# ovf_deploy, as the existing ones are (modules/vm ovf_path). The export writes an OVF and
# tar packs it into the OVA, so no ovftool is needed.

packer {
  required_plugins {
    vsphere = {
      source = "github.com/hashicorp/vsphere"
      # Below 2.2.0: 2.2.0 and later log in to vCenter's REST API on connect, which a
      # standalone ESXi host (this homelab) does not have ("failed to login to REST API:
      # 400 Bad Request"). Raise this only after checking a newer release works on ESXi.
      version = ">= 1.4.0, < 2.2.0"
    }
  }
}

# ---- connection (from the environment or an ignored *.pkrvars.hcl, never committed) ----

variable "vsphere_server" {
  type      = string
  sensitive = true
}

variable "vsphere_user" {
  type      = string
  sensitive = true
}

variable "vsphere_password" {
  type      = string
  sensitive = true
}

# ---- placement: matches tf-config/host.tf ----

variable "datacenter" {
  description = "A standalone ESXi host's datacenter is always ha-datacenter."
  type        = string
  default     = "ha-datacenter"
}

variable "host" {
  type    = string
  default = "rack.hostilecity.local"
}

variable "datastore" {
  type    = string
  default = "datastore1"
}

variable "network" {
  type    = string
  default = "Public Network"
}

variable "folder" {
  description = "VM folder for templates. Empty means the datacenter's root."
  type        = string
  default     = ""
}

# ---- what to build ----

variable "debian_version" {
  description = "Point release of Debian 13 to build, for example 13.2.0. Bump when Debian publishes a new one."
  type        = string
}

variable "image_version" {
  description = "Image name, set once per build by build.sh (debian13-YYYY-MM-DD-hhmm; the weekly build uses debian13-YYYY-wNN, P3-BUILD)."
  type        = string

  validation {
    condition     = can(regex("^[a-z0-9][a-z0-9.-]+$", var.image_version))
    error_message = "Set image_version (images/build.sh does): lower case letters, digits, dots and hyphens."
  }
}

variable "guest_id" {
  description = "vSphere guest OS id. The homelab's ESXi does not accept debian12_64Guest; debian11_64Guest (as the existing VMs use) works for Debian 13."
  type        = string
  default     = "debian11_64Guest"
}

variable "disk_gb" {
  description = "Template disk size. Clones grow from here; keep it small."
  type        = number
  default     = 10
}

variable "build_password" {
  description = "Temporary password for the build user, removed at the end of the build."
  type        = string
  sensitive   = true
}

locals {
  iso_base = "https://cdimage.debian.org/cdimage/release/${var.debian_version}/amd64/iso-cd"
  version  = var.image_version
}

source "vsphere-iso" "debian13" {
  vcenter_server      = var.vsphere_server
  username            = var.vsphere_user
  password            = var.vsphere_password
  insecure_connection = true # same as the Terraform provider (allow_unverified_ssl)

  datacenter = var.datacenter
  host       = var.host
  datastore  = var.datastore
  folder     = var.folder

  vm_name              = local.version
  guest_os_type        = var.guest_id
  firmware             = "bios"
  CPUs                 = 2
  RAM                  = 2048
  disk_controller_type = ["pvscsi"]
  storage {
    disk_size             = var.disk_gb * 1024
    disk_thin_provisioned = true
  }
  network_adapters {
    network      = var.network
    network_card = "vmxnet3"
  }

  # The ISO is downloaded and checked against Debian's SHA256SUMS before it is uploaded.
  iso_url      = "${local.iso_base}/debian-${var.debian_version}-amd64-netinst.iso"
  iso_checksum = "file:${local.iso_base}/SHA256SUMS"
  remove_cdrom = true

  http_content = {
    "/preseed.cfg" = templatefile("${path.root}/http/preseed.cfg.pkrtpl", {
      build_password = var.build_password
    })
  }
  boot_wait = "5s"
  boot_command = [
    "<esc><wait>",
    "auto url=http://{{ .HTTPIP }}:{{ .HTTPPort }}/preseed.cfg ",
    "hostname=debian13 domain= ",
    "priority=critical ",
    "<enter>"
  ]

  communicator = "ssh"
  ssh_username = "packer"
  ssh_password = var.build_password
  ssh_timeout  = "30m"

  shutdown_command = "echo '${var.build_password}' | sudo -S /sbin/shutdown -P now"

  # Standalone ESXi: no templates. Export one OVA and remove the build VM.
  convert_to_template = false
  destroy             = true
  export {
    name             = local.version
    force            = true
    output_format    = "ovf" # "ova" here needs Broadcom's ovftool; tar packs it below instead
    manifest         = "sha256"
    output_directory = "${path.root}/output/${local.version}"
  }
  notes               = "Built by Packer from Debian ${var.debian_version} netinst. op-works images/debian13.pkr.hcl."
}

build {
  sources = ["source.vsphere-iso.debian13"]

  provisioner "file" {
    source      = "${path.root}/files/99-homelab.cfg"
    destination = "/tmp/99-homelab.cfg"
  }

  provisioner "shell" {
    execute_command = "echo '${var.build_password}' | sudo -S -E sh -eux '{{ .Path }}'"
    scripts = [
      "${path.root}/scripts/base.sh",
      "${path.root}/scripts/generalize.sh",
    ]
  }

  # Pack the exported OVF into one OVA and write a checksum beside it. An OVA is a ustar
  # archive with the descriptor first, then the manifest, then the disks, so tar makes it
  # without ovftool. shasum ships with macOS and most Linux distributions.
  post-processor "shell-local" {
    inline = [
      "set -eu",
      "cd '${path.root}/output/${local.version}'",
      "tar --format ustar -cf '${local.version}.ova' '${local.version}.ovf' '${local.version}.mf' *.vmdk",
      "rm -f '${local.version}.ovf' '${local.version}.mf' *.vmdk",
      "shasum -a 256 '${local.version}.ova' > '${local.version}.ova.sha256'",
    ]
  }

  # Packer records what it built; the weekly build reads this (P3-BUILD).
  post-processor "manifest" {
    output     = "${path.root}/manifest.json"
    strip_path = true
    custom_data = {
      debian_version = var.debian_version
      image_version  = local.version
      ova_path       = "output/${local.version}/${local.version}.ova"
    }
  }
}
