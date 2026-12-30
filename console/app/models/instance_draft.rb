# A request for an instance while it is being filled in (REQUEST-STEPS; mockups request-steps-*.html): what each step was
# given, kept on the server between the pages, so a reload, the browser's Back, a new sign-in or a deploy loses nothing
# saved. It is no instance and no change, and holds no name, address or capacity: VmRequest checks it, and makes the
# change on Review. Only its operator can open it, and it goes a week after its last save (InstanceDraftsJob).
#
# form holds only the keys below. No secret is typed in the form: a secret input takes the name of one, and text that
# can't be a name (a pasted password) isn't kept (not_names says which field it was in). PostgreSQL's may be to make one
# (MadePassword::MAKE), which is made when Review is sent, never before.
#
#   family, tenant, fixed, name, dns_zone, size, vcpus, memory_gb, disk_gb: as typed. accepted_for: the size that may go past 80%
#   volumes_accepted_for: the same for its disk with its volumes
#   rows: [{ "id", "name", "size_gb" }] a new volume, or [{ "id", "name", "volume_id" }] an attached one
#   gone: the names of volumes a request made again had and that are no more, until Volumes is saved
#   selected: [role]. inputs: { role => { input => text } }. backups: { "choice", "at", "zone" }
#   deploy_key: its deploy key's public half and who made it (InstanceKey), or "none" once it was said that it needs none
#   reach: { what the tenant can't reach yet => { "on" => "1", "alias" => name } }, once Services was saved (ServiceReach)
#   disks: { role => { input => { "on" => "system" } or { "on" => "row", "row" => id } or { "on" => "gone", "name" => name } } }
#
# A row's id is given once and never again, also after the row is removed, and a disk choice is kept by it: a renamed
# volume keeps its choices, and one with a removed volume's name doesn't get them. A choice whose row is removed is
# "gone", which is refused until another is made: it never becomes the system disk by itself.
class InstanceDraft < ApplicationRecord
  STEPS = %w[instance volumes services review].freeze
  KEPT = 1.week
  FIELDS = %w[family tenant rail name dns_zone size vcpus memory_gb disk_gb].freeze
  MAX_TEXT = 1_000
  MAX_BYTES = 32.kilobytes
  MAX_REACH = 60 # rows of what services must reach: more than the catalog can have
  # More rows than an instance takes, so a retired instance's volumes can be attached beside others and the step says so.
  MAX_ROWS = VmRequest::MAX_VOLUMES * 2

  # More text than a draft keeps: nothing is saved.
  class TooLarge < StandardError; end

  belongs_to :operator
  belongs_to :change_request, optional: true

  scope :stale, ->(now = Time.current) { where(updated_at: ...(now - KEPT)) }

  # The operator's draft of that id, or a new one, not saved yet. Another operator's isn't found.
  def self.open(id:, operator:)
    draft = find_by(id:) || new(id:, operator:)
    raise ActiveRecord::RecordNotFound unless draft.operator_id == operator.id

    draft
  end

  # As open, with nobody else saving it until the block's transaction ends: two first saves at once make one row.
  def self.with_lock_on(id:, operator:)
    transaction do
      connection.execute(sanitize_sql([ "SELECT pg_advisory_xact_lock(hashtext(?))", "instance_draft:#{id}" ]))
      yield open(id:, operator:)
    end
  end

  # What a page open since before the steps posts, the whole form at once: kept as a draft to look at on Review, never
  # sent. A request made again takes this way too (asked_by).
  def self.from_one_page(given, operator:)
    given = given.to_h
    draft = new(id: SecureRandom.uuid, operator:)
    typed = hash_of(given["volumes"]).values.map { hash_of(_1) }.reject { |row| row.values.all?(&:blank?) }
    attached = Array(given["attach_ids"]).map { { "volume_id" => _1.to_s } }
    services = hash_of(given["services"])
    draft.take("instance", given)
    draft.take("volumes", { "rows" => (typed + attached).each_with_index.to_h { |row, i| [ (i + 1).to_s, row ] } })
    # What was on a volume that is gone says so and asks again: it never becomes the system disk by itself.
    gone = Array(given["gone"])
    draft.form = draft.form.merge("gone" => gone) if gone.any?
    rows = gone.index_with("row:gone").merge(draft.rows.to_h { [ _1["name"], "row:#{_1['id']}" ] }).except("")
    draft.take("services", services.merge("shown" => "1", "disks" => hash_of(services["inputs"]).transform_values { |inputs| hash_of(inputs).transform_values { rows[_1] } }))
    draft.update!(reached: STEPS.index("review"), tried: STEPS)
    draft
  end

  # What a request's change asked for, as the one page posted it: its own size, its volumes and its services, each with its
  # volume. A volume that is kept at its path is attached, one under the request's own name too: a retired instance's of
  # that name. Else it is a new one, or one it attached and that has gone since.
  def self.asked_by(change)
    asked = change.files.first.fetch("write")
    services = change.files.find { _1.key?("services") }.to_h.dig("services", "services").to_h
    volumes = Array(asked["volumes"])
    kept = Volume.unattached.where(path: volumes.pluck("path")).index_by(&:path)
    added, gone = volumes.reject { kept.key?(_1["path"]) }.partition { _1["path"].to_s.start_with?("volumes/#{asked['name']}/") }
    { "family" => Image.family_of(asked["image_ovf"]), "tenant" => change.root, "rail" => asked["rail"] || Tenant.by_key(change.root)&.bare_rail&.posture, "name" => asked["name"], "dns_zone" => asked["dns_zone"], "size" => VmRequest::CUSTOM, "vcpus" => asked["num_cpus"].to_s,
      "memory_gb" => (asked["memory_mb"] / 1024).to_s, "disk_gb" => asked["disk_gb"].to_s,
      "volumes" => added.each_with_index.to_h { |volume, i| [ i.to_s, { "name" => volume["name"], "size_gb" => volume["size_gb"].to_s } ] },
      "attach_ids" => volumes.filter_map { kept[_1["path"]]&.id&.to_s }, "gone" => gone.pluck("name"),
      "services" => { "selected" => services.keys.index_with("1"), "inputs" => services.to_h { |role, inputs| [ role, { **({ PostgresUse::INPUT => "" } if role == PostgresUse::ROLE).to_h, **hash_of(inputs).transform_values { typed(_1) } } ] }, "backups" => backups_of(services) } }
  end

  # An input as its field has it: a secret by its name, a list with commas.
  def self.typed(value)
    case value
    when Hash then value["secret"].to_s
    when Array then value.join(", ")
    else value.to_s
    end
  end

  def self.backups_of(services)
    agent = hash_of(services[ServicesRequest::BACKUP_ROLE])
    { "choice" => [ agent["method"], (agent["interval"] if agent["method"] == "pg_dump") ].compact.join(":").presence || "none", "at" => agent["at"].to_s,
      "zone" => (BackupSchedule.new(agent).zone_name if agent["at"]) }.compact
  end
  private_class_method :typed, :backups_of

  def self.hash_of(value) = value.is_a?(Hash) ? value : {}

  # What the page of step was sent. For Services, "shown" says the cards were on it: without them (Instance access isn't
  # set up, or no catalog), nothing on the page says which services are wanted.
  def take(step, given)
    given = self.class.hash_of(given)
    taken = send(:"take_#{step}", given) # which may set the rows itself
    self.form = form.merge(taken)
    raise TooLarge if form.to_json.bytesize > MAX_BYTES || texts(form).any? { _1.length > MAX_TEXT }
  end

  # The tenant's list comes back in place of the one the link that opened the form gave.
  def free_tenant = self.form = form.except("fixed")

  def fixed? = form["fixed"] == true

  def add_row = rows.size < VmRequest::MAX_VOLUMES && self.rows = [ *rows, new_row("name" => "", "size_gb" => "") ]

  def remove_row(id) = self.rows = rows.reject { _1["id"].to_s == id.to_s }

  # Volumes to attach, by id: those the request says it can, each once.
  def attach(volumes)
    volumes.each { |volume| self.rows = [ *rows, new_row("name" => volume.name, "volume_id" => volume.id) ] unless rows.size >= MAX_ROWS || rows.any? { _1["volume_id"] == volume.id } }
  end

  # No service at all: Skip, on a page that couldn't show any.
  def drop_services = self.form = form.merge("selected" => [])

  # The row ids given while taking a page that isn't saved (another tab changed the draft): the page shows them, so no
  # other row may ever get them. Nothing else is saved, and the revision stays.
  def burn_row_ids! = update_columns(next_row:)

  # Its deploy key, made or pasted on Review, or "none". replaces: the fingerprint of the one the page showed, nil for none. The page
  # that asked goes on, so the revision stays: what it sends says which key it shows (VmRequest#submit!).
  def give_key!(key, replaces: nil)
    with_lock do
      raise SshKey::Refused, "This request was sent already. Reload the page" if change_request
      raise SshKey::Refused, "The deploy key is another by now. Reload the page" unless request.deploy_key_fingerprint == replaces

      update_columns(form: form.merge("deploy_key" => key), updated_at: Time.current)
    end
  end

  def rows = Array(form["rows"])

  # The form as the checks read it.
  def request
    VmRequest.new(**form.slice(*FIELDS, "accepted_for", "volumes_accepted_for", "rows", "disks", "not_names").symbolize_keys, reach_form: form["reach"], given_key: form["deploy_key"],
                  services: { "selected" => Array(form["selected"]).index_with { "1" }, "inputs" => form["inputs"], "backups" => form["backups"] })
  end

  # Saved, a revision on when anything in it changed.
  def keep!
    self.revision += 1 if form_changed? && persisted?
    save!
  end

  def reached?(step) = STEPS.index(step) <= reached

  def tried?(step) = tried.include?(step)

  # The step's problems are shown on it from now on.
  def try!(step) = tried?(step) || update!(tried: [ *tried, step ])

  # The step is fine: the next can be opened.
  def pass!(step) = update!(reached: [ reached, STEPS.index(step) + 1 ].max, tried: tried | [ step ])

  private

  def rows=(found)
    kept = found.to_h { [ _1["id"], _1["name"] ] }
    names = rows.to_h { [ _1["id"], _1["name"] ] }
    disks = form["disks"].to_h.transform_values do |inputs|
      inputs.transform_values { |choice| choice["on"] == "row" && !kept.key?(choice["row"]) ? { "on" => "gone", "name" => names[choice["row"]].to_s } : choice }
    end
    self.form = form.merge("rows" => found, "disks" => disks)
  end

  def new_row(values)
    row = { "id" => next_row, **values }
    self.next_row += 1
    row
  end

  def take_instance(given)
    typed = given.slice(*FIELDS).transform_values { text(_1) }
    typed["fixed"] = true if given["fixed"] == "1"
    accepted = form.merge(typed)
    typed.merge("accepted_for" => (VmRequest.new(**accepted.slice("size", "vcpus", "memory_gb", "disk_gb").symbolize_keys).size_key if given["accept_warning"] == "1"))
  end

  # The rows as the page has them, in its order. One whose id the draft doesn't hold (another tab removed it) gets a new
  # one, and an attached volume keeps what was saved of it.
  def take_volumes(given)
    held = rows.index_by { _1["id"].to_s }
    self.rows = self.class.hash_of(given["rows"]).first(MAX_ROWS).filter_map do |id, row|
      row = self.class.hash_of(row)
      values = row["volume_id"].present? ? attached_values(row["volume_id"]) : { "name" => text(row["name"]), "size_gb" => text(row["size_gb"]) }
      next unless values

      mine = held[id] if held[id]&.fetch("volume_id", nil) == values["volume_id"]
      mine ? mine.merge(values.except("volume_id")) : new_row(values)
    end
    self.form = form.except("gone")
    { "volumes_accepted_for" => (request.volumes_key if given["accept_warning"] == "1") }
  end

  def attached_values(id)
    volume = Volume.find_by(id: id.to_s[/\A\d{1,18}\z/])
    { "name" => volume.name, "volume_id" => volume.id } if volume
  end

  def take_services(given)
    return {} unless given["shown"] == "1"

    entries = VmRequest.new.catalog&.entries
    ticked = self.class.hash_of(given["selected"]).select { |_, on| on == "1" }.keys
    # The catalog can't be read since the page was drawn: what was ticked is kept, so the step is refused rather than sent
    # without it. Its settings aren't, since which of them is a secret isn't known.
    return { "selected" => ticked.grep(ServiceCatalog::NAME) } unless entries

    inputs, not_names = take_inputs(entries, self.class.hash_of(given["inputs"]))
    { "selected" => ticked & entries.keys, "inputs" => inputs, "not_names" => not_names,
      "disks" => take_disks(entries, self.class.hash_of(given["disks"])), "backups" => self.class.hash_of(given["backups"]).slice("choice", "at", "zone").transform_values { text(_1) }, "reach" => take_reach(self.class.hash_of(given["reach"])) }
  end

  def take_reach(given) = given.first(MAX_REACH).to_h.transform_values { |row| self.class.hash_of(row).slice("on", "alias").transform_values { text(_1) } }

  def take_inputs(entries, given)
    not_names = []
    inputs = given.slice(*entries.keys).to_h do |role, typed|
      specs = entries.fetch(role).settings
      [ role, MadePassword.typed(role, self.class.hash_of(typed)).slice(*specs.keys).to_h do |input, value|
        value = text(value).strip
        pasted = specs.dig(input, "type") == "secret" && value.present? && !ServiceCatalog::ENV_NAME.match?(value) && !(MadePassword.input?(role, input) && value == MadePassword::MAKE)
        not_names << "#{role}.#{input}" if pasted
        [ input, pasted ? "" : value ]
      end ]
    end
    uses = PostgresUse.typed(given) # chosen on its card, though it isn't one of its settings
    inputs[PostgresUse::ROLE] = inputs[PostgresUse::ROLE].merge(PostgresUse::INPUT => (uses == PostgresUse::OTHERS ? uses : "")) if uses && inputs.key?(PostgresUse::ROLE)
    [ inputs, not_names ]
  end

  # Each path's disk as picked on the page. One with nothing picked keeps what it had: a volume that is gone stays gone.
  def take_disks(entries, given)
    entries.values.select { _1.placements.any? }.to_h do |entry|
      had = form["disks"].to_h[entry.name].to_h
      [ entry.name, entry.placements.keys.index_with { |input| disk_choice(self.class.hash_of(given[entry.name])[input].to_s) || had[input] }.compact ]
    end.compact_blank
  end

  def disk_choice(posted)
    return { "on" => "system" } if posted == "system"
    return unless posted.start_with?("row:")

    row = rows.find { "row:#{_1['id']}" == posted }
    row ? { "on" => "row", "row" => row["id"] } : { "on" => "gone", "name" => "" }
  end

  def text(value) = value.is_a?(String) ? value : ""

  def texts(value)
    case value
    when Hash then value.flat_map { |key, inner| [ key.to_s, *texts(inner) ] }
    when Array then value.flat_map { texts(_1) }
    else [ value.to_s ]
    end
  end
end
