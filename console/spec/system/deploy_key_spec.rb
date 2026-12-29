require "rails_helper"
require "open3"

# A deploy key's pair, made in the browser (DEPLOY-KEY-INSTANCE): only its public half is sent, and what is downloaded is a key OpenSSH reads.
RSpec.describe "Making an instance's deploy key", type: :system do
  before do
    allow(Rails.configuration.x.console).to receive(:[]).and_call_original
    allow(Rails.configuration.x.console).to receive(:[]).with(:default_image).and_return({ label: "debian13", ovf_path: "/rails/storage/images/debian13.ova" })
    HostCapacity.create!(vcpus: 16, memory_gb: 64, disk_gb: 1000, set_by_label: "owner@example.com")
    size = InstanceType.create!(name: "S", vcpus: 1, memory_gb: 2, disk_gb: 40)
    new_tenant!("shop", interface_identifier: "opt9", root_written: true)
    cloudflare_checked!("example.net")
    vm_access!(:second)
    sign_in_in_browser
    @draft = InstanceDraft.create!(id: SecureRandom.uuid, operator: Operator.last, reached: 3, tried: %w[instance volumes services],
                                   form: { "family" => "debian13", "tenant" => "shop", "name" => "web-1", "dns_zone" => "example.net", "size" => size.id.to_s })
  end

  # Every request body the page sends, and each file it downloads or text it copies, kept by the page itself.
  def watched
    page.driver.browser.evaluate_on_new_document(<<~JS)
      window.sent = []; window.files = []; window.copied = []
      const fetched = window.fetch
      window.fetch = (...args) => { window.sent.push(String(args[1]?.body)); return fetched(...args) }
      const url = URL.createObjectURL
      URL.createObjectURL = (blob) => { blob.text().then((text) => window.files.push(text)); return url.call(URL, blob) }
      Object.defineProperty(navigator, "clipboard", { value: { writeText: async (text) => { if (window.refuses) throw new Error(); window.copied.push(text) } } })
    JS
  end

  def kept(name) = page.evaluate_script("window.#{name}")

  def openssh(*args, key)
    Dir.mktmpdir do |dir|
      File.write("#{dir}/key", key, perm: 0o600)
      out, status = Open3.capture2e("ssh-keygen", *args, "-f", "#{dir}/key")
      [ out.strip, status.success? ]
    end
  end

  def drafted = @draft.reload.form["deploy_key"]

  it "downloads a key OpenSSH reads, sends its public half alone, and then the request can be sent" do
    watched
    visit vm_request_step_path(@draft, "review")
    expect(page).to have_button("Request instance", disabled: true)
    click_on "Make and download"
    expect(page).to have_text("Downloaded as web-1-deploy-key")
    expect(page).to have_no_button("Make and download")
    expect(page).to have_text("Nothing is created until you approve it.").and have_no_text("Download the deploy key first")
    fingerprint = Integrations::InstanceAccess.fingerprint(drafted["public_key"])
    expect(page).to have_text(fingerprint.first(15))

    Timeout.timeout(5) { sleep 0.05 until kept("files").any? }
    file = kept("files").sole
    expect(file).to start_with("-----BEGIN OPENSSH PRIVATE KEY-----\n").and end_with("-----END OPENSSH PRIVATE KEY-----\n")
    expect(openssh("-y", "-P", "", file)).to eq([ "#{drafted['public_key']} web-1-deploy-key", true ])
    secret = file.lines[1..-2].map(&:strip)
    expect(kept("sent").sole).to include(drafted["public_key"], fingerprint)
    expect([ kept("sent").join, page.html, page.evaluate_script("JSON.stringify([ { ...localStorage }, { ...sessionStorage }, location.href, history.state ])") ].join).not_to include(*secret.last(2), "PRIVATE KEY")

    click_on "Copy"
    expect(page).to have_button("Copied")
    expect(kept("copied")).to eq([ file ])
    page.execute_script("window.refuses = true")
    expect(page).to have_button("Copy", wait: 5)
    click_on "Copy"
    expect(page).to have_button("Couldn't copy it")
    click_on "Download again"
    Timeout.timeout(5) { sleep 0.05 until kept("files").size == 2 }
    expect(kept("files").uniq).to eq([ file ])

    click_on "Request instance"
    expect(page).to have_text("Creating web-1")
    expect(ChangeRequest.sole.files.last["deploy_key"]).to include("name" => "web-1", "public_key" => drafted["public_key"])
  end

  it "replaces one that was made for the request before, and says why when it can't" do
    first = InstanceKey.made(public_key, actor: Operator.last, fingerprint: console_key)
    @draft.give_key!(first)
    visit vm_request_step_path(@draft, "review")
    click_on "Replace and download"
    expect(page).to have_text("Downloaded as web-1-deploy-key")
    expect(drafted["public_key"]).not_to eq(public_key)
    visit vm_request_step_path(@draft, "review")
    @draft.update_columns(form: @draft.form.merge("deploy_key" => first))
    click_on "Replace and download"
    expect(page).to have_css("[role=alert]", text: "The deploy key is another by now. Reload the page")
    expect(page).to have_no_text("Downloaded as")
    page.execute_script("window.fetch = async () => { throw new Error() }")
    click_on "Replace and download"
    expect(page).to have_css("[role=alert]", text: "Couldn't reach the console. Try again")
    page.execute_script("window.fetch = async () => new Response('<html>', { status: 500 })")
    click_on "Replace and download"
    expect(page).to have_css("[role=alert]", text: "It wasn't saved. Reload the page and try again")
  end

  it "takes a pasted public key, alone where the browser can't make one, and keeps a private one on the page" do
    visit vm_request_step_path(@draft, "review")
    expect(page).to have_button("Make and download")
    find("summary", text: "Paste a public key instead").click
    expect(page).to have_field("Public key")
    page.driver.browser.evaluate_on_new_document("crypto.subtle.generateKey = async () => { throw new Error() }")
    visit vm_request_step_path(@draft, "review")
    expect(page).to have_field("Public key")
    expect(page).to have_no_button("Make and download")
    page.execute_script("window.sent = 0; const real = window.fetch; window.fetch = (...given) => { window.sent += 1; return real(...given) }")
    # A one-line field takes a file's lines as one. PuTTY's form says "Private-Lines", not "PRIVATE KEY".
    [ VmAccessSupport.pair(:first).first, "PuTTY-User-Key-File-3: ssh-ed25519 Private-Lines: 1 AAAA" ].each do |private_key|
      fill_in "Public key", with: private_key
      click_on "Save"
      expect(page).to have_css("[role=alert]", text: "That's a private key. It wasn't kept.")
      expect(find_field("Public key").value).to eq("")
    end
    expect(page.evaluate_script("window.sent")).to eq(0) # the server would refuse it too, once it had been sent
    fill_in "Public key", with: public_key
    click_on "Save"
    expect(page).to have_text("Saved the deploy key")
    expect(page).to have_button("Request instance", disabled: false)
    expect(drafted).to include("public_key" => public_key, "pasted" => true)
  end

  it "asks for a public key when making one stops working" do
    visit vm_request_step_path(@draft, "review")
    expect(page).to have_button("Make and download")
    page.execute_script("crypto.subtle.exportKey = async () => { throw new Error() }")
    click_on "Make and download"
    expect(page).to have_css("[role=alert]", text: "This browser can't make a key. Paste a public key")
    expect(page).to have_field("Public key")
    expect(page).to have_no_button("Make and download")
  end

  describe "for an instance that is there" do
    let!(:web) { overview_vm!("web-1", "shop") }

    it "is made in its Settings, whose dialog stays with the key and leads to the approval" do
      watched
      visit instance_path(web, tab: "settings")
      click_on "Make and download"
      expect(page).to have_css("#deploy_key_dialog:modal")
      within("#deploy_key_dialog") { click_on "Make and download" }
      expect(page).to have_text("Downloaded as web-1-deploy-key")
      Timeout.timeout(5) { sleep 0.05 until kept("files").any? }
      change = ChangeRequest.sole
      expect(openssh("-y", "-P", "", kept("files").sole).first).to eq("#{change.instance_key['public_key']} web-1-deploy-key")
      within("#deploy_key_dialog") { expect(page).to have_no_button("Make and download").and have_no_link("Cancel") }
      click_on "Go to the approval"
      expect(page).to have_css("h1", text: "Add web-1's deploy key")
      expect(change).to have_attributes(kind: "deploy_key", state: "proposing")
    end

    it "is replaced there, by a pair that names the one it replaces" do
      web.update!(deploy_key: { "public_key" => public_key, "fingerprint" => console_key, "by" => "jane@example.com", "at" => "2026-12-28T15:30:00Z", "main_at" => "2026-12-28T16:00:00Z" }, ssh_keys: [ { "fingerprint" => console_key } ], ssh_keys_read_at: Time.current)
      visit instance_path(web, tab: "settings")
      click_on "Replace and download"
      within("#deploy_key_dialog:modal") { click_on "Replace and download" }
      expect(page).to have_text("Downloaded as web-1-deploy-key")
      click_on "Go to the approval"
      expect(page).to have_css("h1", text: "Replace web-1's deploy key")
      expect(ChangeRequest.sole.replaces_key).to eq(console_key)
    end

    it "leaves nothing of a key behind on the page it was made or typed on" do
      visit instance_path(web, tab: "settings", dialog: "deploy_key")
      find("summary", text: "Paste a public key instead").click
      fill_in "Public key", with: "typed"
      page.execute_script("window.dispatchEvent(new PageTransitionEvent('pagehide', { persisted: true }))")
      expect(find_field("Public key").value).to eq("")
      fill_in "Public key", with: public_key
      click_on "Add"
      expect(page).to have_css("h1", text: "Add web-1's deploy key")
      page.go_back
      expect(page).to have_text("Being added")
      expect(page).to have_no_css("#deploy_key_dialog")
      page.execute_script("window.stays = true; window.dispatchEvent(new PageTransitionEvent('pageshow', { persisted: true }))")
      expect(page).to have_css("#deploy_key")
    end
  end
end
