# Request a VM (P2-REQUEST, FR-2.2, AC-2.1; mockup request.html): the form's values, checked, and turned into a change
# request with one generated file (ChangeRequest.propose!). Name, project, size from the catalog or custom, disk, and the
# fleet agent, opt-in, which needs a one-time fleet-cmdb token sealed to the worker. The image is the default (Phase 3
# brings choices); services and backups arrive with Phases 4 and 5.
class VmRequest
  include ActiveModel::Model
  include ActiveModel::Attributes

  CUSTOM = "custom".freeze
  TOKEN = /\A[A-Za-z0-9._~+\/=-]{16,512}\z/ # one line of token characters; its value is fleet-cmdb's to check
  GUEST_ID = "debian11_64Guest".freeze # what this ESXi host accepts for Debian 13 (OQ-5)

  attribute :project, :string
  attribute :name, :string
  attribute :size, :string # an InstanceType id, or "custom"
  attribute :vcpus, :integer
  attribute :memory_gb, :integer
  attribute :disk_gb, :integer
  attribute :fleet_agent, :boolean, default: false
  attribute :fleet_token, :string
  attribute :accept_warning, :boolean, default: false

  validates :project, inclusion: { in: ->(_) { Rails.configuration.x.console.fetch(:projects) }, message: "isn't a project" }
  validate :name_is_free
  validate :size_is_known
  validate :token_given_with_agent
  validate :image_is_set
  validate :fits_capacity

  def self.image = Rails.configuration.x.console[:default_image].to_h.symbolize_keys.slice(:label, :ovf_path)

  def self.image_set? = image[:ovf_path].to_s.match?(Generated::InstanceFile::IMAGE)

  def name = super.to_s.strip.downcase

  # As pasted, without surrounding spaces, which would reach the VM (review R89-3).
  def fleet_token = super.to_s.strip.presence

  def instance_type = size.to_s.match?(/\A\d{1,18}\z/) ? InstanceType.find_by(id: size) : nil

  def custom? = size == CUSTOM

  # The size asked for: the catalog size's, or what was typed; a disk typed for a catalog size replaces its default.
  def resources
    type = instance_type
    { vcpus: custom? ? vcpus : type&.vcpus, memory_gb: custom? ? memory_gb : type&.memory_gb, disk_gb: disk_gb.presence || type&.disk_gb }
  end

  def capacity = (@capacity ||= Capacity.new)

  def capacity_result
    @capacity_result ||= resources.values.all? { _1.is_a?(Integer) && _1.positive? } ? capacity.check(**resources) : nil
  end

  # Creates the change and starts its propose run, sealing the token to the worker. Returns the change, or nil when the
  # form has errors.
  def submit!(actor:)
    return nil unless valid?

    ChangeRequest.transaction do
      # One request at a time, checked again under the lock: two at once can't take one name or the last of the
      # capacity (review R89-6).
      ChangeRequest.connection.execute(ChangeRequest.sanitize_sql([ "SELECT pg_advisory_xact_lock(hashtext(?))", "vm_request.submit" ]))
      @capacity = @capacity_result = nil
      raise ActiveRecord::Rollback unless valid?

      values = { "name" => name, "num_cpus" => resources[:vcpus], "memory_mb" => resources[:memory_gb] * 1024, "disk_gb" => resources[:disk_gb],
                 "guest_id" => GUEST_ID, "fleet_agent" => fleet_agent, "image_ovf" => self.class.image[:ovf_path] }
      change = ChangeRequest.propose!(project:, title: "Request #{name} (#{project})", files: [ { "write" => values } ], actor:)
      change.seal_token!(fleet_token) if fleet_agent
      change
    end || nil
  end

  private

  def name_is_free
    return errors.add(:name, "must be 2 to 63 lowercase letters, digits and hyphens, starting with a letter and not ending with a hyphen") unless Generated::InstanceFile::NAME.match?(name)
    return errors.add(:name, "is reserved") if Generated::InstanceFile::RESERVED.include?(name)
    return errors.add(:name, "is already an instance") if Instance.current.exists?(name:)
    return errors.add(:name, "is already requested") if ChangeRequest.where(state: ChangeRequest::OPEN).any? { |change| change.file_operations.any? { |op, file| op == :write && file.name == name } }

    taken = Dns.taken(name)
    errors.add(:name, "already resolves in DNS (#{taken})") if taken
  end

  def size_is_known
    return errors.add(:size, "is required") if size.blank?
    return errors.add(:size, "isn't in the catalog") unless custom? || instance_type

    { vcpus: 1..256, memory_gb: 1..4096, disk_gb: 1..65_536 }.each do |field, range|
      next if field != :disk_gb && !custom?
      next if field == :disk_gb && disk_gb.nil? && !custom?

      value = public_send(field)
      typed = @attributes[field.to_s].value_before_type_cast # "1.5" casts to 1: what was typed decides
      whole = typed.is_a?(Integer) || typed.to_s.strip.match?(/\A\d{1,9}\z/)
      errors.add(field, "must be a whole number from #{range.first} to #{range.last.to_fs(:delimited)}") unless whole && value.is_a?(Integer) && range.cover?(value)
    end
  end

  def token_given_with_agent
    return unless fleet_agent

    errors.add(:fleet_token, "is required with the agent: pre-register the host in fleet-cmdb and paste its one-time token") if fleet_token.blank?
    errors.add(:fleet_token, "isn't a token: paste it as fleet-cmdb shows it, on one line") if fleet_token.present? && !fleet_token.match?(TOKEN)
  end

  def image_is_set
    errors.add(:base, "No default image is set: put the Packer OVA on the worker's volume and name it in config/console.yml") unless self.class.image_set?
  end

  def fits_capacity
    result = capacity_result or return
    case result.status
    when :unset, :refused then errors.add(:base, result.messages.join(" "))
    when :warn then errors.add(:accept_warning, "is needed: #{result.messages.drop(1).join(' ')}") unless accept_warning
    end
  end

  # Whether <name>-vm already resolves in one of the projects' zones (P2-REQUEST): a record Terraform doesn't manage
  # would make the apply fail, or worse, shadow it.
  module Dns
    TIMEOUT = 1 # per query
    BUDGET = 3 # for the whole check, however many zones (review R89-7)

    module_function

    def taken(name)
      zones = Array(Integration.for("cloudflare").settings["zones"]).grep(/\A[a-z0-9.-]+\z/)
      Timeout.timeout(BUDGET) do
        Resolv::DNS.open do |dns|
          dns.timeouts = TIMEOUT
          zones.each do |zone|
            host = "#{name}-vm.#{zone}"
            return host if dns.getresources(host, Resolv::DNS::Resource::IN::A).any? || dns.getresources(host, Resolv::DNS::Resource::IN::CNAME).any?
          end
        end
      end
      nil
    rescue Resolv::ResolvError, SocketError, SystemCallError, Timeout::Error
      nil # DNS that can't be asked doesn't block a request; Terraform refuses a record that exists
    end
  end
end
