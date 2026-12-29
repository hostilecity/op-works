require "rails_helper"

# Moving an instance to another rail of its tenant, on screen (RAILS-MOVE; mockups rails-instance.html, rails-move.html,
# rails-move-approve.html).
RSpec.describe "Moving an instance between rails, on screen", :signed_in, type: :request do
  let!(:shop) { rail_move_tenant! }
  let(:web) { Instance.current.find_by!(name: "web-1") }

  def page = Nokogiri::HTML(response.body)

  def words(css) = page.css(css).map { _1.text.squish }

  def settings(**) = get(instance_path(web, tab: "settings", **))

  def asked(to = "private") = RailMoveRequest.new(instance: web, rail: to).submit!(actor: operator)

  def waits!(change, **more)
    change.update_columns(state: "waiting_for_approval", plan_hash: "x" * 64, pr_number: 42, head_sha: "b" * 40, **more)
    Run.where(state: %w[queued running]).update_all(state: "succeeded", finished_at: Time.current)
    change
  end

  it "has a line in Settings, only of a tenant with several rails" do
    settings
    expect(words("#rail_move")).to eq([ "Rail Protected Move" ])
    old = new_tenant!("payments", posture: "protected", root_written: true, interface_identifier: "opt9")
    get instance_path(on_rail!(old, "pay-1", nil), tab: "settings")
    expect(page.at_css("#rail_move")).to be_nil
    expect(page.at_css("#move")).to be_present
  end

  it "says what is kept, what closes, stays and opens, for the rail that is picked" do
    settings(dialog: "rail_move")
    expect(words("#rail_move_dialog h2")).to eq([ "Move web-1 to another rail" ])
    expect(words("#rail_move_rail option")).to eq([ "Public, 13 places left", "Private, 12 places left" ])
    expect(words("#rail_move_kept li")).to eq([ "Name and DNS", "Disks, volumes, services and backups" ])
    expect(words("#rail_move_address")).to eq([ "Its address changes from 10.27.192.2, and it restarts once. Update anything that uses the old address." ])
    expect(words("#rail_move_access li")).to eq([ "web-1 can't reach db-1 on 5432 any more.", "Public can't reach web-1 on 443 any more.", "Everything on Public reaches all its ports.", "It can open any website." ])
    settings(dialog: "rail_move", rail: "private")
    expect(page.at_css("#rail_move_rail option[selected]")["value"]).to eq("private")
    expect(words("#rail_move_access li")).to eq([ "web-1 can't reach db-1 on 5432 any more.", "Public can't reach web-1 on 443 any more.", "Everything on Private reaches all its ports.", "Protected reaches web-1 on 443." ])
  end

  it "asks for the change, and shows it on the instance until it is done" do
    post move_rail_instance_path(web), params: { rail: "private" }
    change = ChangeRequest.last
    expect(response).to redirect_to(change_request_path(change))
    expect(flash[:notice]).to eq("Moving web-1 to the private rail. It needs your approval once it is ready.")
    expect(AuditEvent.last.changeset).to include("from" => "protected", "to" => "private")
    settings
    expect(words("#rail_move_state")).to eq([ "Moving to the private rail… getting ready Details" ])
    expect(words("#resize_blocked")).to eq([ "After the move" ])
    post move_rail_instance_path(web), params: { rail: "private" }
    expect(response).to have_http_status(:unprocessable_content)
    expect(words("#rail_move_dialog [role=alert]")).to eq([ "Nothing was done. Finish the open change first." ])
    expect(ChangeRequest.where(kind: "rail_move").count).to eq(1)
  end

  it "says why a rail can't take it, and why it can't move" do
    shop.write_rail!(shop.rail_for("public"), state: "deleting")
    settings(dialog: "rail_move", rail: "public")
    expect(words("#rail_move_rail option")).to eq([ "Public, being dropped", "Private, 12 places left" ])
    expect(words("#rail_move_refused")).to eq([ "The public rail can't take it: being dropped." ])
    expect(page.at_css("#rail_move_form")).to be_nil
    post move_rail_instance_path(web), params: { rail: "public" }
    expect(words("#rail_move_refused")).to eq([ "Nothing was done. The public rail can't take it: being dropped." ])
    shop.write_rail!(shop.rail_for("private"), held_until: 5.minutes.from_now)
    settings
    expect(words("#rail_move_blocked")).to eq([ "No rail can take it now" ])
    web.update!(power_state: "off")
    settings
    expect(words("#rail_move_blocked")).to eq([ "Powered off: start it first" ])
  end

  it "says on the tenant until when the rail it left takes nothing" do
    shop.write_rail!(shop.rail_for("protected"), held_until: 5.minutes.from_now)
    get tenant_path("shop", tab: "settings")
    expect(words(".rail-set li").map { _1.include?("Takes instances again at") }).to eq([ false, true, false ])
    travel(6.minutes)
    get tenant_path("shop", tab: "settings")
    expect(response.body).not_to include("Takes instances again")
  end

  describe "its approval" do
    def summary(change)
      rail = ->(posture) { shop.rail_for(posture) }
      network = rail_plan(*opening_changes("o000001", rail.("public"), "delete"), *opening_changes(change.opening_rules.sole["id"], rail.("protected"), "create").first(1))
      facts = Runs::ChangeSummary.new(change, Runs::CombinedPlan.new("network" => Runs::TerraformPlan.new(network), "shop" => Runs::TerraformPlan.new(card_plan))).to_h
      facts.merge("plan_hash" => "x" * 64)
    end

    it "says where it goes and each thing that closes and opens, and nothing else" do
      change = asked
      waits!(change, plan_summary: summary(change))
      get change_request_path(change)
      expect(words("h1")).to eq([ "Move web-1 to the private rail" ])
      expect(page.css(".chg-rows > div").map { [ _1.at_css("dt").text.squish, _1.css("dd > span, dd > small").map { |part| part.text.squish } ] }).to eq([
        [ "Rail", [ "Private", "From Protected, in shop" ] ], [ "Address", [ "A new one in 10.29.192.0/28", "From 10.27.192.2. Its name stays" ] ],
        [ "Closes", [ "web-1 can't reach db-1 on 5432 any more", "Public can't reach web-1 on 443 any more" ] ],
        [ "Opens", [ "Everything on Private reaches all its ports", "Protected reaches web-1 on 443" ] ]
      ])
      expect(words(".chg-effects li")).to eq([ "web-1 restarts once, and connections to it may fail for some minutes", "Nothing else changes" ])
    end

    it "lists what the plan does that it doesn't say" do
      change = asked
      lost = rail_plan(rail_change('module.access_tenant_shop.opnsense_firewall_filter.openings["o000002"]', %w[delete], before: rule_values(from: "x", on: "opt32", to: "y", port: "z")))
      elsewhere = card_plan(to: "public")
      also = ->(**plans) { Runs::ChangeSummary.new(change, Runs::CombinedPlan.new(plans.to_h { |root, plan| [ root.to_s, Runs::TerraformPlan.new(plan) ] })).to_h["also"].pluck("address") }
      expect(also.(network: lost)).to eq([ 'module.access_tenant_shop.opnsense_firewall_filter.openings["o000002"]' ])
      expect(also.(shop: elsewhere)).to eq([ "module.web-1.vsphere_virtual_machine.this" ])
      expect(also.(shop: card_plan)).to eq([])
      expect(also.(shop: record_plan(proxied: true))).to eq([ "module.web-1.cloudflare_record.this[0]" ])
    end

    it "can't be approved once the rail can't take it" do
      change = asked
      waits!(change, plan_summary: summary(change))
      shop.write_rail!(shop.rail_for("private"), state: "deleting")
      get change_request_path(change)
      expect(response.body).to include("private rail can&#39;t take web-1: being dropped.")
      post approve_change_request_path(change), params: { plan_hash: "x" * 64 }
      expect(change.reload.state).to eq("waiting_for_approval")
    end
  end

  it "says each step it is at, and where it stopped" do
    change = asked
    said = { nil => [ "Closing what no longer holds.", "Couldn't close what no longer holds for web-1", "web-1 is still on the protected rail. Some of what the move closes may be closed already." ],
             "closed" => [ "Moving web-1 to the private rail.", "Couldn't move web-1 to the private rail", "What the move closes is closed. web-1 may still be on the protected rail." ],
             "carded" => [ "Restarting web-1.", "Couldn't restart web-1", "web-1 is on the private rail, and not known to have restarted." ],
             "restarted" => [ "Waiting for its new address.", "web-1 has no new address", "web-1 is on the private rail and restarted, but isn't known to have an address there." ],
             "addressed" => [ "Updating its DNS name.", "Couldn't update web-1's DNS name", "web-1 has its new address. Its DNS name may still have the old one." ],
             "dns" => [ "Opening what is new, 10 minutes after its address changed.", "Couldn't open what is new for web-1", "web-1 runs on the private rail. What is new there may not be open yet." ] }
    change.update_columns(approved_plan_hash: "x" * 64, approved_head_sha: "b" * 40, approved_at: Time.current, approved_by_label: "operator@example.com", pr_number: 42)
    said.each do |step, (doing, failed, now)|
      change.update_columns(state: "applying", merge_sha: "c" * 40, merged_at: Time.current, move_step: step, failure: nil)
      expect(ChangePage.new(change.reload).progress).to eq(doing)
      change.update_columns(state: "failed", failure: "it stopped")
      get change_request_path(change)
      expect([ words("h1").first, response.body.include?(ERB::Util.html_escape(now)) ]).to eq([ failed, true ]), step.to_s
      expect(page.at_css("#resume_move")).to be_present
      expect(page.at_css("#abandon_move")).to be_nil
    end
    settings
    expect(words("#rail_move_state")).to eq([ "web-1 runs on the private rail, but what is new there may not be open yet. Details" ])
    change.update_columns(move_step: "carded")
    settings
    expect(words("#rail_move_state")).to eq([ "The move to the private rail stopped partway, and web-1 may be unreachable. Details" ])
    change.update_columns(state: "applied", move_step: "done", failure: nil)
    web.update!(ipv4: "10.29.192.3", rail: "private")
    get change_request_path(change)
    expect(words("#move_done p").first).to eq("Its new address is 10.29.192.3. Update anything that still uses the old one.")
    expect(response.body).not_to include("Tidy up")
  end

  it "makes one that failed again with the same rail" do
    change = asked
    change.update_columns(state: "failed", failure: "it stopped")
    settings
    expect(page.at_css("#rail_move_open")["href"]).to include("dialog=rail_move", "rail=private")
    get change_request_path(change)
    expect(response.body).to include("dialog=rail_move&amp;rail=private")
  end
end
