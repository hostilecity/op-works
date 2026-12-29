require "rails_helper"

# A tenant's deploy key on Request instance's Review and on the tenant's Settings (SSH-KEYS; mockups keys-review*.html,
# keys-tenant.html), as a browser without script sees it; spec/system/deploy_key_spec.rb has the pair's making.
RSpec.describe "A tenant's deploy key", :request_steps, :signed_in, type: :request do
  let!(:small) { InstanceType.create!(name: "S", vcpus: 1, memory_gb: 2, disk_gb: 40) }
  let(:defaults) { { family: "debian13", tenant: "shop", name: "web-1", size: small.id.to_s } }
  let!(:tenant) { new_tenant!("shop", interface_identifier: "opt9", root_written: true, deploy_key_not_needed: false) }

  before do
    travel_to Time.utc(2026, 12, 28, 15, 30)
    allow(Rails.configuration.x.console).to receive(:[]).and_call_original
    allow(Rails.configuration.x.console).to receive(:[]).with(:default_image).and_return({ label: "debian13", ovf_path: "/rails/storage/images/debian13.ova" })
    HostCapacity.create!(vcpus: 16, memory_gb: 32, disk_gb: 500, set_by_label: "owner@example.com")
    cloudflare_checked!("example.net")
    vm_access!(:second)
  end

  def keys = page.at_css("#review_ssh_keys, section:has(> .ch #deploy_key)").text.squish

  def paste(key, **) = post(tenant_deploy_key_path("shop"), params: { public_key: key, draft: request_id, ** })

  def make(key = public_key, **) = post(tenant_deploy_key_path("shop"), params: { public_key: key, ** }, as: :json)

  def review_again = open_step("review")

  it "is asked for on Review before the first instance is sent, beside whose keys it gets" do
    SshKey.create!(kind: "personal", name: "laptop", public_key:, fingerprint: console_key)
    ask(review: true)
    expect(keys).to include("laptop#{console_key.first(15)}…", "Console#{console_key(:second).first(15)}…", "Deploy key shop has none yet", "Whoever has it can do anything on shop's instances. The console never sees it.")
    expect(page.at_css("#continue")["disabled"]).not_to be_nil
    expect(page.at_css(".rs-foot .say").text.squish).to start_with("Download the deploy key first")
    send_request
    expect([ ChangeRequest.count, response.request.path.split("/").last ]).to eq([ 0, "review" ])
    expect(page.css("#request_step .field-error:not([hidden])")).to be_empty
  end

  it "isn't asked for again once it isn't needed" do
    ask(review: true)
    post tenant_deploy_key_not_needed_path("shop"), params: { draft: request_id }
    expect(response).to redirect_to(vm_request_step_path(request_id, "review"))
    follow
    expect(keys).to include("Deploy key Not needed")
    expect([ page.at_css("#continue")["disabled"], page.at_css("[form=deploy_key_not_needed]") ]).to eq([ nil, nil ])
    send_request
    expect(ChangeRequest.sole.files.map(&:keys)).to eq([ [ "write" ] ])
  end

  it "goes in the request's change, and the page that showed another or none is shown again" do
    ask(review: true)
    paste("#{public_key} jane@laptop")
    expect(response).to redirect_to(vm_request_step_path(request_id, "review"))
    follow
    expect(page.at_css("body").text).to include("Saved shop's deploy key")
    expect(keys).to include("Made by #{operator.email}, 28 Dec 15:30 UTC, never used", "The file from 28 Dec stops working.")
    send_request # without the page's own field: as one that showed none
    expect([ ChangeRequest.count, page.at_css("#request_changed").text ]).to match([ 0, /This request changed since you opened it/ ])
    press("review", button: { seen: page.at_css("input[name=seen]")["value"], deploy_key: page.at_css("#deploy_key_seen")["value"] })
    change = ChangeRequest.sole
    expect(change.files.last).to eq("deploy_key" => { "tenant" => "shop", "public_key" => public_key })

    # Another request while that one waits: the same key, and nothing to replace.
    another_request!
    ask(review: true, name: "web-2")
    expect(keys).to include("never used", "Change ##{change.id} adds it to web-1")
    expect(page.at_css("[data-deploy-key-target=make]")).to be_nil
  end

  it "says why a key isn't taken, never what was typed" do
    ask(review: true)
    secret = VmAccessSupport.pair(:first).first
    paste(secret)
    follow
    expect(response.body).to include("That&#39;s a private key. It wasn&#39;t kept.").or include("That's a private key. It wasn't kept.")
    expect(response.body).not_to include(secret.lines[1].strip)
    make("nonsense")
    expect([ response.status, response.parsed_body ]).to eq([ 422, { "error" => SshKey::NOT_A_KEY } ])
    make(fingerprint: console_key)
    expect([ response.status, response.parsed_body, response.headers["Cache-Control"] ]).to eq([ 201, { "fingerprint" => console_key }, "no-store" ])
    post tenant_deploy_key_path("nobody"), params: { public_key: }
    expect(response).to have_http_status(:not_found)
  end

  it "keeps a pasted key out of the log, a private one above all" do
    filter = ActiveSupport::ParameterFilter.new(Rails.application.config.filter_parameters)
    expect(filter.filter("public_key" => "x", "deploy_key" => "x")).to eq("public_key" => "[FILTERED]", "deploy_key" => "[FILTERED]")
  end

  it "says on the tenant's Settings which instances have it, and never that one made before it does" do
    key = SshKey.make!(tenant:, public_key:, actor: operator)
    Instance.create!(tenant: "shop", name: "web-1", address: "module.web-1", in_git: true, in_state: true)
    get tenant_path("shop", tab: "settings")
    expect(keys).to include("never used", "Paste a public key")
    expect(page.at_css("meta[name=turbo-cache-control]")["content"]).to eq("no-cache")
    post tenant_deploy_key_path("shop"), params: { public_key: public_key, draft: "nobody's" }
    expect(response).to redirect_to(tenant_path("shop", tab: "settings", anchor: "deploy_key"))

    key.update!(used_at: Time.current, main_at: Time.current)
    Instance.create!(tenant: "shop", name: "web-2", address: "module.web-2", in_git: true, in_state: true, ssh_keys: [ { "name" => "shop", "fingerprint" => console_key, "kind" => "deploy" } ])
    get tenant_path("shop", tab: "settings")
    expect(keys).to eq("Deploy key shop #{console_key.first(15)}… On web-2 Not known to be on web-1 Add to web-1 Whoever has it can do anything on this tenant's instances. Remove")
    key.update!(used_at: nil, made_at: nil, made_by_label: nil)
    get tenant_path("shop", tab: "settings")
    expect(keys).to include("Nobody made it in this console")
    ask(review: true, name: "web-3")
    key.update!(used_at: Time.current)
    review_again
    expect(keys).to end_with("Deploy key shop #{console_key.first(15)}…")
  end

  describe "on the instances that are there" do
    let!(:web) { Instance.create!(tenant: "shop", name: "web-1", address: "module.web-1", in_git: true, in_state: true, power_state: "on") }
    let!(:db) { Instance.create!(tenant: "shop", name: "db-1", address: "module.db-1", in_git: true, in_state: true, power_state: "off") }
    let(:key) { SshKey.make!(tenant:, public_key:, actor: operator) }

    def settings = get(tenant_path("shop", tab: "settings")).then { keys }

    def seen = page.at_css("input[name=seen]")["value"]

    def said = follow_redirect!.then { page.at_css("body").text.squish }

    it "asks for approval of a key main hasn't got, in a change of its own" do
      key
      expect(settings).to include("Add to db-1 and web-1", "Replace and download")
      post propose_tenant_deploy_key_path("shop")
      change = ChangeRequest.sole
      expect(response).to redirect_to(change_request_path(change))
      expect(change).to have_attributes(kind: "deploy_key", root: "shop", instance_name: "", paths: [ "tf-config/generated/ssh_keys/shop.tfvars" ])
      expect(ChangeTitle.new(change).now).to eq("Add shop's deploy key")
      get change_request_path(change)
      expect(response).to have_http_status(:ok)
      expect(settings).to include("Change ##{change.id} adds it to the instances")
      expect(page.css("[data-deploy-key-target=before] button")).to be_empty
      post propose_tenant_deploy_key_path("shop")
      expect(said).to include("Change ##{change.id} has this key. Finish or reject it first")
      change.update_columns(state: "rejected")
      allow(ChangeRequest).to receive(:propose!).and_raise(ChangeRequest::Held, "The shop project is held by move #7 (web-1): resume or finish it first.")
      post propose_tenant_deploy_key_path("shop")
      expect(said).to include("held by move #7")
      key.update!(main_at: Time.current)
      post propose_tenant_deploy_key_path("shop")
      expect(said).to include("main has shop's deploy key already. Reload the page")
      key.update!(main_at: nil)
      Instance.update_all(removed_at: Time.current)
      post propose_tenant_deploy_key_path("shop")
      expect(said).to include("shop has no instances to add it to")
      SshKey.delete_all
      post propose_tenant_deploy_key_path("shop")
      expect(said).to include("shop has no deploy key.")
    end

    it "removes it, with a new code each time, from an instance that kept it when it moved to another tenant" do
      secret = enrol_second_factor(operator).first
      key.update!(main_at: Time.current, used_at: Time.current)
      new_tenant!("payments")
      moved = Instance.create!(tenant: "payments", name: "pay-1", address: "module.pay-1", in_git: true, in_state: true, ssh_keys: [ { "fingerprint" => key.fingerprint } ])
      there = lambda {
        settings
        page.at_css("#deploy_key_elsewhere")&.text&.squish
      }
      expect(there.()).to eq("Also on pay-1 Not shop's Remove from pay-1 Sessions that are open stay open.")
      shown = page.at_css("#deploy_key_elsewhere input[name=seen]")["value"]
      post take_off_tenant_deploy_key_path("shop"), params: { seen: "another", second_factor_code: totp_code(secret) }
      expect(said).to include("The key or the instances are others by now. Check them again")
      post take_off_tenant_deploy_key_path("shop"), params: { seen: shown }
      expect(response).to have_http_status(:forbidden)
      expect(page.text.squish).to include("remove shop's deploy key from pay-1")
      expect(SshKeyRemoval.count).to eq(0)
      travel 31.seconds
      post take_off_tenant_deploy_key_path("shop"), params: { seen: shown, second_factor_code: totp_code(secret) }
      run = Run.where(job_type: "ssh_keys_remove").sole
      expect([ run.root, RunTitle.new(run).to_s, there.() ]).to eq([ "payments", "Remove SSH keys from instances in payments", "Removing it from pay-1" ])
      expect(AuditEvent.where(action: Audit::Actions::DEPLOY_KEY_TAKEN_OFF).sole.changeset).to include("instances" => %w[pay-1])
      run.update_columns(state: "failed", failure_reason: "check_failed", finished_at: Time.current)
      expect(there.()).to eq("Still on pay-1 Not tried yet Try again")
      SshKeyRemoval.sole.update!(note: "Can't reach pay-1")
      expect(there.()).to eq("Still on pay-1 Can't reach pay-1 Try again")
      post take_off_tenant_deploy_key_again_path("shop")
      expect(Run.where(job_type: "ssh_keys_remove", state: "queued").count).to eq(1)
      Run.where(state: "queued").delete_all
      moved.update!(power_state: "off")
      expect(there.()).to eq("Still on pay-1 It's off. The key goes once it's back")
      moved.update!(ssh_keys: [])
      expect(there.()).to be_nil
    end

    it "is removed for good with a new code, after a dialog that says from where, and is on no request meanwhile" do
      secret = enrol_second_factor(operator).first
      key.update!(main_at: Time.current, used_at: Time.current)
      settings
      expect(page.at_css("#remove_deploy_key")["href"]).to eq(tenant_path("shop", tab: "settings", remove: "deploy_key"))
      get tenant_path("shop", tab: "settings", remove: "deploy_key")
      dialog = page.at_css("#remove_deploy_key_dialog")
      expect(dialog.text.squish).to eq("Remove shop's deploy key? It goes from db-1 and web-1. Deploys with it stop working. db-1 is off: it goes once it's back. Sessions that are open stay open. Cancel Remove")
      shown = dialog.at_css("input[name=seen]")["value"]
      remove = ->(code: nil, seen: shown) { post remove_tenant_deploy_key_path("shop"), params: { seen:, second_factor_code: code }.compact }
      remove.()
      expect(response).to have_http_status(:forbidden)
      expect(page.text.squish).to include("remove shop's deploy key")
      remove.(code: totp_code(secret), seen: "another")
      expect(said).to include("The key or the instances are others by now. Check them again")
      travel 31.seconds
      remove.(code: totp_code(secret))
      expect(key.reload).to have_attributes(removing_at: be_present, removed_by: operator, everywhere_at: nil)
      expect(SshKeyRemoval.pending.map { _1.instance.name }).to match_array(%w[db-1 web-1])
      expect(Run.where(job_type: "ssh_keys_remove").sole.root).to eq("shop")
      expect(settings).to include("Being removed No instance is made with it any more").and(satisfy { !_1.include?("Replace") && !_1.include?("Add to") })
      get ssh_keys_path
      expect(page.css(".tn.c-key .stt").map { _1.text.squish }).to include("Being removed")
      travel 31.seconds
      remove.(code: totp_code(secret))
      expect(said).to include("being removed already")
      [ [ :put, "is being removed" ], [ :propose, "is being removed" ] ].each do |verb, words|
        travel 31.seconds
        post public_send(:"#{verb}_tenant_deploy_key_path", "shop"), params: { second_factor_code: totp_code(secret) }
        expect(said).to include(words)
      end
      post tenant_deploy_key_path("shop"), params: { public_key: public_key(:second), replaces: key.fingerprint }
      expect(said).to include("shop's deploy key is being removed. Try again once that is done")
      ask(review: true, name: "new-1")
      expect(page.at_css(".rs-foot .say").text.squish).to start_with("The deploy key is being removed")
      send_request
      expect(ChangeRequest.where(kind: "request")).to be_empty
    end

    it "says why its change didn't take it off main, and makes another with a new code, or keeps the key" do
      secret = enrol_second_factor(operator).first
      key.update!(main_at: Time.current, used_at: Time.current)
      Instance.update_all(removed_at: Time.current)
      key.remove!(actor: operator, seen: key.removal_as)
      change = key.removal_change # with no instance, at once
      get change_request_path(change)
      expect(page.text).to include("tf-config/generated/ssh_keys/shop.tfvars", "tf-config/generated/ssh_keys_removed.yml")
      change.update_columns(state: "applied")
      get change_request_path(change) # as one that found nothing left to do
      expect(response).to have_http_status(:ok)
      change.update_columns(state: "proposing")
      again = lambda { |**code|
        travel 31.seconds
        post remove_tenant_deploy_key_again_path("shop"), params: code
      }
      again.(second_factor_code: totp_code(secret, at: 31.seconds.from_now))
      expect(said).to include("isn't waiting to be removed again")
      change.update_columns(state: "waiting_for_approval", failure: nil)
      expect(settings).to include("Its removal waits for you Approve or reject it")
      ask(review: true, name: "new-1")
      expect(page.at_css(".rs-foot .say").text.squish).to start_with("The deploy key's removal waits for you: finish it or keep the key first")
      get ssh_keys_path
      expect(page.css(".tn.c-key .stt").map { _1.text.squish }).to include("Its removal waits for you")
      change.update_columns(state: "failed", failure: "CI failed")
      expect(settings).to include("Not removed yet CI failed Try again Keep it")
      again.()
      expect(response).to have_http_status(:forbidden)
      expect(ChangeRequest.count).to eq(1)
      again.(second_factor_code: totp_code(secret, at: 31.seconds.from_now))
      expect([ ChangeRequest.count, key.reload.removal_change ]).to eq([ 2, ChangeRequest.last ])
      expect { key.propose_removal! }.not_to raise_error # one is under way: the same answer as pressed twice
      post keep_tenant_deploy_key_path("shop")
      expect(key.reload.removing_at).to be_present # it goes on
      ChangeRequest.last.update_columns(state: "failed", failure: "CI failed")
      post keep_tenant_deploy_key_path("shop")
      expect(key.reload).to have_attributes(removing_at: nil, main_at: be_present)
      expect(settings).to include("Remove").and(satisfy { !_1.include?("Being removed") })
    end

    it "is removed only from main, and never while an instance or a change is getting it" do
      expect { key.remove!(actor: operator, seen: key.removal_as) }.to raise_error(SshKey::Refused, "main hasn't got shop's deploy key, so there is nothing to remove")
      change = key.propose!(actor: operator)
      key.update!(main_at: Time.current)
      expect { key.remove!(actor: operator, seen: key.removal_as) }.to raise_error(SshKey::Refused, "Change ##{change.id} has this key. Finish or reject it first")
      change.update_columns(state: "rejected")
      key.update!(everywhere_at: Time.current)
      Runs.put_keys!(tenant: "shop", actor: operator)
      expect { key.remove!(actor: operator, seen: key.removal_as) }.to raise_error(SshKey::Refused, /being added to instances now/)
    end

    it "asks for a code for one that main has, for the key and the instances the page showed" do
      secret = enrol_second_factor(operator).first
      key.update!(main_at: Time.current, used_at: Time.current)
      settings
      shown = seen
      post put_tenant_deploy_key_path("shop"), params: { seen: shown }
      expect(response).to have_http_status(:forbidden)
      expect(page.text.squish).to include("add shop's deploy key to db-1 and web-1")
      expect([ key.reload.everywhere_at, Run.where(job_type: "ssh_keys").count ]).to eq([ nil, 0 ])
      allow_any_instance_of(SshKey).to receive(:moving_in).and_return(%w[app-1])
      post put_tenant_deploy_key_path("shop"), params: { seen: shown }
      expect(page.text.squish).to include("add shop's deploy key to db-1, web-1, and app-1")
      allow_any_instance_of(SshKey).to receive(:moving_in).and_call_original
      later = Instance.create!(tenant: "shop", name: "web-3", address: "module.web-3", in_git: true, in_state: true)
      post put_tenant_deploy_key_path("shop"), params: { seen: shown, second_factor_code: totp_code(secret) }
      expect(said).to include("The key or the instances are others by now. Check them again")
      later.destroy!
      post put_tenant_deploy_key_path("shop"), params: { seen: shown }
      expect(key.reload.everywhere_at).to be_present
      expect(Run.where(job_type: "ssh_keys").sole.parameters).to eq("tenant" => "shop")
      expect(AuditEvent.where(action: Audit::Actions::DEPLOY_KEY_PUT).sole.changeset).to include("instances" => %w[db-1 web-1])
      expect(settings).to include("Adding it to db-1 and web-1")
      key.update!(main_at: nil)
      post put_tenant_deploy_key_path("shop"), params: { seen: shown }
      expect(said).to include("main hasn't got shop's deploy key yet")
    end

    it "can't be replaced while a run is putting it on them" do
      another = "ssh-ed25519 #{[ [ 11, "ssh-ed25519", 32, "z" * 32 ].pack("Na*Na*") ].pack('m0')}"
      key.update!(main_at: Time.current, everywhere_at: Time.current)
      expect(settings).to include("Replace and download")
      run = Runs.put_keys!(tenant: "shop", actor: operator)
      expect(settings).to include("Adding it to db-1 and web-1").and(satisfy { _1.exclude?("Replace and download") })
      post tenant_deploy_key_path("shop"), params: { public_key: another, replaces: key.fingerprint }
      expect(said).to include("shop's deploy key is being added to instances now. Wait until that has ended")
      expect(key.reload.fingerprint).to eq(console_key)
      run.update_columns(state: "failed", failure_reason: "check_failed", finished_at: Time.current)
      post tenant_deploy_key_path("shop"), params: { public_key: another, replaces: key.fingerprint }
      expect(key.reload).to have_attributes(fingerprint: Integrations::InstanceAccess.fingerprint(another), everywhere_at: nil)
    end

    it "says why it isn't on one, and tries again what was approved, and only that" do
      key.update!(main_at: Time.current, used_at: Time.current)
      post try_tenant_deploy_key_again_path("shop")
      expect(Run.where(job_type: "ssh_keys")).to be_empty
      key.update!(everywhere_at: Time.current)
      web.update!(ssh_keys_note: "Can't reach web-1")
      expect(settings).to include("Not added to db-1 It's off. It goes on once it's back", "Not added to web-1 Can't reach web-1", "Try again")
      post try_tenant_deploy_key_again_path("shop")
      expect(Run.where(job_type: "ssh_keys").count).to eq(1)
      Run.where(job_type: "ssh_keys").delete_all
      web.update!(ssh_keys: [ { "name" => "shop", "fingerprint" => console_key, "kind" => "deploy" } ])
      expect(settings).to include("On web-1 Not added to db-1").and(satisfy { _1.exclude?("Try again") })
    end
  end

  it "is a legacy tenant's nowhere" do
    get legacy_tenant_path("fleet", tab: "settings")
    expect(page.at_css("#deploy_key")).to be_nil
  end
end
