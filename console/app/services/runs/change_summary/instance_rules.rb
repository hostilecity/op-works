module Runs
  class ChangeSummary
    # Instances, their DNS records and their volumes.
    module InstanceRules
      private

      # What modules/vm and modules/cloud-init set on a new VM: shown (size, image, disks), or where it is placed.
      NEW_VM = %w[name num_cpus memory guest_id datacenter_id resource_pool_id datastore_id host_system_id enable_disk_uuid network_interface[].network_id network_interface[].use_static_mac network_interface[].mac_address
                  ovf_deploy[].local_ovf_path ovf_deploy[].disk_provisioning disk[].label disk[].size disk[].attach disk[].path disk[].datastore_id disk[].unit_number disk[].io_share_count
                  extra_config.guestinfo.metadata extra_config.guestinfo.metadata.encoding extra_config.guestinfo.userdata extra_config.guestinfo.userdata.encoding].freeze
      NEW_DISK = %w[size vmdk_path datastore datacenter type create_directories].freeze
      RECORD = %w[name type content value ttl zone_id].freeze

      def request?(action)
        if own?(action, "vsphere_virtual_machine.this") then action.create? && new_instance(action)
        elsif own?(action, "cloudflare_record.this[0]") then action.create? && new_record(action)
        elsif action.type == "vsphere_virtual_disk" then action.create? && new_volume(action)
        end
      end

      def new_instance(action)
        disks = action.blocks("after", "disk")
        return false unless disks && covers?(action, *NEW_VM)

        system = disks.reject { _1["attach"] }
        return false unless system.one?

        row("New instance", action.after("name"),
            note: "#{action.after('num_cpus')} vCPU, #{memory(action.after('memory'))} memory, #{gb(system.first['size'])} system disk")
        image(action.after("ovf_deploy", 0, "local_ovf_path"))
        disks.select { _1["attach"] }.each { attached(_1, action) }
        true
      end

      def image(path)
        found = Image.find_by(ova_path: path.to_s)
        file = File.basename(path.to_s, ".ova")
        found ? row("System", ImageFamilies[found.family]&.label || found.family, note: "Image #{found.version}") : row("System", file.presence || "Not known")
      end

      # A volume the new instance takes: one this plan creates has its own row.
      def attached(disk, action)
        path = TerraformPlan.volume_path(disk["path"])
        return if created_volumes.include?(path)

        size = volume_sizes(action)[path]
        row("Attached volume", [ volume_name(path), (gb(size) if size) ].compact.join(", "), note: "With what's on it, from #{volume_origin(path)}")
      end

      def new_record(action)
        return false unless covers?(action, *RECORD) && action.after("type") == "A"

        row("Address", fqdn(action, :after))
      end

      def new_volume(action)
        return false unless covers?(action, *NEW_DISK)

        row("New volume", "#{volume_name(action.after('vmdk_path'))}, #{gb(action.after('size'))}")
      end

      def resize?(action)
        return follows_address?(action) if own?(action, "cloudflare_record.this[0]")
        return false unless own?(action, "vsphere_virtual_machine.this") && action.update?

        disks = disk_changes(action) or return false
        sizes(action)
        disks[:grown].each { |old, new| row("#{@name}'s system disk", gb(new["size"]), was: gb(old["size"])) }
        disks[:added].empty? && disks[:removed].empty? && covers_vm?(action, "num_cpus", "memory")
      end

      def sizes(action)
        changed = action.changed.map(&:key)
        row("#{@name}'s vCPU", action.after("num_cpus"), was: action.before("num_cpus")) if changed.include?("num_cpus")
        row("#{@name}'s memory", memory(action.after("memory")), was: memory(action.before("memory"))) if changed.include?("memory")
      end

      # The record's address, read again from the instance once it is back: the same name, a value the plan can't know yet
      # or the one the instance has now.
      def follows_address?(action)
        return false unless action.update? && covers?(action, "content", "value", "allow_overwrite")

        row(fqdn(action, :after), action.after("content"), was: action.before("content"))
      end

      def retire?(action)
        return tunnel_removed?(action) if action.address.start_with?("module.tunnel_#{@name}.")
        return access_control?(action) if action.address.start_with?("module.access_control_#{@name}.")
        return false unless action.delete?
        return gone("Address", fqdn(action, :before)) if own?(action, "cloudflare_record.this[0]")
        return true if own?(action, MARKER) # goes with the instance
        return false unless own?(action, "vsphere_virtual_machine.this")

        disks = action.blocks("before", "disk") or return false
        gone("Instance", @name)
        effect("bad", "#{@name} and its system disk are erased, for good")
        kept_volumes(action, disks)
      end

      # The volumes an instance leaves behind, which no action touches.
      def kept_volumes(action, disks)
        touched = @actions.select { _1.type == "vsphere_virtual_disk" }.map { TerraformPlan.volume_path(_1.before("vmdk_path")) }
        disks.select { _1["attach"] }.map { [ TerraformPlan.volume_path(_1["path"]), _1["size"] ] }.reject { touched.include?(_1.first) }
             .each { |path, size| effect("note", "Kept: volume #{volume_name(path)}, #{gb(volume_sizes(action)[path] || size)}") }
        true
      end

      # modules/vm's rebuild marker (VOLUME-REBUILD): the first plan after the module took it creates one for every
      # instance, which changes nothing on it (TerraformPlan.marker_create?). Said once, whatever the change, so the plan's
      # count of things to add is accounted for.
      MARKER = "terraform_data.rebuild".freeze

      def marker?(action)
        return false unless action.create? && action.type == "terraform_data" && action.address.match?(/\Amodule\.[^.]+\.terraform_data\.rebuild\z/) && covers?(action, "input")

        (@marked ||= []) << action.address[/\Amodule\.([^.\[]+)/, 1]
      end

      def marked
        others = @marked.to_a - (%w[request move].include?(@change.kind) ? [ @name ] : [])
        effect("note", "#{others.to_sentence} #{others.one? ? 'gets' : 'get'} a record for later rebuilds, which changes nothing on #{others.one? ? 'it' : 'them'}") if others.any?
      end

      # A rebuild: the instance made again from an image with its volumes, through its marker, and its record after it. A
      # plan that finishes one whose instance is gone already only creates it.
      def rebuild?(action)
        return action.update? && covers?(action, "input") if own?(action, MARKER)
        return follows_address?(action) || (action.create? && new_record(action)) if own?(action, "cloudflare_record.this[0]")
        return false unless own?(action, "vsphere_virtual_machine.this") && (action.replace? || action.create?)

        disks = action.blocks("after", "disk") or return false
        image = image_of(action.after("ovf_deploy", 0, "local_ovf_path"))
        action.create? ? row(@name, "Created again", note: "From #{image}") : replaced(action, disks, image)
        effect("warn", "#{@name} is down until it's done")
        kept_volumes(action, disks)
        covers?(action, *NEW_VM) && (action.create? || same_volumes?(action, disks))
      end

      def replaced(action, disks, image)
        row("#{@name}'s image", image, was: image_of(action.before("ovf_deploy", 0, "local_ovf_path")))
        sizes(action)
        was, now = [ action.blocks("before", "disk"), disks ].map { |list| list.to_a.find { !_1["attach"] }.to_h["size"] }
        row("#{@name}'s system disk", gb(now), was: gb(was)) if was != now
        lost = Array(@change.rebuild_data_lost) | (Instance.current.find_by(tenant: @change.root, name: @name)&.then { RebuildRequest.new(instance: _1).data_on_system_disk }).to_a
        effect("bad", "#{@name} is replaced: everything on its system disk is erased, for good#{", #{lost.to_sentence} included" if lost.any?}")
        macs = [ :before, :after ].map { action.public_send(_1, "network_interface", 0, "mac_address") }
        effect("warn", "#{@name}'s IP address may change") if macs.first != macs.last
      end

      def same_volumes?(action, disks)
        action.blocks("before", "disk").to_a.select { _1["attach"] }.map { disk_id(_1) }.sort == disks.select { _1["attach"] }.map { disk_id(_1) }.sort
      end

      def image_of(path)
        file = File.basename(path.to_s, ".ova")
        Image.find_by(ova_path: path.to_s)&.version || file.presence || "Not known"
      end

      # An Add or an Attach: the volume's own file created, or left alone, and the instance given that one disk.
      def volume_added?(action)
        return follows_address?(action) if own?(action, "cloudflare_record.this[0]")
        return @change.kind == "volume_add" && action.create? && new_volume(action) if action.type == "vsphere_virtual_disk"
        return false unless own?(action, "vsphere_virtual_machine.this") && action.update?

        disks = disk_changes(action) or return false
        return false unless disks[:added].one? && disks[:removed].empty? && disks[:grown].empty? && plain_disk?(disks[:added].first) &&
                             action.after("enable_disk_uuid") != false && covers_vm?(action, "enable_disk_uuid")

        path = TerraformPlan.volume_path(disks[:added].first["path"])
        return created_volumes.include?(path) if @change.kind == "volume_add"

        size = volume_sizes(action)[path] or return false
        row("Volume #{volume_name(path)}, #{gb(size)}", @name, was: "Unattached")
      end

      def volume_grown?(action)
        return follows_address?(action) if @change.attached_volume? && own?(action, "cloudflare_record.this[0]")
        return false unless action.type == "vsphere_virtual_disk" && action.update? && own_volume?(action) && covers?(action, "size")

        row(volume_title, gb(action.after("size")), was: gb(action.before("size")))
      end

      def volume_deleted?(action)
        if action.type == "vsphere_virtual_disk"
          return false unless action.delete? && own_volume?(action)

          gone(volume_title, gb(action.before("size")))
          return effect("bad", "Everything on this volume is erased, for good")
        end
        return false unless @change.attached_volume? && own?(action, "vsphere_virtual_machine.this") && action.update?

        disks = disk_changes(action) or return false # the detach, which the volume's row says
        disks[:removed].one? && TerraformPlan.volume_path(disks[:removed].first["path"]) == @change.volume_path && disks[:added].empty? && disks[:grown].empty? && covers_vm?(action)
      end

      def own_volume?(action) = TerraformPlan.volume_path(action.before("vmdk_path")) == @change.volume_path

      def volume_title = "Volume #{volume_name(@change.volume_path)}#{" on #{@name}" if @change.attached_volume?}"

      def volume_name(path) = File.basename(path.to_s, ".vmdk")

      def volume_origin(path) = path.to_s.split("/")[1] || "another instance"

      def created_volumes = @actions.select { _1.type == "vsphere_virtual_disk" && _1.create? }.map { TerraformPlan.volume_path(_1.after("vmdk_path")) }

      def volume_sizes(action) = plan_of(action).resources_of("vsphere_virtual_disk").values.to_h { [ TerraformPlan.volume_path(_1["vmdk_path"]), _1["size"] ] }

      # Whether the rule covers what an update of the VM changes besides its disks, which disk_changes reads.
      def covers_vm?(action, *known) = PlanSettings.left_over(action, known).all? { _1.top == "disk" }

      # What an update of a VM does to its disks, each known by its file or its label: { grown: [[old, new]], added:,
      # removed: }. nil when it does anything else to one, or a mark or an unknown value hides what it does. A volume's
      # size is its own resource's, so its disk's here follows it.
      def disk_changes(action)
        old = action.blocks("before", "disk") or return nil
        new = action.blocks("after", "disk")
        later = new.zip(action.unknown_blocks("disk")).to_h { |disk, unknown| [ disk_id(disk), unknown.to_h.select { _2 == true }.keys ] }
        before, after = [ old, new ].map { |disks| disks.to_h { [ disk_id(_1), _1 ] } }
        return nil if before.size != old.size || after.size != new.size # two disks the plan doesn't tell apart

        grown = []
        (before.keys & after.keys).each do |id|
          was, now = before[id], after[id]
          differ = (was.keys | now.keys | later[id]).select { was[_1] != now[_1] || later[id].include?(_1) } - PROVIDER_DISK
          differ -= %w[size] if id.first == :volume && volume_sizes(action)[id.last] == now["size"]
          next if differ.empty?
          return nil unless differ == %w[size] && id.first == :system && now["size"].is_a?(Integer) && now["size"] > was["size"].to_i

          grown << [ was, now ]
        end
        { grown:, added: after.except(*before.keys).values, removed: before.except(*after.keys).values }
      end

      VOLUME_DISK = %w[label attach path size unit_number datastore_id io_share_count storage_policy_id].freeze

      # Whether an added disk is only that volume: every other setting as it is when nobody sets it.
      def plain_disk?(disk)
        disk.except(*VOLUME_DISK, *PROVIDER_DISK).all? { |key, value| PlanSettings::DISK.key?(key) ? value == PlanSettings::DISK[key] : (value.blank? || value == 0) }
      end

      PROVIDER_DISK = %w[key device_address uuid].freeze

      def disk_id(disk) = disk["attach"] ? [ :volume, TerraformPlan.volume_path(disk["path"]) ] : [ :system, disk["label"] ]
    end
  end
end
