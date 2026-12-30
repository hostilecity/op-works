# What Request instance's Review shows (REQUEST-STEPS; mockups request-steps-review*.html): the whole request in words, and
# a fingerprint of them, which the page posts. If what would be requested reads otherwise by then (another tab's save, a
# new image, a changed size), VmRequest#submit! makes nothing and Review is shown again.
class RequestReview
  # on: where it goes, as Review shows it: "volume" and a name, "system", or "unmade" (nothing chosen, or a volume that is gone).
  Disk = Data.define(:kept, :on, :volume)
  Service = Data.define(:role, :title, :lines, :disks)
  # gb: nil while it isn't known. from: the retired instance an attached one comes from, or nil for a new one.
  VolumeLine = Data.define(:name, :gb, :from, :services)

  def initialize(request)
    @request = request
  end

  def fingerprint = Digest::SHA256.hexdigest([ facts, volumes.map(&:to_h), services.map { |service| service.to_h.merge(disks: service.disks.map(&:to_h)) }, *reach.presence ].to_json)

  def facts
    @facts ||= { name: @request.name, hostname: @request.hostname, tenant: @request.tenant.present? ? Tenants::Roots.label(@request.tenant) : nil, rail: (@request.rail_record&.label if @request.rail_choices.any?), size:, disk_gb: @request.resources[:disk_gb],
                 system: ImageFamilies[@request.family]&.label, image: image_label, wildcard: @request.wildcard }.compact
  end

  def volumes
    @volumes ||= @request.asked_rows.map do |row|
      volume = @request.volume_of(row) if row["volume_id"]
      VolumeLine.new(name: @request.row_name(row), gb: @request.row_gb(row), from: volume&.volumes_file, services: titles_on(row))
    end
  end

  # What its tenant may reach once this is approved: { "to", "alias" or the other tenant's instance }. Empty while its services have a problem.
  def reach
    @reach ||= @request.reach.adding.map { |row| { to: row.to, port: row.port, through: @request.reach.chosen_alias(row) || (row.target ? row.target["vm"] : row.alias_name), into: row.target&.fetch("tenant") } }
  end

  # Those ticked, then what they need, each with its settings and where its data goes.
  def services
    @services ||= begin
      given = @request.services
      shown = @request.service_cards.map(&:name) & @request.service_names
      shown.partition { @request.chosen.include?(_1) }.flatten.map { service(_1, given.fetch(_1)) }
    end
  end

  private

  def size
    vcpus, memory_gb = @request.resources.values_at(:vcpus, :memory_gb)
    name = @request.custom? ? "Custom" : @request.instance_type&.name
    "#{name} · #{vcpus} vCPU, #{memory_gb} GB memory" if name && vcpus && memory_gb
  end

  def image_label
    image = @request.image or return
    image[:label].presence || File.basename(image[:ovf_path])
  end

  def titles_on(row)
    @request.service_names.select { |role| placements(role).any? { @request.placed(role, _1).row == row } }.map { @request.catalog.fetch(_1).title }
  end

  def placements(role) = @request.catalog.fetch(role).placements.keys

  def service(role, inputs)
    entry = @request.catalog.fetch(role)
    needed_by = @request.locked[role]
    lines = needed_by ? [ "Added for #{needed_by.to_sentence}" ] : []
    lines += entry.settings.filter_map { |input, spec| role == MadePassword::ROLE && input == MadePassword::INPUT && @request.makes_password? ? "Password made for you, shown once" : setting(spec, inputs[input]) if inputs.key?(input) }
    lines << (@request.uses_others? ? "Apps on other instances can use it. #{@request.use_opens.chomp('.')}" : "Only apps on #{@request.name} can use it") if role == PostgresUse::ROLE && @request.use_offered?
    lines << backups if @request.catalog.parts_of(role).any? { _1.name == ServicesRequest::BACKUP_ROLE }
    Service.new(role:, title: entry.title, lines:, disks: placements(role).map { disk(role, _1) })
  end

  def setting(spec, value)
    case spec["type"]
    when "hostname" then value
    when "secret" then "#{self.class.secret_label(spec)} from #{value['secret']}"
    else "#{spec['label']}: #{Array(value).join(', ')}"
    end
  end

  # A secret's label without whose it is, which its card says: "Application user's password" is "Password".
  def self.secret_label(spec) = spec["label"].sub(/\A.+'s (\w)/) { Regexp.last_match(1).upcase }

  def backups
    return "No backups" if @request.backup_choice == "none"

    how = @request.backup_choice == "pgbackrest" ? "continuously (pgBackRest)" : VmRequest::BACKUP_CHOICES.fetch(@request.backup_choice).downcase
    "Backed up #{how} at #{BackupSchedule.new(@request.backups).words}"
  end

  def disk(role, input)
    placed = @request.placed(role, input)
    on = if placed.state == :row then "volume"
    elsif placed.state == :system || !@request.asks_disk?(role, input) then "system"
    else "unmade"
    end
    Disk.new(kept: VmRequest.kept_words(role).capitalize, on:, volume: placed.name)
  end
end
