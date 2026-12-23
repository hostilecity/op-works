# Cloudflare Access's changes (CLOUDFLARE-ACCESS-SERVICE, FR-6.9, ADR 0025; mockups services-v3-cf-access*.html): Install
# from the Services tab, and from the Access Control tab Protect a hostname, Edit policy, Add and Remove a bypass path,
# Remove protection and Remove, each opening a change of the instance's generated file (AccessControlRequest); and the
# allow lists (AccessListRequest). Removing protection, and a list's last address, ask for the name typed and a new
# code before the change opens; the change's approval is like any other. A refused form shows
# its dialog again, saying why.
class AccessControlController < ApplicationController
  include ConfirmsName

  before_action :load_instance
  before_action -> { response.headers["Cache-Control"] = "no-store" }
  before_action :confirm_hostname, only: :unprotect
  before_action :confirm_list_name, only: :empty_list
  require_second_factor "remove_access_protection", only: :unprotect, words: -> { "remove protection from #{host}" }, button: "Remove protection",
                        back: -> { instance_path(@instance, tab: AccessControl::SERVICE, hostname: host) }, carry: [ ConfirmsName::PARAM, access_control: %i[hostname] ]
  require_second_factor "remove_access_protection", only: :empty_list, words: -> { "remove the last address from #{list_name}" }, button: "Remove",
                        back: -> { instance_path(@instance, tab: AccessControl::SERVICE, dialog: "list", list: list_name) }, carry: [ ConfirmsName::PARAM, access_list: %i[name] ]

  # Its refusals show the instance's page again: its partials are the instances' (instances/show).
  def self.local_prefixes = [ controller_path, "instances" ]
  private_class_method :local_prefixes

  def install
    form = fields(:list_name, :email)
    submit(AccessControlRequest.new(instance: @instance, operation: "install", **form), tab: "services", install: AccessControl::SERVICE)
  end

  def protect = submit(request_for("protect", :hostname, :allow, :session), dialog: "protect")

  def policy = submit(request_for("edit", :hostname, :allow, :session), dialog: "policy", hostname: host)

  def add_bypass = submit(request_for("add_bypass", :hostname, :path), dialog: "bypass", hostname: host)

  def remove_bypass = submit(request_for("remove_bypass", :hostname, :path), dialog: "unbypass", hostname: host, path: fields(:path)[:path])

  def unprotect = submit(request_for("unprotect", :hostname), dialog: "unprotect", hostname: host)

  # Remove, once no hostname is protected: the instance's name typed, then a change deleting its file.
  def remove
    unless name_confirmed?(@instance.name)
      reopen(dialog: "remove")
      return refuse_unconfirmed_name(@instance.name, template: "instances/show")
    end
    submit(AccessControlRequest.new(instance: @instance, operation: "remove"), dialog: "remove")
  end

  # The list dialog's buttons. Add and Remove change the addresses shown, saving nothing; removing the last one opens its
  # own confirm. New saves a new list; Plan change saves a list, at once when no hostname uses it, else by a change.
  def list
    form = list_fields
    emails = Array(form[:emails]).map { AccessAllowList.normalize(_1) }.reject(&:empty?).uniq
    # Remove names its address in access_list[remove_email], never in op: the log filter hides email fields (FR-S.4).
    if form[:remove_email].present?
      left = emails - [ AccessAllowList.normalize(form[:remove_email]) ]
      return redirect_to(instance_path(@instance, tab: AccessControl::SERVICE, dialog: "last", list: form[:name])) if left.empty?

      return list_dialog(form[:name], left)
    end
    case params[:op].to_s
    when "add" then add_address(form, emails)
    when "new" then save_list(AccessListRequest.new(operation: "new", name: form[:name], addresses: [ form[:new_email] ]), dialog: "new_list")
    else save_list(AccessListRequest.new(operation: "save", name: form[:name], addresses: emails), dialog: "list", list: form[:name], emails:)
    end
  end

  # The last address of a list in use: protection removed from the hostnames that use it, in one change.
  def empty_list = save_list(AccessListRequest.new(operation: "empty", name: list_name), dialog: "last", list: list_name)

  private

  def load_instance
    @instance = Instance.current.find(params[:id])
    @planning_run = Run.where(job_type: "plan", state: %w[queued running], root: @instance.tenant).order(:id).last
    @planning = @planning_run.present?
  end

  def fields(*names)
    form = params[:access_control].is_a?(ActionController::Parameters) ? params[:access_control] : ActionController::Parameters.new
    form.permit(*names).to_h.symbolize_keys
  end

  def list_fields
    form = params[:access_list].is_a?(ActionController::Parameters) ? params[:access_list] : ActionController::Parameters.new
    form.permit(:name, :new_email, :remove_email, emails: []).to_h.symbolize_keys
  end

  def request_for(operation, *names) = AccessControlRequest.new(instance: @instance, operation:, **fields(*names))

  def host = fields(:hostname)[:hostname]

  def list_name = list_fields[:name].to_s

  def submit(form, tab: AccessControl::SERVICE, **dialog)
    change = form.submit!(actor: Current.operator)
    return refused(form, tab:, **dialog) unless change

    redirect_to change_request_path(change), notice: "#{form.title}. It needs your approval once it is ready."
  end

  def save_list(form, **dialog)
    result = form.submit!(actor: Current.operator)
    return refused(form, **dialog) unless result
    return redirect_to(instance_path(@instance, tab: AccessControl::SERVICE), notice: "Allow list #{form.name} is saved.") if result == :saved

    redirect_to change_request_path(result), notice: "#{form.title}. It needs your approval once it is ready."
  end

  def add_address(form, emails)
    address = AccessAllowList.normalize(form[:new_email])
    @list_error = "#{address.presence || 'That'} isn't an email address." unless AccessAllowList.valid_address?(address)
    list_dialog(form[:name], @list_error ? emails : (emails + [ address ]).uniq)
  end

  def list_dialog(name, emails)
    @list_emails = emails
    reopen(dialog: "list", list: name)
    render "instances/show"
  end

  def refused(form, tab: AccessControl::SERVICE, emails: nil, **dialog)
    @access_form = form
    @list_emails = emails
    reopen(tab:, **dialog)
    render "instances/show", status: :unprocessable_content
  end

  def reopen(tab: AccessControl::SERVICE, **dialog)
    params[:tab] = tab
    dialog.each { |key, value| params[key] = value }
  end

  def confirm_hostname
    return if name_confirmed?(host.to_s)

    reopen(dialog: "unprotect", hostname: host)
    refuse_unconfirmed_name(host.presence || "the hostname", template: "instances/show")
  end

  def confirm_list_name
    return if name_confirmed?(list_name)

    reopen(dialog: "last", list: list_name)
    refuse_unconfirmed_name(list_name.presence || "the list's name", template: "instances/show")
  end
end
