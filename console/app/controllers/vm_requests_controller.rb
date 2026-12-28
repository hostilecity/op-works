# Request instance in four steps (P2-REQUEST, FR-2.2; REQUEST-STEPS, mockups request-steps-*.html). Each step is a page,
# read with GET and saved with POST, which then redirects: a reload or the browser's Back never sends anything again, and
# it all works without JavaScript. What was typed is in the request's draft (InstanceDraft), its address holds only a
# random id, and a GET writes nothing. Nothing is requested before Review is sent (VmRequest#submit!).
#
# Every page posts the revision of the draft it was drawn from. If another tab has changed the draft since, and what the
# page holds differs, nothing is saved: the same page answers, with what was typed (409), and its next press saves that.
class VmRequestsController < ApplicationController
  include ShowsMadePassword

  before_action -> { response.headers["Cache-Control"] = "no-store" }
  # Sending a request that makes PostgreSQL's password saves a secret (MADE-PASSWORD), which asks for a code as Settings does.
  # Not one that is refused, or was sent already.
  require_second_factor ShowsMadePassword::PURPOSE, only: :update, if: :sends_password?, words: -> { "make a password for PostgreSQL" }, button: "Request instance",
                        back: -> { vm_request_step_path(params[:id], "review") }, carry: %i[revision seen deploy_key]

  # tenant: the link's that opened the form (a tenant's page, or a list filtered to one tenant).
  # On a new console it says what to set up first (FIRST-RUN).
  def new
    return if (@missing = helpers.first_run.missing(:instance))

    redirect_to vm_request_step_path(SecureRandom.uuid, "instance", tenant: params[:tenant].presence)
  end

  # The one page the form was, posted from a browser that had it open during the deploy that brought the steps: kept, and
  # shown on Review. It never requests anything. Or again: a request that failed, filled in as it was (MakeAgainHelper).
  def create
    asked = params[:again] ? InstanceDraft.asked_by(ChangeRequest.where(kind: "request", state: "failed").find(params[:again])) : given.merge("fixed" => params[:fixed].to_s)
    draft = InstanceDraft.from_one_page(asked, operator: current_operator)
    redirect_to vm_request_step_path(draft, "review")
  rescue InstanceDraft::TooLarge
    redirect_to new_vm_request_path, alert: TOO_LARGE
  end

  def show
    @draft = InstanceDraft.open(id: params[:id], operator: current_operator)
    @step = params[:step]
    return render(:sent) if @draft.change_request
    return redirect_to(vm_request_step_path(@draft, "instance")) unless @draft.reached?(@step)

    start if @draft.new_record?
    draw
  end

  def update
    @step = params[:step]
    saved = InstanceDraft.with_lock_on(id: params[:id], operator: current_operator) do |draft|
      @draft = draft
      save_step
    end
    case saved
    when :sent then redirect_to change_request_path(@draft.change_request)
    when :gone then redirect_to vm_request_step_path(@draft, "instance"), alert: "That request was left for over a week, so it's gone. Start again here."
    when :changed then draw(status: :conflict)
    else go_on
    end
  rescue InstanceDraft::TooLarge
    redirect_to vm_request_step_path(params[:id], @step), alert: TOO_LARGE
  end

  private

  TOO_LARGE = "That is more text than a request can hold. Nothing was saved.".freeze
  private_constant :TOO_LARGE

  # The tenant of a request nobody has saved yet: the link's, which is then fixed, else none, for the person to choose
  # (owner, 2026-12-23). One the link names that can't take one (a legacy tenant too) says why, and none is chosen.
  def start
    asked = params[:tenant].presence_in(Tenants::Roots.tenants)
    @refused = asked unless asked.nil? || VmRequest.tenant_choices.include?([ asked, nil ])
    @draft.form = { "tenant" => (asked unless @refused), "fixed" => (asked.present? && !@refused) }
  end

  def draw(status: :ok)
    @request = @draft.request
    @stale = status == :conflict
    if @step == "review" then @request.check(*InstanceDraft::STEPS)
    elsif @draft.tried?(@step) then @request.check(@step)
    end
    Array(flash[:request_refused]).each { @request.errors.add(:base, _1) }
    render :show, status:
  end

  # What the page was sent, kept: :sent, :gone, :changed (by another tab, so nothing is), or :kept.
  def save_step
    return :sent if @draft.change_request
    return :gone if @draft.new_record? && @step != "instance"
    return :kept if @step == "review"

    @draft.take(@step, given)
    press
    if @draft.persisted? && params[:revision].to_i != @draft.revision && @draft.form_changed?
      @draft.burn_row_ids!
      return :changed
    end

    @draft.keep!
    :kept
  end

  # The buttons that change the page itself, whose answer is the same page.
  def press
    @pressed = true
    if params[:free_tenant] then @draft.free_tenant
    elsif params[:add_volume] then @draft.add_row
    elsif params[:remove_volume] then @draft.remove_row(params[:remove_volume])
    elsif params[:attach_volume] then @draft.attach(@draft.request.attachable.select { _1.id.to_s == params[:attach_pick].to_s })
    elsif params[:attach_kept] then @draft.attach(@draft.request.kept_here)
    else @pressed = first_choice?
    end
  end

  # The operating system alone, from a page whose other fields waited for it and no script opened: they open now.
  def first_choice? = @step == "instance" && !given.key?("name") && @draft.request.family.present?

  def go_on
    return redirect_to(vm_request_step_path(@draft, @step)) if @pressed
    return go_to(params[:go]) if goes?(@draft)
    return send_request if @step == "review"

    @draft.drop_services && @draft.keep! if @step == "services" && given.dig("shown") != "1"
    return refuse(@step) unless @draft.request.check(@step)

    @draft.pass!(@step)
    redirect_to vm_request_step_path(@draft, InstanceDraft::STEPS[InstanceDraft::STEPS.index(@step) + 1])
  end

  # Whether a button that leaves for another step was pressed. Anything else on Review sends the request.
  def goes?(draft) = InstanceDraft::STEPS.include?(params[:go]) && draft.reached?(params[:go])

  # Back, or a step in the indicator: no check, but on the way to Review a step with a problem is opened first.
  def go_to(step)
    problem = @draft.request.first_problem(InstanceDraft::STEPS - [ "review" ]) if step == "review" && @step != "review"
    problem ? refuse(problem) : redirect_to(vm_request_step_path(@draft, step))
  end

  def refuse(step)
    @draft.try!(step)
    redirect_to vm_request_step_path(@draft, step)
  end

  def sends_password?
    return false unless params[:step] == "review"

    draft = InstanceDraft.open(id: params[:id], operator: current_operator)
    return false if goes?(draft)

    request = draft.request
    !draft.change_request && request.makes_password? && request.valid? && request.review.fingerprint == params[:seen].to_s
  end

  def send_request
    request = @draft.request
    change = request.submit!(actor: current_operator, draft: @draft, seen: params[:seen].to_s, deploy_key_seen: params[:deploy_key].to_s,
                             code_passed: password_code_passed?)
    if change && request.made_password then show_made_password(change, request.made_password)
    elsif change
      redirect_to change_request_path(change), notice: "Creating #{request.name}. It needs your approval once it is ready.#{' Its services are installed once it is created.' if request.services.any?}"
    else
      # What Review finds by itself it says again; what only the lock found is carried there.
      redirect_to vm_request_step_path(@draft, "review"), flash: { request_refused: request.errors[:base].presence }.compact
    end
  rescue VmRequest::Changed
    redirect_to vm_request_step_path(@draft, "review"), flash: { request_changed: true }
  end

  # The form's fields as posted, plain: InstanceDraft takes only the keys it knows.
  def given
    form = params[:vm_request]
    form.is_a?(ActionController::Parameters) ? form.to_unsafe_h : {}
  end
end
