module Runs
  class ChangeSummary
    # Instances, their DNS records and their volumes.
    module InstanceRules
      private

      CARD = [ "network_interface", 0 ].freeze
      IMAGE = [ "ovf_deploy", 0, "local_ovf_path" ].freeze

      def request?(action)
        if own?(action, "vsphere_virtual_machine.this") then action.create? && new_instance(action)
        elsif own?(action, "cloudflare_record.this[0]") then action.create? && new_record(action)
        elsif action.type == "vsphere_virtual_disk" then action.create? && new_volume(action)
        end
      end

      def new_instance(action)
        disks = action.disks("after") or return false
        row("New instance", say(action, :after, "name"), note: made_of(action))
        path = action.after(*IMAGE)
        found = Image.find_by(ova_path: path.to_s)
        say(action, :after, *IMAGE) { found ? "Image #{found.version}" : path }
        found ? row("System", ImageFamilies[found.family]&.label || found.family, note: "Image #{found.version}") : row("System", path.presence || "Unknown")
        disks.each { |file, disk| attached(action, file) if disk["attach"] }
        true
      end

      # The key first boot lets the console in with (Runs::ConsoleKey), inside the user data the plan hides.
      def about_console_key = row("Console's SSH key", @change.console_key)

      # Everyone's (SSH-KEYS). And its deploy key by itself when the change gives it one, with whose it is, since nothing asked for a code
      # when it was made, or when the plan doesn't say that the instance gets it.
      def about_ssh_keys
        keys = Array(@change.ssh_keys)
        keys.any? ? row("SSH keys", key_names(keys).to_sentence) : about_console_key
        read = keys.any? { _1["kind"] == "deploy" }
        deploy_key_row(@change.instance_key || tenants_key || own_key, read:) if @change.instance_key || tenants_key || (@change.planned_deploy_key && !read)
      end

      # For a change from before a key was one instance's: its tenant's, with who made it.
      def tenants_key
        key = @change.planned_deploy_key || @change.files.last.dig("deploy_key", "public_key")
        return unless @change.gives_tenant_key? && key

        known = SshKey.find_by(kind: "deploy", tenant: @change.root, public_key: key)
        { "public_key" => key, "by" => known&.made_by_label, "at" => known&.made_at&.iso8601 }
      end

      def own_key = Instance.current.find_by(tenant: @change.root, name: @name)&.deploy_key || { "public_key" => @change.planned_deploy_key }

      # Two of one name are told apart, so none passes for the owner's.
      def key_names(keys)
        names = keys.map { _1["name"] }
        keys.map { |key| names.count(key["name"]) > 1 ? "#{key['name']} (#{key['fingerprint'].first(15)}…)" : key["name"] }
      end

      def about_removed_key(names)
        row("Deploy key", "Comes off #{@name}", note: "Deploys with it stop working", lines: removed_keys)
        @puts_key = { "puts_key_on" => names }
        @carries_on = true
      end

      # The fingerprints it takes off: its key's last, after those it took the place of by hand (InstanceKey.going).
      def removed_keys
        has = Instance.current.find_by(tenant: @change.root, name: @name)
        has&.deploy_key&.fetch("fingerprint") == @change.removes && @change.removes ? InstanceKey.going(has) : [ @change.removes ].compact
      end

      # One key in another's place, in one write (mockup deploy-key-replace-approve.html).
      def replaced_key_rows
        deploy_key_row(@change.instance_key, label: "New key goes on")
        row("Old key comes off", "Stops working at the same time", lines: @change.replaced_keys - [ Integrations::InstanceAccess.fingerprint(@change.instance_key["public_key"]) ])
        row("Restarts", "Nothing")
      end

      def deploy_key_row(key, read: true, label: "New deploy key")
        by = key["by"] ? "#{key['pasted'] ? 'Pasted' : 'Made'} by #{key['by']}, #{Time.zone.parse(key['at']).utc.strftime('%-d %b %H:%M')} UTC" : "Nobody made it in this console: check whose it is"
        row(label, "Opens #{@name}", note: by, lines: [ ("It couldn't be read from the plan" unless read), Integrations::InstanceAccess.fingerprint(key["public_key"]) ].compact)
      end

      # A change that only gives an instance that is there its deploy key. Its plan has nothing of its own. The run that puts it there adds
      # every key main lists, so one that is on every instance is said too, unless it is known to be there. One from before a key was one
      # instance's says what was approved: it isn't planned again without its approval being asked again.
      def about_deploy_key
        there = Instance.current.where(tenant: @change.root, name: @name).to_a
        there = Instance.current.where(tenant: @change.root, in_git: true, in_state: true, deploy_key: nil).order(:name).to_a if @change.gives_tenant_key?
        names = there.map(&:name)
        return about_removed_key(names) if @change.removes_key?

        @change.replaces_key ? replaced_key_rows : deploy_key_row(@change.instance_key || tenants_key)
        row("Goes on", names.to_sentence) if @change.instance_key.nil?
        off = there.select { _1.power_state == "off" }.map(&:name)
        effect("note", "#{off.to_sentence} #{off.one? ? 'is' : 'are'} off: the #{'new ' if @change.replaces_key}key goes on once #{off.one? ? "it's" : "they're"} back") if off.any?
        also = SshKey.given.reject { |key| there.all? { _1.opened_by?(key.fingerprint) } }.map(&:name)
        effect("note", "#{also.to_sentence} #{also.one? ? 'goes' : 'go'} on too, where #{also.one? ? "it's" : "they're"} missing") if also.any?
        effect("note", "Whoever has it can do anything on #{names.to_sentence}") unless @change.replaces_key
        @puts_key = { "puts_key_on" => names, "puts_key" => Integrations::InstanceAccess.fingerprint(@change.files.first["deploy_key"]["public_key"]) }
        @carries_on = true
      end

      # A key that goes on every instance. Its plans have nothing of its own.
      def about_ssh_key
        return about_removed_common_key if @change.removes_common_key?

        key, console = @change.files.first["personal_keys"]["add"], @change.rotates_consoles_key?
        out = console ? ConsoleKeyRotation.current&.never_let_in.to_a : []
        row(key["rotates"] ? "New key" : "New SSH key", console ? "Console, Ed25519" : key["name"], lines: [ Integrations::InstanceAccess.fingerprint(key["public_key"]) ])
        there = Instance.current.where(in_git: true, in_state: true).order(:name).to_a - out
        off = there.select { _1.power_state == "off" }.map(&:name)
        names = there.map(&:name).to_sentence
        note = [ (names if there.many?), ("#{off.to_sentence} #{off.one? ? 'is' : 'are'} off: it goes on once #{off.one? ? "it's" : "they're"} back" if off.any?) ].compact.join(". ")
        row("Goes on", there.many? ? "All #{there.size} instances" : names.presence || "Every new instance", note:)
        if key["rotates"] # mockup keys-rotate-approve.html
          row("Old key", console ? "Taken off once the console has signed in with the new one on #{there.one? ? 'it' : "all #{there.size}"}, in a second pull request that this approves too" : "Comes off as the new one goes on", lines: [ key["rotates"] ])
          row("Not on", out.map(&:name).to_sentence, note: "The console never signed in there") if out.any?
          row("Restarts", "Nothing")
        end
        said = "The console's database is backed up before the old key goes" if console
        said ||= key["rotates"] ? "If you can't sign in with the new key, rotate it again or add another in Settings, SSH keys" : "Whoever has it can do anything on every instance"
        effect("note", said)
        @carries_on = true
      end

      def about_removed_common_key
        row("SSH key", @change.files.first["personal_keys"]["remove"]["name"], note: "Comes off every instance", lines: [ @change.removes_common ])
        @carries_on = true
      end

      # A new instance's size, and the network it joins.
      def made_of(action)
        size = [ "#{say(action, :after, 'num_cpus') { "#{_1} vCPU" }}", say(action, :after, "memory") { "#{memory(_1)} memory" } ]
        system = system_disk(action, "after")
        size << say(action, :after, "disk", system, "size") { "#{gb(_1)} system disk" } if system
        size << network_of(action, :after)&.then { "on #{_1}" }
        size.compact.join(", ")
      end

      # The label of its one disk that isn't a volume, or nil.
      def system_disk(action, side)
        own = action.disks(side).to_h.reject { _2["attach"] }
        own.keys.first if own.one?
      end

      # The network its card is on, or nil when no plan of the change looked it up: then nothing says it.
      def network_of(action, side)
        name = network_name(action.public_send(side, *CARD, "network_id"))
        name && tell(action, side, *CARD, "network_id", name)
      end

      LEGACY_NETWORKS = { "Public Network" => "the public network", "Protected Network" => "the protected network", "Private Network" => "the private network" }.freeze

      # A port group's name in words, from what the plans looked up (modules/placement): a tenant's is t_<name>, or t_<name>_<posture>.
      def network_name(id)
        name = id.present? && @plans.each_value.flat_map { _1.resources_of("vsphere_network", data: true).values }.find { _1["id"] == id }&.dig("name") or return nil
        LEGACY_NETWORKS[name] || Tenant.networked.find { |tenant| TenantRail.names_of(tenant.name).include?(name) }&.then { "tenant #{_1.name}'s network" } || "network #{name}"
      end

      # A volume the new instance takes: one this plan creates has its own row.
      def attached(action, path)
        through(action, "disk", path)
        words = say(action, :after, "disk", path, "path") { volume_words(path, volume_sizes(action)[path]) }
        row("Attached volume", words, note: "With what's on it, from #{volume_origin(path)}") unless created_volumes.include?(path)
      end

      def volume_words(path, size) = [ volume_name(path), (gb(size) if size) ].compact.join(", ")

      def new_record(action)
        address = action.after("content")
        row("Address", fqdn(action, :after), note: ("Points at #{say(action, :after, 'content')}" unless address.blank? || address == PlanAction::LATER))
      end

      # A volume of this instance's own, by its file: another's isn't this change's.
      def new_volume(action)
        path = TerraformPlan.volume_path(action.after("vmdk_path"))
        return false unless path == "volumes/#{@name}/#{volume_name(path)}.vmdk"

        say(action, :after, "vmdk_path") { volume_name(path) }
        row("New volume", "#{volume_name(path)}, #{say(action, :after, 'size') { gb(_1) }}")
      end

      def resize?(action)
        return follows_address?(action) if own?(action, "cloudflare_record.this[0]")
        return false unless own?(action, "vsphere_virtual_machine.this") && action.update?

        sizes(action)
        system_disk_grows(action)
        true
      end

      def sizes(action, name = @name)
        changed = action.changed.map(&:key)
        both(action, "#{name}'s vCPU", "num_cpus") if changed.include?("num_cpus")
        both(action, "#{name}'s memory", "memory") { memory(_1) } if changed.include?("memory")
      end

      # A row of one setting, before and after.
      def both(action, label, *path, note: nil, &) = row(label, say(action, :after, *path, &), was: say(action, :before, *path, &), note:)

      # Its system disk, bigger: a smaller one has no row, since no plan should have it.
      def system_disk_grows(action)
        label = system_disk(action, "after")
        return unless label && label == system_disk(action, "before")

        was, now = [ :before, :after ].map { action.public_send(_1, "disk", label, "size") }
        both(action, "#{@name}'s system disk", "disk", label, "size") { gb(_1) } if was.is_a?(Integer) && now.is_a?(Integer) && now > was
      end

      # The record's address, read again from the instance once it is back: a value the plan can't know yet, or the one
      # the instance has now.
      def follows_address?(action)
        return false unless action.update?

        both(action, fqdn(action, :after), "content") if action.changed.any? { _1.key == "content" }
        kept_for(action)
        true
      end

      # From an hour to 5 minutes (DNS-TTL); any other time is left to be listed.
      LIVES = { 3600 => "1 hour", 300 => "5 minutes" }.freeze

      # Its row is marked, so that the page of several tenants tells it from all else.
      def kept_for(action)
        return unless life_changes?(action)

        name = fqdn(action, :after)
        both(action, "#{name}'s DNS record is remembered for", "ttl") { LIVES[_1] }
        @rows.last["dns_time"] = name if @change.puts_back_several?
      end

      def life_changes?(action) = action.changed.any? { _1.key == "ttl" } && [ :before, :after ].all? { LIVES.key?(action.public_send(_1, "ttl")) }

      # Whether that is all that changes, which its row says.
      def only_kept_for?(action) = action.type == "cloudflare_record" && action.update? && life_changes?(action) && action.changed.all? { _1.key == "ttl" || PlanSettings.provider_only?(action.type, _1) }

      def retire?(action)
        return tunnel_removed?(action) if action.address.start_with?("module.tunnel_#{@name}.")
        host = Generated::TunnelFile.hostname_at(action.address) and return taken_over_retired?(action, host)
        return access_control?(action) if action.address.start_with?("module.access_control_#{@name}.")
        return false unless action.delete?
        return gone("Address", fqdn(action, :before)) if own?(action, "cloudflare_record.this[0]")
        return part_of(action, "goes with the instance") if own?(action, MARKER)
        return false unless own?(action, "vsphere_virtual_machine.this")

        disks = action.disks("before") or return false
        gone("Instance", @name)
        effect("bad", "#{@name} and its system disk are erased, for good")
        kept_volumes(action, disks)
      end

      # The volumes an instance leaves behind, which no action touches.
      def kept_volumes(action, disks)
        touched = @actions.select { _1.type == "vsphere_virtual_disk" }.map { TerraformPlan.volume_path(_1.before("vmdk_path")) }
        disks.select { |path, disk| disk["attach"] && !touched.include?(path) }
             .each { |path, disk| effect("note", "Kept: volume #{volume_words(path, volume_sizes(action)[path] || disk['size'])}") }
        true
      end

      # modules/vm's rebuild marker (VOLUME-REBUILD): the first plan after the module took it creates one for every
      # instance, which changes nothing on it (TerraformPlan.marker_create?). Said once, whatever the change, so the plan's
      # count of things to add is accounted for.
      MARKER = "terraform_data.rebuild".freeze

      def marker?(action)
        return false unless action.create? && action.type == "terraform_data" && action.address.match?(/\Amodule\.[^.]+\.terraform_data\.rebuild\z/)

        part_of(action, "a record for later rebuilds, which marked says")
        (@marked ||= []) << action.address[/\Amodule\.([^.\[]+)/, 1]
      end

      def marked
        others = @marked.to_a - (%w[request move].include?(@change.kind) ? [ @name ] : [])
        effect("note", "#{others.to_sentence} #{others.one? ? 'gets' : 'get'} a record for later rebuilds, which changes nothing on #{others.one? ? 'it' : 'them'}") if others.any?
      end

      # A rebuild: the instance made again from an image with its volumes, through its marker, and its record after it. A
      # plan that finishes one whose instance is gone already only creates it.
      def rebuild?(action)
        return action.update? if own?(action, MARKER)
        return follows_address?(action) || (action.create? && new_record(action)) if own?(action, "cloudflare_record.this[0]")
        return false unless own?(action, "vsphere_virtual_machine.this") && (action.replace? || action.create?)

        disks = action.disks("after") or return false
        action.create? ? created_again(action, disks) : replaced(action)
        effect("warn", "#{@name} is down until it's done")
        kept_volumes(action, action.create? ? disks : disks.slice(*action.disks("before").to_h.keys))
      end

      def created_again(action, disks)
        disks.each { |path, disk| say(action, :after, "disk", path, "path") { volume_words(path, volume_sizes(action)[path] || disk["size"]) } if disk["attach"] }
        row(say(action, :after, "name"), "Created again", note: "From #{say(action, :after, *IMAGE) { image_of(_1) }}, #{made_of(action)}")
      end

      def replaced(action)
        both(action, "#{@name}'s image", *IMAGE) { image_of(_1) }
        sizes(action)
        system_disk_grows(action)
        network_moves(action)
        both(action, "#{@name}'s guest type", "guest_id") if action.changed.any? { _1.key == "guest_id" && !harmless?(action, _1) }
        lost = Array(@change.rebuild_data_lost) | (Instance.current.find_by(tenant: @change.root, name: @name)&.then { RebuildRequest.new(instance: _1).data_on_system_disk }).to_a
        effect("bad", "#{@name} is replaced: everything on its system disk is erased, for good#{", #{lost.to_sentence} included" if lost.any?}")
        return unless action.changed.any? { _1.key == "network_interface[].mac_address" }

        both(action, "#{@name}'s network card", *CARD, "mac_address")
        effect("warn", "#{@name}'s IP address may change")
      end

      def network_moves(action)
        return if action.changed.none? { _1.key == "network_interface[].network_id" }

        was, now = network_of(action, :before), network_of(action, :after)
        row("#{@name}'s network", now, was:) if was && now
      end

      # An image's version, or the whole path of one the console doesn't know: two folders may each have a debian13.ova.
      def image_of(path) = Image.find_by(ova_path: path.to_s)&.version || path.presence || "Unknown"

      # What approving a plan with nothing for the instance still does: its services and volumes are set up again (ApplyJob).
      def carries_on_rebuilding
        return if @actions.any? { _1.type == "vsphere_virtual_machine" && own?(_1, "vsphere_virtual_machine.this") }

        @carries_on = true
        effect("note", "#{@name} is rebuilt already. Approving sets up its volumes and services.")
      end

      # The same for a grow whose disk an earlier run grew (VolumeSequence#grown_before).
      def carries_on_growing
        return if @actions.any? { _1.type == "vsphere_virtual_disk" && own_volume?(_1) }

        @carries_on = true
        effect("note", "The disk is #{gb(@change.grown_to)} already.#{' Approving grows its filesystem.' if @change.attached_volume?}")
      end

      # The same for a Delete whose file is gone (Runs::ChangeRequestWork#gone_already?).
      def carries_on_deleting
        return if @actions.any? { _1.type == "vsphere_virtual_disk" && own_volume?(_1) }

        @carries_on = true
        effect("note", "The disk was deleted already.")
      end

      # An Add or an Attach: the volume's own file created, or left alone, and the instance given that one disk.
      def volume_added?(action)
        return follows_address?(action) if own?(action, "cloudflare_record.this[0]")
        return @change.kind == "volume_add" && action.create? && new_volume(action) if action.type == "vsphere_virtual_disk"
        return false unless own?(action, "vsphere_virtual_machine.this") && action.update?

        added = action.disks("after").to_h.keys - action.disks("before").to_h.keys
        return false unless added.one?

        path, size = added.first, volume_sizes(action)[added.first]
        words = "#{volume_name(path)}, #{gb(size)}"
        through(action, "disk", path) if @change.kind == "volume_add"
        return false unless size && (@change.kind == "volume_attach" || created_volumes.include?(path))

        say(action, :after, "disk", path, "path") { words }
        @change.kind == "volume_add" || row("Volume #{words}", @name, was: "Unattached")
      end

      def volume_grown?(action)
        return follows_address?(action) if @change.attached_volume? && own?(action, "cloudflare_record.this[0]")
        return false unless action.type == "vsphere_virtual_disk" && action.update? && own_volume?(action)

        both(action, volume_title, "size") { gb(_1) }
      end

      def volume_deleted?(action)
        if action.type == "vsphere_virtual_disk"
          return false unless action.delete? && own_volume?(action)

          gone(volume_title, gb(action.before("size")))
          return effect("bad", "Everything on this volume is erased, for good")
        end
        return false unless @change.attached_volume? && own?(action, "vsphere_virtual_machine.this") && action.update?

        path = TerraformPlan.volume_path(@change.volume_path) # the detach, which the volume's row says
        through(action, "disk", path)
        say(action, :before, "disk", path, "path") { volume_title }
        true
      end

      def volume_detached?(action)
        return false unless own?(action, "vsphere_virtual_machine.this") && action.update?

        path = TerraformPlan.volume_path(@change.volume_path)
        row("Volume #{volume_name(path)}, #{gb(volume_sizes(action, side: "before")[path])}", "Unattached", was: "On #{@name}")
        effect("warn", "#{@name} can't use /srv/#{volume_name(path)} any more")
        effect("note", "Everything on the volume is kept")
        effect("note", "#{@name} keeps running")
        true
      end

      def own_volume?(action) = TerraformPlan.volume_path(action.before("vmdk_path")) == @change.volume_path

      def volume_title = "Volume #{volume_name(@change.volume_path)}#{" on #{@name}" if @change.attached_volume?}"

      def volume_name(path) = File.basename(path.to_s, ".vmdk")

      def volume_origin(path) = path.to_s.split("/")[1] || "another instance"

      def created_volumes = @actions.select { _1.type == "vsphere_virtual_disk" && _1.create? }.map { TerraformPlan.volume_path(_1.after("vmdk_path")) }

      def volume_sizes(action, side: "after") = plan_of(action).resources_of("vsphere_virtual_disk", side:).values.to_h { [ TerraformPlan.volume_path(_1["vmdk_path"]), _1["size"] ] }
    end
  end
end
