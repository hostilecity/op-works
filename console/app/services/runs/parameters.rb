module Runs
  # A job type's typed parameters (FR-S.1, ADR 0003): closed, validated on the server before a run is queued. Every
  # value is one of these kinds; there is no free text, command line, script or path, and no parameter a type did not
  # declare. Values come out normalised (string keys, integers as integers).
  class Parameters
    NAME = /\A[a-z][a-z0-9-]{0,62}\z/ # an instance or role name, as Terraform and Ansible use them

    Spec = Data.define(:name, :kind, :options)

    attr_accessor :cross_check

    def initialize = @specs = {}

    def define(name, kind, **options)
      raise ArgumentError, "unknown parameter kind #{kind.inspect}" unless KINDS.include?(kind)

      @specs[name.to_s] = Spec.new(name: name.to_s, kind:, options:)
    end

    def names = @specs.keys

    def each(&) = @specs.each_value(&)

    # [values, errors]: values are the normalised parameters when errors is empty.
    def validate(raw)
      # Request parameters are allowed through unfiltered: this schema is the filter (review R71-15).
      raw = raw.to_unsafe_h if raw.is_a?(ActionController::Parameters)
      return [ {}, { "parameters" => "must be a set of named values" } ] unless raw.is_a?(Hash)

      raw = raw.transform_keys(&:to_s)
      errors = (raw.keys - names).to_h { |name| [ name, "is not a parameter of this job type" ] }
      values = {}
      @specs.each_value do |spec|
        if !raw.key?(spec.name) || raw[spec.name].nil? || raw[spec.name] == ""
          errors[spec.name] = "is required" unless spec.options[:optional]
          next
        end
        value, error = check(spec, raw[spec.name])
        error ? errors[spec.name] = error : values[spec.name] = value
      end
      errors.merge!(cross_check.call(values).to_h) if cross_check && errors.empty?
      [ values, errors ]
    end

    KINDS = %i[tenant root name choice change_request identifier utc_time count container ask].freeze
    IDENTIFIER = /\A[a-z_][a-z0-9_]{0,62}\z/
    UTC_TIME = /\A\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2}\z/
    COUNT_MAX = (2**31) - 1
    CONTAINER = /\A[a-zA-Z0-9][a-zA-Z0-9_.-]{0,127}\z/ # as Docker names them

    private

    def check(spec, value)
      case spec.kind
      when :tenant # a current tenant's key (TENANT-RENAME): legacy/fleet, or fleet for a new tenant
        Tenants::Roots::KEY.match?(value.to_s) && Tenants::Roots.tenants.include?(value) ? [ value, nil ] : [ nil, "is not a tenant" ]
      when :root # a tenant's root that is written, or a system root: network (ADR 0016) or host (ADR 0021)
        Tenants::Roots.terraform.include?(value) ? [ value, nil ] : [ nil, "is not a Terraform root" ]
      when :name
        value.is_a?(String) && value.match?(NAME) ? [ value, nil ] : [ nil, "must be lowercase letters, digits and hyphens, starting with a letter" ]
      when :choice
        allowed = spec.options.fetch(:in)
        allowed = allowed.call if allowed.respond_to?(:call) # a list read when the run is started, such as the enabled image families
        allowed.include?(value) ? [ value, nil ] : [ nil, "must be one of #{allowed.join(', ')}" ]
      when :change_request then check_change_request(spec, value)
      when :identifier # a PostgreSQL name: a database (P5-RUNS)
        value.is_a?(String) && value.match?(IDENTIFIER) ? [ value, nil ] : [ nil, "must be lowercase letters, digits and _, starting with a letter or _" ]
      when :container # one container (SERVICE-TABS-DOCKER)
        value.is_a?(String) && value.match?(CONTAINER) ? [ value, nil ] : [ nil, "is not a container's name" ]
      when :ask # who waits for what the run reads (SealedHandover): a public key, never a secret
        value.is_a?(String) && value.match?(SealedHandover::ASK) ? [ value, nil ] : [ nil, "is not a request's" ]
      when :utc_time then check_utc_time(value)
      when :count # a positive whole number that fits PostgreSQL's integer: a session's pid (SERVICE-TABS-POSTGRES)
        (count = id_of(value)) && count.between?(1, COUNT_MAX) ? [ count, nil ] : [ nil, "must be a whole number from 1 to #{COUNT_MAX}" ]
      end
    end

    def id_of(value) = value.is_a?(Integer) ? value : (Integer(value, 10) if value.is_a?(String) && value.match?(/\A[1-9]\d{0,17}\z/))

    # A moment in the past, UTC, as YYYY-MM-DD HH:MM:SS: a point-in-time restore's target (P5-RUNS).
    def check_utc_time(value)
      time = value.is_a?(String) && value.match?(UTC_TIME) && Time.find_zone("UTC").strptime(value, "%Y-%m-%d %H:%M:%S")
      # strptime rolls 30 February over to March: only a time that prints back as given is one (review R160-5).
      return [ nil, "must be a UTC time as YYYY-MM-DD HH:MM:SS" ] unless time && time.strftime("%Y-%m-%d %H:%M:%S") == value && time.year >= 2000
      return [ nil, "must be in the past" ] unless time < Time.current

      [ value, nil ]
    rescue ArgumentError
      [ nil, "must be a UTC time as YYYY-MM-DD HH:MM:SS" ]
    end

    # A change request, by id, in one of the given states (P2-APPROVE-APPLY).
    def check_change_request(spec, value)
      change = (id = id_of(value)) && ChangeRequest.find_by(id:)
      return [ nil, "is not a change request" ] unless change

      states = spec.options.fetch(:state)
      return [ nil, "is #{change.state.humanize(capitalize: false)}, not #{states.map { _1.humanize(capitalize: false) }.join(' or ')}" ] unless states.include?(change.state)

      [ change.id, nil ]
    end
  end
end
