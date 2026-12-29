require "rails_helper"

# What is left of a tenant once it is deleted: every page that names it still opens. A new tenant's row goes; a legacy one's
# stays, marked deleted. Its changes, runs and audit entries stay with the name they recorded.
RSpec.describe "After a tenant is deleted", :signed_in, type: :request do
  let!(:other) { new_tenant!("media", posture: "protected", root_written: true) }

  before do
    infrastructure_app!("example/infra", actor: operator)
    # Only what a page reads of a change's files is here: what each kind's files must be is ChangeRequest's specs'.
    %i[files_match_kind files_are_generated_files].each { |check| allow_any_instance_of(ChangeRequest).to receive(check) }
  end

  def page = Nokogiri::HTML(response.body)

  def folder(key) = Tenants::Roots.path(key)

  def write(name = "web-1", **more)
    { "name" => name, "network" => "tenant", "num_cpus" => 2, "memory_mb" => 4096, "disk_gb" => 40, "guest_id" => "debian12_64Guest", "dns_zone" => "example.net", "disk_label" => "disk0", "disk_uuid" => true, **more }
  end

  def rules(key) = { "tenant" => key, "vms" => {}, "rules" => [], "egress" => [] }

  # A change of each kind that is about the tenant: its columns, its files, and the path of each file.
  def kinds(key)
    disk = { "name" => "data", "size_gb" => 40, "unit" => 1, "path" => "volumes/web-1/data.vmdk" }
    volume = { volume_path: disk["path"] }
    file, services, volumes = "#{folder(key)}/instance_web-1.tf", "#{folder(key)}/instance_web-1.services.yml", "#{folder(key)}/volumes_old-1.tf"
    access = "tf-config/projects/network/access_tenant_#{key}.tf"
    control = { "tenant" => key, "name" => "web-1", "hostnames" => [ { "hostname" => "web.example.net", "allow" => "team", "session" => "24h", "bypass" => [] } ] }
    tunnel = { "name" => "web-1", "tunnel_name" => "edge", "account_id" => "a" * 32, "dns_zone" => "example.net", "routes" => [ "web.example.net" ] }
    left = { "volumes" => { "name" => "old-1", "volumes" => [ disk.except("unit") ] } }
    listed = { "services" => { "name" => "web-1", "services" => { "docker" => {} } } }
    {
      "request" => [ {}, [ { "write" => write(**{ "volumes" => [ disk ] }) }, listed, left ], [ file, services, volumes ] ],
      "resize" => [ {}, [ { "write" => write } ], [ file ] ],
      "retire" => [ {}, [ { "delete" => file }, { "volumes" => { "name" => "old-1", "volumes" => [] } } ], [ file, volumes ] ],
      "services" => [ {}, [ listed, { "tunnel" => tunnel } ], [ services, "#{folder(key)}/instance_web-1.tunnel.tf" ] ],
      "access_control" => [ {}, [ { "access_control" => control } ], [ "#{folder(key)}/access_control_web-1.tf" ] ],
      "access_list" => [ { target_path: "access_list/office" }, [ { "access_list" => { "name" => "office", "addresses" => [ "jane@example.com" ], "roots" => [ key ] } } ], [] ],
      "put_back" => [ { target_path: "put_back/#{key}" }, [ { "put_back" => { "name" => "web-1" } } ], [] ],
      "volume_add" => [ {}, [ { "write" => write(**{ "volumes" => [ disk ] }) } ], [ file ] ],
      "volume_attach" => [ {}, [ { "write" => write(**{ "volumes" => [ disk ] }) }, left ], [ file, volumes ] ],
      "volume_grow" => [ volume, [ left ], [ volumes ] ],
      "volume_delete" => [ volume, [ { "write" => write } ], [ file ] ],
      "volume_detach" => [ volume, [ { "write" => write }, left ], [ file, volumes ] ],
      "rebuild" => [ {}, [ { "write" => write } ], [ file ] ],
      "rename" => [ { renamed_from: "app-1", rename_facts: {} }, [ { "write" => write, "moved_from" => "app-1" }, { "delete" => "#{folder(key)}/instance_app-1.tf" } ], [ file, "#{folder(key)}/instance_app-1.tf" ] ],
      "move" => [ { root: "media", source_root: key }, [ { "write" => write }, { "import" => { "name" => "web-1", "record_id" => "#{'a' * 32}/#{'b' * 32}" } }, { "removed" => { "name" => "web-1" } } ],
                  [ "tf-config/tenants/media/instance_web-1.tf", "tf-config/tenants/media/import_web-1.tf", "#{folder(key)}/removed_web-1.tf" ] ],
      "rail_move" => [ { rail_move: { "from" => "protected", "to" => "public", "address" => "10.27.192.2", "closes" => [], "keeps" => [], "opens" => [] } },
                       [ { "write" => write(**{ "network" => "tenant", "rail" => "public" }) }, { "tenant_access" => { "tenant" => key, "state" => rules(key) } } ], [ file, access ] ],
      "tidy" => [ { root: "media", source_root: key }, [ { "delete" => "#{folder(key)}/removed_web-1.tf" } ], [ "#{folder(key)}/removed_web-1.tf" ] ],
      "revert" => [ { source_root: "media" }, [ { "write" => write } ], [ file ] ],
      "access" => [ { root: "network" }, [ { "tenant_access" => { "tenant" => key, "state" => rules(key) } } ], [ access ] ],
      "access_migrate" => [ { root: "network" }, [ { "tenant_access" => { "tenant" => key, "state" => rules(key) } }, { "delete" => "tf-config/projects/network/access_web-1.tf" } ], [ access, "tf-config/projects/network/access_web-1.tf" ] ],
      "tenant" => [ { root: "network" }, [ { "tenants" => { "tenant" => key, "step" => "create", "entries" => [] } }, { "tenant_root" => { "tenant" => key, "file" => "backend.tf", "bucket" => "homelab-state" } } ],
                    [ "tf-config/generated/tenants.tfvars", "#{folder(key)}/backend.tf" ] ],
      "deploy_key" => [ {}, [ { "deploy_key" => { "tenant" => key, "public_key" => public_key } } ], [ "tf-config/generated/ssh_keys/#{key}.tfvars" ] ],
      "tenant_root" => [ {}, [ { "tenant_root" => { "tenant" => key, "step" => "delete" } } ], [ folder(key) ] ]
    }
  end

  # An instance's own access file, from before its tenant had one.
  OLD_ACCESS = { "access" => { "name" => "web-1", "state" => { "network" => "public", "host" => "web-1.example.net", "exposures" => {}, "grants" => [], "egress" => [] } } }.freeze

  # A tenant is deleted once nothing of it is open.
  ENDED = %w[applied rejected failed superseded].freeze

  def change!(kind, key, columns, files, state)
    ChangeRequest.new(kind:, root: key, title: "#{kind.humanize} of web-1", files:, state:, **ChangeRequest.requested_by(operator), **columns).tap do |change|
      change.target_path ||= kinds(key).fetch(kind).last.first
      change.assign_attributes(merge_sha: "c" * 40, merged_at: 1.hour.ago) if state == "applied"
      change.save!(validate: false)
      run = Run.create!(job_type: ChangeRequest::APPLY_JOB[kind], root: change.root, state: "succeeded", parameters: { "root" => change.root, "change_request" => change.id }, started_at: 1.hour.ago, finished_at: 1.minute.ago, **Run.starter_columns(operator))
      change.update_columns(apply_run_id: run.id, plan_run_id: run.id)
      Audit.record(actor: operator, action: Audit::Actions::CHANGE_PROPOSED, target: change, changes: { "root" => change.root })
    end
  end

  # Those about the tenant's own kind: a legacy one has no network of its own, and only its root is deleted by a change.
  def kinds_of(tenant) = kinds(tenant.key).reject { |kind, _| tenant.legacy? ? kind.in?(%w[access access_migrate tenant access_control rail_move deploy_key]) : kind == "tenant_root" }

  def delete!(tenant) = tenant.legacy? ? tenant.update!(deleted_at: Time.current) : tenant.destroy!

  def opens(path)
    get path
    response.status == 200 ? nil : "#{path}: #{response.status}"
  rescue StandardError => e
    "#{path}: #{e.message.lines.first.strip} (#{e.backtrace.grep(%r{console/app/}).first(3).map { _1[%r{app/.*}] }.join(' < ')})"
  end

  { "a new tenant" => "shop", "a legacy tenant" => "legacy/quarry" }.each do |what, key|
    describe what do
      let!(:tenant) do
        next new_tenant!("shop", posture: "public", root_written: true) if key == "shop"

        Tenant.find_or_create_by!(key:) { _1.assign_attributes(name: "quarry", legacy: true, root: "tf-config/projects/quarry", state_prefix: "projects/quarry", root_written: true) }
      end

      it "opens each kind of change in each state it is left in, and its run" do
        applicable = kinds_of(tenant)
        expect(applicable.keys | %w[tenant_root ssh_key]).to match_array(ChangeRequest::KINDS) unless tenant.legacy?
        made = applicable.flat_map { |kind, (columns, files, paths)| ENDED.map { |state| [ change!(kind, key, columns, files, state), paths ] } }
        delete!(tenant)
        failures = made.flat_map do |change, paths|
          found = [ opens(change_request_path(change)), opens(run_path(change.apply_run)) ].compact
          get change_request_path(change) if found.empty?
          found << "#{change.kind}: #{page.css('#technical_details .fl .font-mono').map(&:text)}" if found.empty? && page.css("[aria-labelledby=files_heading] li > span:first-child").map { _1.text.strip.delete_suffix("/") } != paths
          found.map { "#{change.kind} #{change.state} #{_1}" }
        end
        expect(failures.uniq).to eq([])
      end

      it "opens every list and page that names it, with no link to a page that is gone" do
        web = Instance.create!(tenant: key, name: "web-1", address: "module.web-1", in_git: true, in_state: true, power_state: "on", num_cpus: 2, memory_mb: 4096, disk_gb: 40, observed_at: Time.current)
        gone = Instance.create!(tenant: key, name: "old-1", address: "module.old-1", in_git: true, in_state: true, observed_at: Time.current)
        changes = kinds_of(tenant).map { |kind, (columns, files, _)| change!(kind, key, columns, files, "applied") }
        runs = [ Run.create!(job_type: "plan", root: key, state: "failed", failure_reason: "error", parameters: { "root" => key }, started_at: 1.hour.ago, finished_at: Time.current, **Run.starter_columns(operator)) ]
        runs += %w[service_install postgres_read size_check reboot].map { |type| Run.create!(job_type: type, root: key, state: "succeeded", parameters: { "tenant" => key, "instance" => "web-1" }, started_at: 1.hour.ago, finished_at: Time.current, **Run.starter_columns(operator)) }
        [ tenant, web, gone, *runs ].each { Audit.record(actor: operator, action: Audit::Actions::CHANGE_PROPOSED, target: _1, changes: { "root" => key }) }
        web.update_columns(tenant: "media") # moved out
        gone.update!(removed_at: Time.current)
        SizeSample.create!(tenant: key, name: "old-1", kind: "filesystem", subject: "/", bytes: 39.gigabytes, capacity: 40.gigabytes, taken_at: Time.current)
        delete!(tenant)
        expect { Alerts::CheckJob.perform_now }.not_to raise_error # its emails name tenants too
        pages = [ root_path, activity_path, activity_path(tenant: key), activity_path(tenant: "media", instance: "media/web-1"), activity_path(instance: "#{key}/web-1"), other_activity_path, other_activity_path(tenant: key), audit_log_path,
                  audit_log_path(target: "web"), instances_path, instances_path(tenant: key), disks_path, disks_path(tenant: key), tenants_path, tenants_path(deleted: 1), images_path, service_secrets_path, sizes_path, new_vm_request_path(tenant: key),
                  instance_path(gone), *%w[overview services disks settings].map { instance_path(web, tab: _1) }, other_activity_path(show: RunList::EVERY, instance: "media/web-1"), tenant_path("media"), tenant_path("media", tab: "activity"), tenant_path("media", tab: "access"),
                  *changes.map { change_request_path(_1) }, *runs.map { run_path(_1) } ]
        failures, links = [], {}
        pages.each do |path|
          get path
          follow_redirect! while response.redirect?
          failures << "#{path}: #{response.status}" unless response.status == 200 || path == instance_path(gone)
          page.css("a[href^='/']").each { (links[_1["href"].sub(/#.*/, "")] ||= []) << "#{path} (#{_1.text.squish})" }
        rescue StandardError => e
          failures << "#{path}: #{e.message.lines.first.strip} (#{e.backtrace.grep(%r{console/app/}).first(3).map { |line| line[%r{app/.*}] }.join(' < ')})"
        end
        links.select { |href, _| href.include?("/tenants/") || href.include?("/instances/") || href.include?("tenant=") }.each do |href, from|
          get href
          follow_redirect! while response.redirect?
          failures << "#{href}: #{response.status}, linked from #{from.first}" unless response.status == 200
        rescue StandardError => e
          failures << "#{href}: #{e.message.lines.first.strip}, linked from #{from.first}"
        end
        expect(failures).to eq([])
      end
    end
  end

  it "says each file's path as the files themselves do, while the tenant is there" do
    new_tenant!("shop", posture: "public", root_written: true)
    StoredCatalog.record!(catalog: ServiceCatalog.new(Rails.root.join("..")), commit_sha: "a" * 40)
    kinds("shop").except("tenant_root").each do |kind, (columns, files, paths)|
      change = change!(kind, "shop", columns, files, "applied")
      expect([ change.recorded_paths, change.paths ]).to eq([ paths, paths ]), kind
    end
  end

  it "says the path of an instance's old access file" do
    change = change!("access", "shop", { root: "network" }, [ OLD_ACCESS ], "applied")
    expect(change.recorded_paths).to eq([ "tf-config/projects/network/access_web-1.tf" ])
    expect(opens(change_request_path(change))).to be_nil
  end

  it "asks for another tenant in a request begun before, with no link to the one that is gone", :request_steps do
    shop = new_tenant!("shop", posture: "public", root_written: true)
    open_step("instance", tenant: "shop")
    press("instance", { family: "debian13", tenant: "shop", fixed: "1", name: "web-1", size: "custom", vcpus: "2", memory_gb: "4", disk_gb: "40" })
    shop.destroy!
    press("instance", { family: "debian13", tenant: "shop", fixed: "1", name: "web-1", size: "custom", vcpus: "2", memory_gb: "4", disk_gb: "40" })
    follow
    expect(page.at_css("#vm_request_tenant_error").text.squish).to eq("Tenant shop was deleted. Choose another tenant")
    expect(page.at_css("#vm_request_tenant option").text).to eq("Choose a tenant")
    expect(page.css("main a[href*='/tenants/shop']")).to be_empty
  end
end
