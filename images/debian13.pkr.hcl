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
    # Runs the CIS-aligned hardening role (P3-HARDEN) from the build machine, through Packer's SSH session.
    ansible = {
      source  = "github.com/hashicorp/ansible"
      version = ">= 1.1.0, < 2.0.0"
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
  description = "The build VM's port group: protected, beside the console host, so the installer reaches the preseed server without crossing OPNsense (owner, 2026-12-08). The console's worker passes its IMAGE_BUILD_NETWORK when that is set, for a tenant of the builds' own (docs/runbooks/image-tenant.md)."
  type        = string
  default     = "Protected Network"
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

variable "iso_checksum" {
  description = "SHA-256 of the netinst ISO, as the console's weekly build read it from Debian's SHA256SUMS (P3-BUILD). Empty: Packer reads SHA256SUMS itself."
  type        = string
  default     = ""

  validation {
    condition     = var.iso_checksum == "" || can(regex("^[0-9a-f]{64}$", var.iso_checksum))
    error_message = "The iso_checksum is 64 lower-case hex digits, or empty."
  }
}

variable "output_root" {
  description = "Where output/<version>/ goes. Empty: images/output. The console's worker uses its volume (/rails/storage/images)."
  type        = string
  default     = ""
}

variable "insecure_connection" {
  description = "Skip checking the host's certificate, as a hand build on the LAN does. The console's worker sets false and trusts the pinned certificate (P3-BUILD)."
  type        = bool
  default     = true
}

variable "preseed_url" {
  description = "Where the build VM fetches its preseed. Empty: from Packer's own HTTP server, right for a hand build. The console's worker writes it for the preseed server on the console host instead (P3-BUILD), so no port is published by the worker."
  type        = string
  default     = ""

  validation {
    condition     = var.preseed_url == "" || can(regex("^http://[0-9.]+:[0-9]+/[0-9a-f]{32}\\.cfg$", var.preseed_url))
    error_message = "The preseed_url is http://<address>:<port>/<32 hex digits>.cfg, or empty."
  }
}

variable "admin_user" {
  description = "The admin user cloud-init creates on each VM (admin_user in tf-config/shared.tfvars), as which the console's worker signs in. The image gives it passwordless sudo, so the worker's Ansible runs on any VM made from it. The console's worker passes the VM access user from Settings."
  type        = string
  default     = "engineer"

  validation {
    condition     = can(regex("^[a-z_][a-z0-9_-]{0,31}$", var.admin_user))
    error_message = "The admin_user must be a Linux user name: lowercase letters, digits, _ and -."
  }
}

variable "build_password" {
  description = "Temporary password for the build user, removed at the end of the build."
  type        = string
  sensitive   = true
}

locals {
  iso_base = "https://cdimage.debian.org/cdimage/release/${var.debian_version}/amd64/iso-cd"
  version  = var.image_version
  # Absolute, so shell steps that cd elsewhere still find what Packer wrote (path.root is "." for `packer build .`).
  root       = abspath(path.root)
  output_dir = "${var.output_root != "" ? var.output_root : "${local.root}/output"}/${local.version}"
  # The preseed holds the build user's password only as a crypt hash. A hand build serves it from Packer's HTTP server.
  preseed = templatefile("${path.root}/http/preseed.cfg.pkrtpl", { build_password_hash = bcrypt(var.build_password) })
}

source "vsphere-iso" "debian13" {
  vcenter_server      = var.vsphere_server
  username            = var.vsphere_user
  password            = var.vsphere_password
  insecure_connection = var.insecure_connection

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

  # The ISO is downloaded and checked before it is uploaded: a mismatch stops the build before anything is installed.
  iso_url      = "${local.iso_base}/debian-${var.debian_version}-amd64-netinst.iso"
  iso_checksum = var.iso_checksum != "" ? "sha256:${var.iso_checksum}" : "file:${local.iso_base}/SHA256SUMS"
  remove_cdrom = true

  http_content = var.preseed_url == "" ? { "/preseed.cfg" = local.preseed } : {}
  boot_wait    = "5s"
  boot_command = [
    "<esc><wait>",
    "auto url=${var.preseed_url != "" ? var.preseed_url : "http://{{ .HTTPIP }}:{{ .HTTPPort }}/preseed.cfg"} ",
    "hostname=debian13 domain= ",
    "priority=critical ",
    # IPv4 only for the installer: Protected Network hands out IPv6 addresses with no route out, so the installer's
    # fetches from deb.debian.org (IPv6 first) hang (owner, 2026-12-11). It lands after the auto label's "---", where
    # the installer may carry it into the image; generalize.sh removes it there, and check-clone.sh checks.
    "ipv6.disable=1 ",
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
    output_directory = local.output_dir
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
    scripts         = ["${path.root}/scripts/base.sh"]
  }

  # The CIS-aligned hardening (P3-HARDEN, FR-3.4): roles/harden, through Packer's SSH session (no password is sent;
  # the build user's sudo needs none until generalize.sh).
  provisioner "ansible" {
    playbook_file = "${path.root}/harden.yml"
    user          = "packer"
    use_proxy     = true
    # images/ansible.cfg alone: roles from roles/, pipelining, no host key prompt for Packer's proxy (review R94-1).
    ansible_env_vars = ["ANSIBLE_CONFIG=${local.root}/ansible.cfg"]
    extra_arguments = ["--scp-extra-args", "'-O'", "--extra-vars", "harden_admin_user=${var.admin_user}"]
  }

  # The package list the build recorded (P3-BUILD), taken after the hardening role and before generalize.sh cleans up: installed packages only (not
  # those removed with their configuration left), sorted, so one week's list compares with the next.
  provisioner "shell" {
    inline = ["dpkg-query -W -f='$${db:Status-Status} $${Package} $${Version}\\n' | awk '$1 == \"installed\" { print $2, $3 }' | sort > /tmp/packages.txt"]
  }

  provisioner "file" {
    direction   = "download"
    source      = "/tmp/packages.txt"
    destination = "${local.root}/packages.txt"
  }

  provisioner "shell" {
    execute_command = "echo '${var.build_password}' | sudo -S -E sh -eux '{{ .Path }}'"
    scripts         = ["${path.root}/scripts/generalize.sh"]
  }

  # Pack the exported OVF into one OVA and write a checksum beside it. An OVA is a ustar
  # archive with the descriptor first, then the manifest, then the disks, so tar makes it
  # without ovftool. shasum ships with macOS and most Linux distributions.
  post-processor "shell-local" {
    inline = [
      "set -eu",
      "cd '${local.output_dir}'",
      "tar --format ustar -cf '${local.version}.ova' '${local.version}.ovf' '${local.version}.mf' *.vmdk",
      "rm -f '${local.version}.ovf' '${local.version}.mf' *.vmdk",
      "if command -v sha256sum >/dev/null; then sha256sum '${local.version}.ova'; else shasum -a 256 '${local.version}.ova'; fi > '${local.version}.ova.sha256'",
      "mv '${local.root}/packages.txt' packages.txt",
    ]
  }

  # Packer records what it built; the weekly build reads this (P3-BUILD).
  post-processor "manifest" {
    output     = "${path.root}/manifest.json"
    strip_path = true
    custom_data = {
      debian_version = var.debian_version
      image_version  = local.version
      ova_path       = "${local.output_dir}/${local.version}.ova"
    }
  }
}
