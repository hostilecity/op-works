# Put it back (APPLY-MAIN, FR-1.2, FR-S.2; mockups put-back*.html): from an instance or a tenant that differs from main, one
# change with no file and no pull request. Its plan is of main as it is, for the whole tenant; it lists every difference and
# waits for the usual approval, and its apply applies that plan. What that plan may never do is
# Runs::ChangeRequestWork#refuse_put_back_plan!'s.
#
# A change that is merged and wasn't applied is finished on its own page, never by this (owner, 2026-12-26).
class PutBackRequest
  include ActiveModel::Model

  # Why the button isn't there: the words, and the change they are about, if any.
  Stop = Data.define(:message, :change)

  validate { stop&.then { errors.add(:base, _1.message) } }

  # tenant: a current Tenant. instance: the one it is asked for on, or nil for the tenant's own page. unseen: main has something
  # for it that no page shows as a difference, such as a record's time to live (bin/rails tenants:apply_main).
  def initialize(tenant:, instance: nil, unseen: false)
    @tenant = tenant
    @instance = instance
    @unseen = unseen
    super()
  end

  # The changes of a root that main has and that weren't applied, whatever is left of each: oldest first. A services change
  # counts only when Terraform has a part in it.
  def self.unapplied(root)
    ChangeRequest.pending.where.not(merge_sha: nil).order(:id).select { |change| change.roots.include?(root) && (change.kind != "services" || change.tunnel?) }
  end

  def self.unapplied_words(root)
    unapplied(root).first&.then { "Change ##{_1.id} (#{ChangeTitle.new(_1).now}) is merged and isn't applied: finish it first." }
  end

  # Whether anything here can be put back: what the button is for.
  def offered? = @unseen || differences.any?

  def stop
    return @stop if defined?(@stop)

    @stop = stopped
  end

  def submit!(actor:)
    RequestLock.hold(self) do
      ChangeRequest.propose!(root: @tenant.key, kind: "put_back", title: "Put #{@instance&.name || @tenant.name} back as it should be", files: [ { "put_back" => { "name" => @instance&.name } } ], actor:)
    end
  end

  def conflict_message = "#{@tenant.label} is being put back already: open it from Activity."

  private

  def differences = (@differences ||= TenantDifferences.new(@tenant))

  def stopped
    if (open = ChangeRequest.where(state: ChangeRequest::OPEN).find_by(target_path: "put_back/#{@tenant.key}"))
      return Stop.new(message: "#{open.waiting_for_approval? ? 'Putting it back waits for your approval' : 'It is being put back'}.", change: open)
    end
    return Stop.new(message: self.class.unapplied_words(@tenant.key), change: self.class.unapplied(@tenant.key).first) if self.class.unapplied(@tenant.key).any?

    hold = RootHold.on([ @tenant.key ]) and return Stop.new(message: "#{hold.refusal}.", change: hold.change_request)
    asleep = differences.asleep
    return Stop.new(message: "#{TenantDifferences.asleep_words(asleep)}.", change: nil) if asleep.any?

    Stop.new(message: "Nothing differs in #{@tenant.label} now.", change: nil) unless offered?
  end

  def reset_checks
    @differences = nil
    remove_instance_variable(:@stop) if defined?(@stop)
  end
end
