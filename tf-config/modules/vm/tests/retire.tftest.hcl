# A retire keeps a volume (VOLUME-DISKS, ADR 0017): the instance file goes and the volume is declared alone in the
# retired instance's volumes file at the same address, so the plan destroys the VM and plans nothing for the disk. Had
# it planned the disk's deletion or replacement, prevent_destroy would fail the run. Stand-in providers: neither vSphere
# nor Cloudflare is reached. The three runs share one state.
mock_provider "vsphere" {}

mock_provider "cloudflare" {}

run "attached" {
  command   = apply
  state_key = "retire"

  module {
    source = "./tests/retire/before"
  }
}

run "retired" {
  command   = plan
  state_key = "retire"

  module {
    source = "./tests/retire/after"
  }

  assert {
    condition     = vsphere_virtual_disk.web_data.size == 10 && vsphere_virtual_disk.web_data.vmdk_path == "volumes/web/data.vmdk"
    error_message = "The volume is kept as it was: same address, size and file."
  }
}

# Only so the test can clean up: the stand-in state's disk, without prevent_destroy.
run "released" {
  command   = apply
  state_key = "retire"

  module {
    source = "./tests/retire/release"
  }
}
