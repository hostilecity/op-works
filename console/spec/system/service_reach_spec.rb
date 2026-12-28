require "rails_helper"

# What a service must reach, as its form is filled in (SERVICE-REACH; reach_controller.js): the rows follow the choices, and Sync now
# brings that part again without what was typed beside it going.
RSpec.describe "What a service must reach", type: :system do
  let(:operator) { Operator.find_by!(email: "operator@example.com") }

  def instance!(name, tenant, services) = Instance.create!(tenant:, name:, address: "module.#{name}", in_git: true, in_state: true, network: "tenant", power_state: "on", dns_name: "#{name}.example.net", family: "debian13", observed_at: Time.current)
                                                  .tap { InstanceService.create!(tenant:, name:, state: "generated", services:, commit_sha: "a" * 40, synced_at: Time.current) }

  def aliases!(*names) = names.each { OpnsenseAlias.create!(name: _1, alias_type: "host", seen_at: Time.current) }

  def rows = page.all("#reach li b").map(&:text)

  before do
    StoredCatalog.record!(catalog: ServiceCatalog.new(Rails.root.join("..")), commit_sha: "a" * 40)
    new_tenant!("payments", posture: "protected", root_written: true, interface_identifier: "opt8")
    aliases!("Debian", "Docker_apt", "Docker_Hub", "CloudFront")
    sign_in_in_browser
    vm_access!
    Integration.transaction do
      Integration.for("opnsense").change!(settings: { url: "https://opnsense.lan" }, secret: { "key" => "k" * 20, "secret" => "s" * 40 }, actor: operator)
      Integration.for("backup_bucket").change!(settings: { bucket: "backups-example" }, secret: BackupBundle.credential, actor: operator)
    end
  end

  it "follows the backups chosen in the dialog, says what a row left out means, and keeps what was typed through a sync" do
    visit instance_path(instance!("queue-1", "payments", { "docker" => {} }), tab: "services", install: "postgres")
    expect(rows).to eq([ "Debian", "Docker Hub", "Docker Hub's downloads", "Google storage" ])
    fill_in "Application user (required)", with: "pay"
    choose "None", allow_label_click: true
    expect(rows).to eq([ "Debian", "Docker Hub", "Docker Hub's downloads" ])
    choose "pgBackRest", allow_label_click: true
    expect(rows.last).to eq("Google storage")
    expect(page).to have_no_text("Without it the install fails.")
    uncheck "Docker Hub's downloads"
    expect(page).to have_text("Without it the install fails.", count: 1)
    expect(accessibility_problems).to eq([])

    click_on "Sync now"
    expect(page).to have_button("Syncing…", disabled: true)
    expect(page).to have_css("#reach_frame turbo-cable-stream-source[connected]", visible: :all)
    aliases!("Google_APIS")
    Run.find_by!(job_type: "alias_sync").finish!("succeeded", from: "queued")
    expect(page).to have_css("#reach li", text: "Google_APIS 443")
    expect(page).to have_no_button("Syncing…", disabled: :all)
    expect(find_field("Application user (required)").value).to eq("pay")
    expect(page).to have_unchecked_field("Docker Hub's downloads").and have_checked_field("Google storage")
  end

  it "has one list for what is ticked in a request, and the reason in Continue's place only when it matters" do
    ServiceSecret.put!(name: "PAY_DB_PASSWORD", value: "x" * 20, actor: operator)
    InstanceType.create!(name: "Small", vcpus: 1, memory_gb: 2, disk_gb: 40)
    draft = InstanceDraft.new(id: SecureRandom.uuid, operator:, reached: 2)
    draft.form = { "family" => "debian13", "tenant" => "payments", "name" => "web-1", "size" => InstanceType.sole.id.to_s }
    draft.save!
    visit vm_request_step_path(draft, "services")
    expect(page).to have_no_css("#reach_part")
    check "Docker", allow_label_click: true
    expect(rows).to eq([ "Debian", "Docker's packages", "Docker Hub", "Docker Hub's downloads" ])
    expect(page).to have_unchecked_field("Docker Hub").and have_text("For images you run later")
    check "PostgreSQL", allow_label_click: true
    expect(page).to have_checked_field("Docker Hub").and have_text("To find PostgreSQL's image")
    expect(rows).to include("Google storage")
    select "None", from: "Backups"
    expect(rows).not_to include("Google storage")
    expect(accessibility_problems).to eq([])

    ChangeRequest.new(root: "network", kind: "access", title: "Change tenant payments's rules", state: "waiting_for_approval", target_path: Generated::TenantAccessFile.path_for("payments"),
                      files: [ { "tenant_access" => { "tenant" => "payments", "state" => { "tenant" => "payments", "vms" => {}, "rules" => [], "egress" => [] } } } ], **ChangeRequest.requested_by(operator)).save!(validate: false)
    visit vm_request_step_path(draft, "services")
    expect(page).to have_button("Continue").and have_no_css("#reach_busy")
    check "Docker", allow_label_click: true
    expect(page).to have_css("#reach_busy", text: "Another change to payments's rules isn't done yet.").and have_no_css("#continue")
    uncheck "Docker", allow_label_click: true
    expect(page).to have_css("#continue").and have_no_css("#reach_busy")
  end
end
