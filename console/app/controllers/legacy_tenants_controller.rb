# A legacy tenant's Delete card (LEGACY-TENANT-DELETE, FR-6.7, ADR 0023 point 3; mockup tenant-legacy.html): Delete, once
# the tenant's name is typed (ConfirmsName), opens the one change that deletes its whole root folder
# (LegacyTenantDeletion); Check again starts a plan of its root, which reads its state for the card. A new tenant's
# actions are TenantNetworksController's.
class LegacyTenantsController < ApplicationController
  include ConfirmsName
  include ShowsTenantPage

  before_action -> { response.headers["Cache-Control"] = "no-store" }
  before_action :load_tenant

  def destroy
    deletion = LegacyTenantDeletion.new(tenant: @tenant)
    unless name_confirmed?(@tenant.name)
      show_refused(deletion:, why: "it wasn't confirmed")
      return refuse_unconfirmed_name(@tenant.name, template: "tenants/show")
    end

    change = deletion.submit!(actor: Current.operator)
    unless change
      show_refused(deletion:, why: "it was refused")
      return render("tenants/show", status: :unprocessable_content)
    end

    redirect_to change_request_path(change), notice: "Deleting #{@tenant.label}. The worker reads its state and plans its root, then opens the pull request that deletes its folder."
  end

  def check
    run = LegacyTenantDeletion.new(tenant: @tenant).check!(actor: Current.operator)
    notice = run ? "Checking #{@tenant.label}: plan ##{run.id} reads its root and its state." : "A plan of #{@tenant.label} is already queued or running: its card updates when it ends."
    redirect_to legacy_tenant_path(@tenant.name, anchor: "delete"), notice:
  end

  private

  # The current legacy tenant the path names (the route checks the name's shape).
  def load_tenant
    name = params[:name].to_s
    @tenant = Tenant.current.find_by(key: Tenants::Roots.key_for(name, legacy: true))
    redirect_to(tenants_path, alert: "There is no current legacy tenant #{name}: it was deleted, or never was one.") unless @tenant
  end

  # The page again, its card with the reason, and a note at the top linking to it, since the card is at the foot.
  def show_refused(deletion:, why:)
    load_tenant_page(@tenant, deletion:)
    flash.now[:alert] = helpers.safe_join([ "Nothing was done, as #{why}: ", helpers.link_to("see the tenant's card", "#delete", class: "underline"), "." ])
  end
end
