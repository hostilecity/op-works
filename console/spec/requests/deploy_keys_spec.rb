require "rails_helper"

# An instance's own deploy key on Request instance's Review and in the instance's Settings (DEPLOY-KEY-INSTANCE; mockups deploy-key-*.html), as a
# browser without script sees it; spec/system/deploy_key_spec.rb has the pair's making.
RSpec.describe "An instance's deploy key", :request_steps, :signed_in, type: :request do
  let!(:small) { InstanceType.create!(name: "S", vcpus: 1, memory_gb: 2, disk_gb: 40) }
  let(:defaults) { { family: "debian13", tenant: "shop", name: "web-1", size: small.id.to_s } }

  before do
    new_tenant!("shop", interface_identifier: "opt9", root_written: true)
    travel_to Time.utc(2026, 12, 28, 15, 30)
    allow(Rails.configuration.x.console).to receive(:[]).and_call_original
    allow(Rails.configuration.x.console).to receive(:[]).with(:default_image).and_return({ label: "debian13", ovf_path: "/rails/storage/images/debian13.ova" })
    HostCapacity.create!(vcpus: 16, memory_gb: 32, disk_gb: 500, set_by_label: "owner@example.com")
    cloudflare_checked!("example.net")
    vm_access!(:second)
  end

  def said = follow_redirect!.then { page.at_css("body").text.squish }

  describe "on Review" do
    def keys = page.at_css("#review_ssh_keys").text.squish

    def paste(key, **) = post(request_deploy_key_path(request_id), params: { public_key: key, ** })

    def sent = press("review", button: { seen: page.at_css("input[name=seen]")["value"], deploy_key: page.at_css("#deploy_key_seen")["value"] })

    it "is asked for before the request can be sent, beside whose keys it gets" do
      SshKey.create!(kind: "personal", name: "laptop", public_key:, fingerprint: console_key)
      ask(review: true, deploy_key: nil)
      expect(keys).to include("laptop#{console_key.first(15)}…", "Console#{console_key(:second).first(15)}…", "Deploy key None yet", "Not needed", "Paste a public key instead", "Whoever has it can do anything on web-1. The console never sees it.")
      expect(page.at_css("#continue")["disabled"]).not_to be_nil
      expect(page.at_css(".rs-foot .say").text.squish).to start_with("Download the deploy key first")
      send_request
      expect([ ChangeRequest.count, response.request.path.split("/").last ]).to eq([ 0, "review" ])
    end

    it "isn't needed by one that nothing is deployed to, which the next request doesn't take over" do
      ask(review: true, deploy_key: nil)
      post request_deploy_key_not_needed_path(request_id)
      follow
      expect(keys).to include("Deploy key Not needed", "Paste a public key instead").and(satisfy { _1.exclude?("Whoever has it") })
      expect([ page.at_css("#continue")["disabled"], page.at_css("[form=deploy_key_not_needed]") ]).to eq([ nil, nil ])
      send_request
      expect(ChangeRequest.sole.files.map(&:keys)).to eq([ [ "write" ] ])
      another_request!
      ask(review: true, deploy_key: nil, name: "web-2")
      expect(keys).to include("Deploy key None yet")
    end

    it "isn't asked for where only a tunnel or a runner is requested" do
      ask(review: true, deploy_key: nil)
      draft.update_columns(form: draft.form.merge("services" => { "selected" => %w[docker cloudflare_tunnel] }))
      allow_any_instance_of(VmRequest).to receive(:services).and_return("docker" => {}, "cloudflare_tunnel" => {})
      open_step("review")
      expect(keys).not_to include("Deploy key")
      expect(page.at_css("#continue")["disabled"]).to be_nil
      paste(public_key) # one that was made before the services were chosen goes along, so it is shown
      open_step("review")
      expect(keys).to include("Deploy key")
    end

    it "goes in the request's change, under its name, and a page that showed another or none is shown again" do
      ask(review: true, deploy_key: nil)
      paste("#{public_key} jane@laptop")
      expect(response).to redirect_to(vm_request_step_path(request_id, "review"))
      follow
      expect(page.at_css("body").text).to include("Saved the deploy key")
      expect(keys).to include("Pasted by #{operator.email}, 28 Dec").and(satisfy { _1.exclude?("stops working") })
      send_request # without the page's own field: as one that showed none
      expect([ ChangeRequest.count, page.at_css("#request_changed").text ]).to match([ 0, /This request changed since you opened it/ ])
      sent
      expect(ChangeRequest.sole.files.last).to eq("deploy_key" => { "tenant" => "shop", "name" => "web-1", "public_key" => public_key, "by" => operator.email, "at" => "2026-12-28T15:30:00Z", "pasted" => true })
      paste(public_key, replaces: console_key)
      expect(flash[:alert]).to eq("This request was sent already. Reload the page")
    end

    it "is replaced only by a page that showed it, and says why one isn't taken, never what was typed" do
      ask(review: true, deploy_key: nil)
      secret = VmAccessSupport.pair(:first).first
      paste(secret)
      follow
      expect(page.text).to include("That's a private key. It wasn't kept.").and(satisfy { !_1.include?(secret.lines[1].strip) })
      make = ->(key = public_key, **more) { post(request_deploy_key_path(request_id), params: { public_key: key, **more }, as: :json) }
      make.("nonsense")
      expect([ response.status, response.parsed_body ]).to eq([ 422, { "error" => SshKey::NOT_A_KEY } ])
      make.(fingerprint: console_key)
      expect([ response.status, response.parsed_body, response.headers["Cache-Control"] ]).to eq([ 201, { "fingerprint" => console_key }, "no-store" ])
      open_step("review")
      expect(keys).to include("Made by #{operator.email}, 28 Dec", "Replace and download", "The file from 28 Dec stops working.")
      make.(fingerprint: console_key)
      expect(response.parsed_body).to eq("error" => "The deploy key is another by now. Reload the page")
      post request_deploy_key_not_needed_path(request_id)
      expect(flash[:alert]).to eq("The deploy key is another by now. Reload the page")
      post request_deploy_key_path(SecureRandom.uuid), params: { public_key: }
      expect(response).to have_http_status(:not_found)
    end

    it "keeps a pasted key out of the log, a private one above all" do
      filter = ActiveSupport::ParameterFilter.new(Rails.application.config.filter_parameters)
      expect(filter.filter("public_key" => "x", "deploy_key" => "x")).to eq("public_key" => "[FILTERED]", "deploy_key" => "[FILTERED]")
    end
  end

  describe "in its Settings" do
    let!(:web) { Instance.create!(tenant: "shop", name: "web-1", address: "module.web-1", in_git: true, in_state: true, power_state: "on", dns_name: "web-1.example.net") }
    let(:own) { { "public_key" => public_key, "fingerprint" => console_key, "by" => "jane@example.com", "at" => "2026-12-28T15:30:00Z", "main_at" => "2026-12-28T16:00:00Z" } }

    def settings(**) = get(instance_path(web, tab: "settings", **)).then { page.at_css("#deploy_key")&.text&.squish }

    it "is made in a dialog for one that has none, in a change to approve" do
      expect(settings).to eq("Deploy key None Make and download")
      settings(dialog: "deploy_key")
      expect(page.at_css("#deploy_key_dialog").text.squish).to start_with("Make web-1's deploy key? Save it in GitHub as SSH_PRIVATE_KEY. Whoever has it can do anything on web-1. Paste a public key instead")
      expect(page.at_css("meta[name=turbo-cache-control]")["content"]).to eq("no-cache")
      post deploy_key_instance_path(web), params: { public_key: "nonsense" }
      expect(said).to include(SshKey::NOT_A_KEY)
      post deploy_key_instance_path(web), params: { public_key:, fingerprint: console_key }, as: :json
      change = ChangeRequest.sole
      expect(response.parsed_body).to eq("fingerprint" => console_key, "change" => change_request_path(change))
      expect(change.files).to eq([ { "deploy_key" => { "tenant" => "shop", "name" => "web-1", "public_key" => public_key, "by" => operator.email, "at" => "2026-12-28T15:30:00Z" } } ])
      get change_request_path(change)
      expect(response).to have_http_status(:ok)
      expect(settings).to eq("Deploy key Being added")
      change.update_columns(state: "waiting_for_approval")
      expect(settings).to eq("Deploy key Waits for your approval")
      settings(dialog: "deploy_key")
      expect(page.at_css("#deploy_key_dialog")).to be_nil
      change.update_columns(state: "rejected")
      post deploy_key_instance_path(web), params: { public_key: public_key }
      expect(response).to redirect_to(change_request_path(ChangeRequest.last))
      ChangeRequest.last.update_columns(state: "rejected")
      ChangeRequest.create!(root: "shop", kind: "resize", title: "x", state: "waiting_for_approval", target_path: web.instance_file, files: [ { "write" => { "name" => "web-1", "network" => "tenant", "num_cpus" => 1, "memory_mb" => 2048, "disk_gb" => 40, "guest_id" => "debian11_64Guest", "dns_zone" => "example.net", "disk_label" => "disk0" } } ], **ChangeRequest.requested_by(operator))
      expect(settings).to eq("Deploy key None Finish the open change first")
    end

    it "says whose it is, why it isn't there yet, and tries again what was approved" do
      web.update!(deploy_key: own, ssh_keys: [ { "fingerprint" => console_key } ], ssh_keys_read_at: Time.current)
      expect(settings).to eq("Deploy key #{console_key.first(15)}… Made by jane@example.com, 28 Dec Replace and download Remove")
      web.update!(ssh_keys: [], ssh_keys_note: "Can't reach web-1")
      expect(settings).to end_with("Not on web-1 Can't reach web-1 Try again Replace and download Remove")
      post try_deploy_key_again_instance_path(web)
      expect(Run.where(job_type: "ssh_keys").sole).to have_attributes(root: "shop", started_by_id: operator.id)
      expect(settings).to end_with("Being added to web-1")
      web.update!(power_state: "off")
      expect(settings).to end_with("Not on web-1 yet It's off. It goes on once it's back")
    end

    it "is replaced in the same dialog, in one change, and says which one works until the new one is on" do
      old = { "fingerprint" => console_key }
      web.update!(deploy_key: own, ssh_keys: [ old ], ssh_keys_read_at: Time.current)
      settings(dialog: "deploy_key")
      expect(page.at_css("#deploy_key_dialog").text.squish).to start_with("Replace web-1's deploy key? The old key stops working once you approve. Save the new one in GitHub as SSH_PRIVATE_KEY first. Paste a public key instead")
      expect(page.at_css("#paste_deploy_key [name=replaces]")["value"]).to eq(console_key)
      post deploy_key_instance_path(web), params: { public_key: public_key(:third) }
      expect(said).to include("web-1's deploy key is another by now. Reload the page")
      post deploy_key_instance_path(web), params: { public_key: public_key(:third), replaces: console_key }
      expect(flash[:notice]).to eq("Replacing web-1's deploy key. It needs your approval once it is ready.")
      change = ChangeRequest.sole
      expect(change.replaces_key).to eq(console_key)
      get change_request_path(change)
      expect(response).to have_http_status(:ok)
      expect(settings).to eq("Deploy key #{console_key.first(15)}… Made by jane@example.com, 28 Dec Being replaced")
      change.update_columns(state: "applied")
      web.update!(deploy_key: own.merge("fingerprint" => console_key(:third)), old_deploy_keys: [ console_key ], ssh_keys_note: "Can't reach web-1")
      expect(settings).to end_with("New key isn't on web-1 yet Can't reach web-1. The old key still works Try again Replace and download Remove")
      web.update!(power_state: "off")
      expect(settings).to eq("Deploy key #{console_key(:third).first(15)}… Made by jane@example.com, 28 Dec New key goes on when web-1 is back")
      settings(dialog: "deploy_key")
      expect(page.at_css("#deploy_key_dialog")).to be_nil
    end

    it "is removed with a new code each time, and says so until it is off" do
      secret = enrol_second_factor(operator).first
      web.update!(deploy_key: own, ssh_keys: [ { "fingerprint" => console_key } ], ssh_keys_read_at: Time.current)
      settings(dialog: "deploy_key_remove")
      expect(page.at_css("#deploy_key_remove_dialog").text.squish).to eq("Remove web-1's deploy key? GitHub can't deploy to web-1 after that. Sessions that are open stay open. Cancel Remove")
      remove = ->(**more) { post(remove_deploy_key_instance_path(web), params: { seen: console_key, **more }) }
      remove.()
      expect([ response.status, ChangeRequest.count ]).to eq([ 403, 0 ])
      expect(page.text.squish).to include("remove web-1's deploy key")
      remove.(second_factor_code: totp_code(secret), seen: console_key(:third))
      expect(flash[:alert]).to eq("web-1's deploy key is another by now. Reload the page")
      travel 1.minute
      remove.(second_factor_code: totp_code(secret))
      change = ChangeRequest.sole
      expect(web.reload.deploy_key["removing"]).to include("change" => change.id, "by" => operator.id)
      expect(settings).to end_with("28 Dec Being removed")
      get change_request_path(change)
      expect(response).to have_http_status(:ok)
      settings(dialog: "deploy_key_remove")
      expect(page.at_css("#deploy_key_remove_dialog")).to be_nil
      change.update_columns(state: "applied")
      web.update!(deploy_key: nil, old_deploy_keys: [ console_key ], ssh_keys_note: "Can't reach web-1")
      expect(settings).to eq("Deploy key Not off web-1 yet Can't reach web-1. It still works Try again Make and download")
      get ssh_keys_path
      expect(page.css(".tn").map { _1.text.squish }.last).to include("Tenant shop · #{console_key.first(15)}…", "Not off web-1 yet")
      post try_deploy_key_again_instance_path(web)
      expect(settings).to eq("Deploy key Being removed from web-1")
      web.update!(power_state: "off")
      expect(settings).to eq("Deploy key Comes off when web-1 is back")
      web.update!(ssh_keys: [])
      expect(settings).to eq("Deploy key None Make and download")
    end

    it "asks for a code to keep one that main has and nobody made here" do
      secret = enrol_second_factor(operator).first
      web.update!(deploy_key: own.except("by", "at").merge("stranger" => true), ssh_keys: [], ssh_keys_read_at: Time.current)
      expect(settings).to eq("Deploy key #{console_key.first(15)}… Nobody made it here It goes on no instance until you keep it Keep it Replace and download Remove")
      post keep_deploy_key_instance_path(web)
      expect(response).to have_http_status(:forbidden)
      expect(page.text.squish).to include("keep web-1's deploy key")
      post keep_deploy_key_instance_path(web), params: { second_factor_code: totp_code(secret) }
      expect(web.reload.deploy_key).to include("by" => operator.email).and(satisfy { !_1.key?("stranger") })
    end

    it "has no line for a runner or a tunnel, unless one has a key" do
      service = InstanceService.create!(tenant: "shop", name: "web-1", state: "generated", services: { "github_runner" => {} }, commit_sha: "a" * 40, synced_at: Time.current)
      expect(settings).to be_nil
      service.update!(services: { "docker" => {}, "cloudflare_tunnel" => {} })
      expect(settings).to be_nil
      service.update!(services: { "docker" => {}, "postgres" => {}, "cloudflare_tunnel" => {} })
      expect(settings).to be_present
      web.update!(deploy_key: own)
      expect(settings).to be_present
    end
  end

  it "is a tenant's nowhere" do
    get tenant_path("shop", tab: "settings")
    expect(page.at_css("#deploy_key")).to be_nil
  end
end
