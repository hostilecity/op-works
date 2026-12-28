require "rails_helper"

# Why a run failed, from the lines as the tools print them (FAILURE-WHY). The first ones are real: names changed.
RSpec.describe Runs::Why do
  let(:operator) { Operator.create!(email: "operator@example.com", google_uid: "uid-1") }
  let!(:payments) { new_tenant!("payments", posture: "protected", root_written: true, interface_identifier: "opt8") }
  let!(:shop) { new_tenant!("shop", posture: "public", root_written: true, interface_identifier: "opt9") }
  before { StoredCatalog.record!(catalog: ServiceCatalog.new(Rails.root.join("..")), commit_sha: "a" * 40) }

  # A run that failed with these lines: "$ " and "Exited" are the worker's, the rest a tool's.
  def failed(lines, message:, root: "payments", type: "service_check", secrets: {}, **parameters)
    run = Run.create!(job_type: type, root:, parameters: { "tenant" => root, "instance" => "queue-1", **parameters.stringify_keys }.compact, state: "running", started_at: 1.minute.ago, **Run.starter_columns(operator))
    log = RunLog.new(run, secrets:)
    lines.each_line(chomp: true) { |line| line.match?(/\A(?:\$ |Exited with|Finished\.)/) ? log.console(line) : log.out(line) }
    log.console("Failed: #{message}")
    described_class.record!(run, message, log:)
    run.finish!("failed", reason: "exit_status")
    run
  end

  def terraform(output, **) = failed("$ terraform init -input=false\n#{output}\nExited with status 1.", message: "terraform exited with status 1", **{ instance: nil }.merge(**))

  def ansible(task, result, error: nil, host: "queue-1.example.net", message: "Ansible didn't finish on queue-1 (0 unreachable, 1 failed)", **)
    failed(<<~LOG, message:, **)
      $ ansible-playbook playbook.yml --limit queue-1.example.net --extra-vars @/x.json
      PLAY [postgres] ****************************************************************
      TASK [#{task}] ******************************************
      #{"[ERROR]: Task failed: Module failed: #{error}\nOrigin: /rails/storage/runs/1/repo/ansible/roles/postgres/tasks/main.yml:185:7\n" if error}fatal: [#{host}]: FAILED! => #{result.is_a?(String) ? result : result.to_json}
      PLAY RECAP *********************************************************************
      queue-1.example.net        : ok=12   changed=0    unreachable=0    failed=1    skipped=3    rescued=0    ignored=0
      Exited with status 2.
    LOG
  end

  REGISTRY = <<~OUT.freeze
    Initializing the backend...
    Initializing provider plugins...

    Error: Failed to query available provider packages

    Could not retrieve the list of available versions for provider
    hashicorp/vsphere: could not connect to registry.terraform.io: failed to
    request discovery document: GET
    https://registry.terraform.io/.well-known/terraform.json giving up after 4
    attempt(s): Get "https://registry.terraform.io/.well-known/terraform.json":
    net/http: request canceled while waiting for connection (Client.Timeout
    exceeded while awaiting headers)

    To see which modules are currently depending on hashicorp/vsphere and what
    versions are specified, run the following command:
        terraform providers
  OUT

  describe "what really happened before" do
    it "says that the console can't reach Terraform's registry" do
      run = terraform(REGISTRY)
      expect(run.why).to have_attributes(sentence: "The console can't reach registry.terraform.io.", tool: "Terraform", kind: "unreachable", instance: nil)
      expect(run.why.next_step.to_s).to eq("Try again in a few minutes.")
      expect(run.why.next_step(again: "make it again").to_s).to eq("Make it again in a few minutes.")
      expect(run.why.quote).to start_with("could not connect to registry.terraform.io: failed to request discovery document: GET https://registry.terraform.io/… giving up")
      expect(run.why.quote.length).to be <= 300
      expect(run.log_lines.find_by(position: run.why.line).text).to eq("Error: Failed to query available provider packages")
    end

    it "names the step a cause it doesn't know stopped at, and quotes only a harmless message of a no_log task" do
      hidden = '{"censored": "the output has been hidden due to the fact that \'no_log: true\' was specified for this result", "changed": false}'
      why = ansible("postgres : Write password file", hidden, error: "Destination directory /opt/postgres does not exist").why
      expect(why).to have_attributes(sentence: "PostgreSQL stopped at “Write password file”.", next_step: nil, quote: "Destination directory /opt/postgres does not exist", hidden?: false, role: "postgres")
      why = ansible("postgres : Set the password", hidden, error: "the server said: hunter2hunter2 is too weak").why
      expect(why).to have_attributes(sentence: "PostgreSQL stopped at “Set the password”.", quote: nil, hidden?: true)
      expect(why.run.cause.to_s).not_to include("hunter2")
    end

    it "sends whoever can't reach Docker Hub from a closed tenant to its rules, and from an open one to wait" do
      output = { "changed" => false, "msg" => "non-zero return code", "rc" => 1, "stdout" => "",
                 "stderr" => "postgres Pulling\nfailed to copy: httpReadSeeker: failed open: failed to do request: Get \"https://production.cloudfront.docker.com/registry-v2/blobs/data?Expires=1&Signature=abcDEF123&Key-Pair-Id=K1\": dial tcp 192.0.2.7:443: i/o timeout\nexit" }
      why = ansible("postgres : Stack deploy", output).why
      expect(why).to have_attributes(kind: "blocked", sentence: "queue-1 can't reach production.cloudfront.docker.com.", host: "production.cloudfront.docker.com", role: "postgres", instance: "queue-1")
      expect(why.next_step.to_h).to eq(before: "", link: "Check that payments allows it", after: ", then try again.")
      expect(why.quote).to eq('Get "https://production.cloudfront.docker.com/…": dial tcp 192.0.2.7:443: i/o timeout')
      why = ansible("postgres : Stack deploy", output, root: "shop").why
      expect(why).to have_attributes(kind: "unreachable", sentence: "queue-1 can't reach production.cloudfront.docker.com.")
      expect(why.next_step.to_s).to eq("Try again in a few minutes.")
    end

    it "says whose disk is full" do
      why = ansible("docker : Install Docker", { "msg" => "E: You don't have enough free space in /var/cache/apt/archives/.", "changed" => false }).why
      expect([ why.sentence, why.next_step.to_s ]).to eq([ "queue-1's disk is full.", "Grow its disk, then try again." ])
      why = terraform("Error: Failed to install provider\n\nError while installing: write /x: no space left on device").why
      expect([ why.sentence, why.next_step.to_s, why.next_step.link ]).to eq([ "The console's disk is full.", "Free some space on it, then try again.", nil ])
    end

    it "keeps Runs::Reach's words when Ansible never got in" do
      why = failed(<<~LOG, message: "The restore test didn't finish: 1 unreachable, 0 failed.").why
        $ ansible-playbook restore_test.yml --limit queue-1.example.net
        fatal: [queue-1.example.net]: UNREACHABLE! => {"changed": false, "msg": "Failed to connect to the host via ssh: jane@queue-1: Permission denied (publickey).", "unreachable": true}
        queue-1.example.net        : ok=0    changed=0    unreachable=1    failed=0    skipped=0    rescued=0    ignored=0
        Exited with status 4.
      LOG
      expect(why.sentence).to start_with("Can't sign in to queue-1: it doesn't have the console's SSH key")
      expect(why.guide).to eq(Runs::Reach::GUIDE)
    end
  end

  describe "the other causes" do
    it "knows Terraform's: a lock, names that are taken, a refused sign-in, and a wait" do
      lock = "Error: Error acquiring the state lock\n\nError message: writing \"gs://x/default.tflock\" failed\nLock Info:\n  Who: root@worker"
      expect(terraform(lock, root: "shop").why).to have_attributes(sentence: "Something else is changing shop.")
      Run.create!(job_type: "plan", root: "shop", parameters: { "root" => "shop" }, state: "running", **Run.starter_columns(operator))
      expect(terraform(lock, root: "shop").why).to have_attributes(sentence: "Another change to shop is still under way.")

      record = <<~OUT
        ╷
        │ Error: failed to create DNS record: An identical record already exists. (81058)
        │
        │   with module.web-3.cloudflare_record.this[0],
        │   on ../../modules/vm/main.tf line 210, in resource "cloudflare_record" "this":
        │  210: resource "cloudflare_record" "this" {
        ╵
      OUT
      expect(terraform(record).why).to have_attributes(sentence: "A DNS record it needs is there already.", quote: "failed to create DNS record: An identical record already exists. (81058)")
      expect(terraform("Error: error creating virtual machine: The name 'web-3' already exists.").why).to have_attributes(sentence: "web-3 already exists on the host.")

      { "Error: Authentication error (10000)\n\n  with module.web-3.cloudflare_record.this[0]," => [ "Cloudflare", "cloudflare" ], "Error: error setting up client: ServerFaultCode: Cannot complete login due to an incorrect user name or password." => [ "The ESXi host", "vsphere" ],
        "Error: Failed to get existing workspaces: querying Cloud Storage failed: Get \"https://storage.googleapis.com/x\": oauth2: cannot fetch token: 400 Bad Request" => [ "Google", "state_bucket" ] }.each do |output, (who, key)|
        why = terraform(output).why
        expect([ why.sentence, why.integration, why.next_step.to_s ]).to eq([ "#{who} refused the console's sign-in.", key, "Check it in Integrations, then try again." ])
      end
      expect(terraform("Error: timeout waiting for an available IP address\n\n  with module.web-3.vsphere_virtual_machine.this,\n").why.sentence).to eq("web-3 took too long.")
      expect(terraform("Error: insufficient disk space on datastore 'main'").why.sentence).to eq("The host has no room left on its datastore.")
    end

    it "names what Terraform stopped at when it doesn't know why, and the first cause it knows among several errors" do
      expect(terraform("Error: error reconfiguring virtual machine: something new\n\n  with module.web-3.vsphere_virtual_machine.this,\n  on x.tf line 1").why)
        .to have_attributes(sentence: "It stopped at web-3.", next_step: nil, quote: "error reconfiguring virtual machine: something new")
      expect(terraform("Error: something new").why).to have_attributes(sentence: "It stopped on an error.", quote: "something new")
      two = "Error: something new\n\nError: error: Post \"https://esxi.example.net/sdk\": dial tcp 192.0.2.4:443: connect: no route to host\n"
      expect(terraform(two).why.sentence).to eq("The console can't reach esxi.example.net.")
    end

    it "knows a name DNS doesn't have, updates that hold the packages, and a wait that ran out" do
      apt = { "msg" => "Failed to update apt cache: W:Failed to fetch https://download.docker.com/linux/debian/dists/trixie/InRelease  Temporary failure resolving 'download.docker.com'" }
      expect(ansible("docker : Update apt", apt).why).to have_attributes(sentence: "queue-1 can't find download.docker.com.")
      lock = { "msg" => "'/usr/bin/apt-get install docker-ce' failed: E: Could not get lock /var/lib/dpkg/lock-frontend. It is held by process 812 (unattended-upgr)" }
      expect(ansible("docker : Install Docker", lock).why).to have_attributes(sentence: "queue-1 is installing updates.")
      expect(ansible("postgres : Wait for the port", { "msg" => "Timeout when waiting for 127.0.0.1:5432", "elapsed" => 120 }).why).to have_attributes(sentence: "PostgreSQL took too long at “Wait for the port”.")
    end

    it "names each kind of thing that Terraform makes" do
      { "module.web-3.vsphere_virtual_disk.data" => "a volume", "module.web-3.cloudflare_record.this[0]" => "web-3's DNS record", "cloudflare_record.apex" => "a DNS record", "module.tunnel.cloudflare_zero_trust_tunnel_cloudflared.this" => "the tunnel",
        "cloudflare_zero_trust_access_application.shop" => "its sign-in page", "module.access_tenant_shop.opnsense_firewall_filter.out[\"e1a2b3c\"]" => "a firewall rule", "vsphere_host_port_group.shop" => "the tenant's network" }.each do |address, what|
        expect(terraform("Error: something new\n\n  with #{address},\n  on x.tf line 1").why.sentence).to eq("It stopped at #{what}."), address
      end
      expect(terraform("Error: something new\n\n  with random_id.x,\n").why.sentence).to eq("It stopped on an error.")
    end

    it "says what a playbook that never got to a task complained of" do
      run = failed("$ ansible-playbook playbook.yml --limit queue-1.example.net\n[ERROR]: Failed to parse inventory: write failed: No space left on device\nOrigin: x\nExited with status 4.", message: "ansible-playbook exited with status 4")
      expect(run.why).to have_attributes(sentence: "The console's disk is full.", quote: "Failed to parse inventory: write failed: No space left on device")
      run = failed("$ ansible-playbook playbook.yml --limit queue-1.example.net\n[ERROR]: something new\nExited with status 4.", message: "ansible-playbook exited with status 4")
      expect(run.why).to have_attributes(sentence: "It stopped on an error.", quote: "something new")
    end

    it "names a step without its service when the catalog doesn't have it, or can't be read" do
      expect(ansible("hostname : Set it", { "msg" => "something new" }).why.sentence).to eq("It stopped at “Set it”.")
      allow(StoredCatalog).to receive(:catalog).and_raise(ServiceCatalog::Invalid)
      expect(ansible("docker : Set it", { "msg" => "something new" }).why.sentence).to eq("It stopped at “Set it”.")
    end

    it "reads the item that failed in a loop, a result on several lines, and one that was cut" do
      items = "fatal"
      lines = <<~LOG
        $ ansible-playbook playbook.yml --limit queue-1.example.net
        TASK [docker : Download the packages] ***
        failed: [queue-1.example.net] (item=a) => {"changed": false, "item": "a", "url": "https://download.docker.com/x", "msg": "Request failed: <urlopen error timed out>"}
        #{items}: [queue-1.example.net]: FAILED! => {"msg": "One or more items failed"}
        Exited with status 2.
      LOG
      expect(failed(lines, message: "ansible-playbook exited with status 2").why.sentence).to eq("queue-1 can't reach download.docker.com.")
      several = "{\n    \"changed\": false,\n    \"msg\": \"No space left on device\"\n}"
      expect(ansible("docker : Copy", several).why.sentence).to eq("queue-1's disk is full.")
      expect(ansible("docker : Copy", '{"changed": false, "msg": "No space left on device", "stdout": "cut he').why.sentence).to eq("queue-1's disk is full.")
    end

    it "blames the console for a task that ran there, and nobody for an address that isn't a host's name" do
      expect(ansible("docker : Ask", { "msg" => "Request failed: <urlopen error timed out>", "url" => "https://api.example.org/x" }, host: "queue-1.example.net -> localhost").why.sentence).to eq("The console can't reach api.example.org.")
      expect(ansible("docker : Ask", { "msg" => "dial tcp 192.0.2.4:443: i/o timeout" }).why.sentence).to eq("Docker stopped at “Ask”.")
      expect(ansible("docker : Ask", { "msg" => "failed to connect to queue-1.example.net port 80" }).why.sentence).to eq("Docker stopped at “Ask”.")
      expect(ansible("docker : Ask", { "msg" => "HTTP Error 403: Forbidden", "url" => "https://download.docker.com/x" }).why.sentence).to eq("Docker stopped at “Ask”.")
    end

    it "takes only the command that failed: a wait that was tried again and worked is no cause" do
      run = failed(<<~LOG, message: "terraform exited with status 1", instance: nil)
        $ terraform init -input=false
        Error: could not connect to registry.terraform.io
        Exited with status 1.
        $ terraform init -input=false
        Finished.
        $ terraform apply plan.tfplan
        Error: something new
        Exited with status 1.
        $ git push
        Finished.
      LOG
      expect(run.why).to have_attributes(sentence: "It stopped on an error.", quote: "something new")
    end

    it "reads other tools' last error" do
      run = failed("$ git clone https://github.com/example-org/infra\nCloning into 'repo'...\nfatal: unable to access 'https://github.com/example-org/infra/': Failed to connect to github.com port 443 after 130 ms: Could not connect to server\nExited with status 128.",
                   message: "git clone exited with status 128")
      expect(run.why).to have_attributes(sentence: "The console can't reach github.com.", tool: "Git", quote: start_with("fatal: unable to access 'https://github.com/…': Failed to connect").or(start_with("Failed to connect")))
    end
  end

  it "leaves alone what the console said itself, an older run, and a run whose log has nothing" do
    expect(failed("$ terraform plan\nError: x\nExited with status 1.", message: "the plan would destroy db-1, which is protected").why).to be_nil
    expect(failed("", message: "terraform exited with status 1").why).to be_nil
    expect(terraform("no error here").why).to be_nil
    old = Run.create!(job_type: "plan", root: "shop", parameters: {}, state: "failed", failure_reason: "exit_status", **Run.starter_columns(operator))
    expect([ old.why, old.failed_because ]).to eq([ nil, "A command exited with an error" ])
  end

  it "never stops a run from ending" do
    allow(Runs::Why::Finder).to receive(:new).and_raise("no")
    expect(Rails.error).to receive(:report)
    run = terraform(REGISTRY)
    expect([ run.state, run.why ]).to eq([ "failed", nil ])
  end

  it "keeps what was said besides how the tool ended" do
    { "The restore didn't finish: 0 unreachable, 1 failed; the new database x was dropped." => "The restore didn't finish; the new database x was dropped.",
      "couldn't unmount data on db-1: 0 unreachable, 1 failed: nothing was merged or applied. Read the log, then try again" => "couldn't unmount data on db-1: nothing was merged or applied.",
      "main couldn't be planned (terraform plan exited with status 1): nothing was merged" => "main couldn't be planned: nothing was merged",
      "Ansible didn't finish on edge-1 (0 unreachable, 1 failed). Nothing was merged" => "Ansible didn't finish on edge-1. Nothing was merged",
      "The upgrade didn't finish: 0 unreachable, 1 failed: the log says why." => nil, "Ansible didn't finish installing web's services: 0 unreachable, 0 failed, exit status 2" => nil,
      "terraform exited with status 1" => nil, "It didn't finish on db-1." => nil }.each { |said, rest| expect(described_class.rest(said)).to eq(rest), said }
  end

  describe "a secret in the log" do
    def quoted(said, **) = ansible("postgres : Log in", { "msg" => said }, **).why

    it "is in neither the quote nor what is kept: one the run was given, and ones it wasn't" do
      given = { "DB_PASSWORD" => "correct-horse-battery" }
      { "login failed for app with correct-horse-battery" => "login failed for app with [DB_PASSWORD]", "GET https://user:pa55word@example.org/x?t=abc#frag failed" => "GET https://example.org/… failed",
        "could not log in: password=s3cr3tvalue" => "could not log in: (…)", "failed: password=s3cr3tvalue rejected" => nil, "failed: Authorization: Bearer abc.def.ghi" => nil }.each do |said, shown|
        why = quoted(said, secrets: given)
        expect(why.quote).to eq(shown), said
        expect(why.run.cause.to_s).not_to match(/correct-horse|s3cr3t|pa55word|abc/)
      end
    end

    it "is masked in what the worker says, which is kept too" do
      message = "copy failed for correct-horse (terraform exited with status 1)"
      why = failed("$ terraform apply\nError: something new\nExited with status 1.", message:, secrets: { "KEY_NAME" => "correct-horse" }).why
      expect(why.sentence).to eq("Copy failed for [KEY_NAME].")
      expect(why.run.cause.to_s).not_to include("correct-horse")
    end

    it "isn't put together again from two lines that a tool wrapped it over" do
      secrets = { "DB_PASSWORD" => "correct horse battery staple" }
      run = terraform("│ Error: login failed for correct horse\n│ battery staple\n│\n│   with module.web-3.vsphere_virtual_machine.this,", secrets:)
      expect(run.why).to have_attributes(sentence: "It stopped at web-3.", quote: nil)
      expect(terraform("Error: login failed for some\nother reason", secrets:).why.quote).to eq("login failed for some other reason")
    end

    it "is in no name either" do
      run = terraform("Error: could not connect to inner.exam\nple.org\n\nand inner.example.org", secrets: { "HOST_NAME" => "inner.example.org" })
      expect(run.why.sentence).to eq("It stopped on an error.")
      allow_any_instance_of(RunLog).to receive(:mask) { |_, text| text }
      allow_any_instance_of(RunLog::Masker).to receive(:call) { |_, text| text }
      run = terraform("Error: could not connect to inner.example.org", secrets: { "HOST_NAME" => "inner.example.org" })
      expect(run.why).to have_attributes(sentence: "It stopped on an error.", quote: nil)
      expect(run.cause.to_s).not_to include("inner")
    end
  end

  describe "which line it goes by" do
    it "never takes one that was tried again, an earlier one, or what the program printed otherwise" do
      late = 'Get "https://registry-1.docker.io/v2/": dial tcp 192.0.2.7:443: i/o timeout'
      taken = "Error response from daemon: driver failed programming external connectivity: Bind for 0.0.0.0:5432 failed: port is already allocated"
      [ "#{late}\n#{taken}", "#{late}, retrying in 5 seconds\n#{taken}", "#{late}\nPulled\n#{taken}\n" ].each do |stderr|
        why = ansible("postgres : Stack deploy", { "msg" => "non-zero return code", "stderr" => stderr, "stdout" => late }).why
        expect(why).to have_attributes(sentence: "PostgreSQL stopped at “Stack deploy”.", quote: taken)
      end
      why = ansible("postgres : Stack deploy", { "msg" => "non-zero return code", "stderr" => "#{late}, retrying", "stdout" => late }).why
      expect(why).to have_attributes(sentence: "PostgreSQL stopped at “Stack deploy”.", quote: nil)
      why = ansible("postgres : Stack deploy", { "msg" => "non-zero return code", "stderr" => "", "stdout" => late }).why
      expect(why).to have_attributes(sentence: "PostgreSQL stopped at “Stack deploy”.", quote: nil)
      why = ansible("postgres : Stack deploy", { "msg" => "the port is taken: failed", "stderr" => late }).why
      expect(why).to have_attributes(sentence: "PostgreSQL stopped at “Stack deploy”.", quote: "the port is taken: failed")
    end
  end

  it "names the host that was asked for, never one from what a link asks" do
    at = ->(msg) { ansible("docker : Get it", { "msg" => msg }).why }
    expect(at.('Get "https://auth.docker.io/token?scope=repository%3Alibrary&service=registry.docker.io": dial tcp 192.0.2.7:443: i/o timeout').host).to eq("auth.docker.io")
    why = at.('Get "https://api.example.org/x?key=s3cr3t.example.com": dial tcp 192.0.2.7:443: i/o timeout')
    expect([ why.host, why.run.cause.to_s.include?("s3cr3t") ]).to eq([ "api.example.org", false ])
    expect(at.("Failed to fetch http://deb.debian.org/debian/pool/x.deb  Could not connect to mirror.example.net:80 (192.0.2.7), connection timed out").host).to eq("deb.debian.org")
    why = ansible("docker : Get it", { "msg" => "Request failed: <urlopen error timed out>", "url" => "https://user:pw@files.example.org/x?to=other.example.com" }).why
    expect(why.host).to eq("files.example.org")
  end

  it "finds a cause in any line of a module's own message, but for one that was tried again" do
    apt = "'/usr/bin/apt-get install docker-ce' failed: E: Failed to fetch https://download.docker.com/x.deb  Connection timed out\nE: Unable to fetch some archives, maybe run apt-get update?"
    expect(ansible("docker : Install", { "msg" => apt }).why).to have_attributes(sentence: "queue-1 can't reach download.docker.com.", quote: include("Connection timed out"))
    full = "dpkg: error processing archive x.deb (--unpack):\n cannot copy extracted data: failed to write (No space left on device)\nE: Sub-process /usr/bin/dpkg returned an error code (1)"
    expect(ansible("docker : Install", { "msg" => full }).why).to have_attributes(sentence: "queue-1's disk is full.", quote: "cannot copy extracted data: failed to write (No space left on device)")
    expect(ansible("docker : Install", { "msg" => "https://download.docker.com/x: timed out, retrying\nthe package is broken" }).why).to have_attributes(sentence: "Docker stopped at “Install”.", quote: "the package is broken")
  end

  it "takes nothing that the message's own lines got over, nor a warning" do
    { "could not connect to a.example.org\nretrying in 5 seconds\npulled\nthe checksum is wrong" => "the checksum is wrong",
      "W: Failed to fetch http://mirror.example.org/x  Connection timed out\nE: Package 'x' has no installation candidate" => "E: Package 'x' has no installation candidate",
      "could not connect to a.example.org\nusing b.example.org instead\nunpack failed: bad archive" => "unpack failed: bad archive",
      "could not connect to a.example.org\nthe checksum is wrong" => "the checksum is wrong" }.each do |msg, quote|
      expect(ansible("docker : Get it", { "msg" => msg }).why).to have_attributes(sentence: "Docker stopped at “Get it”.", quote:), msg
      stderr = ansible("docker : Get it", { "msg" => "non-zero return code", "stderr" => msg.sub("checksum is wrong", "checksum is invalid") }).why
      expect(stderr.sentence).to eq("Docker stopped at “Get it”."), msg
    end
    expect(ansible("docker : Get it", { "msg" => "E: Unable to fetch some archives" }).why).to have_attributes(sentence: "Docker stopped at “Get it”.", quote: "E: Unable to fetch some archives")
  end

  it "knows a mirror that apt can't reach or find, though apt ends with what it did instead" do
    ended = "Some index files failed to download. They have been ignored, or old ones used instead."
    url = "https://download.docker.com/linux/debian/dists/trixie/InRelease"
    { "Could not connect to download.docker.com:443 (192.0.2.7), connection timed out" => "queue-1 can't reach download.docker.com.", "Temporary failure resolving 'download.docker.com'" => "queue-1 can't find download.docker.com." }.each do |why, sentence|
      [ { "msg" => "Failed to update apt cache: W:Failed to fetch #{url}  #{why}, W:#{ended}" }, { "msg" => "Failed to update apt cache: E:Failed to fetch #{url}  #{why}, E:#{ended}" },
        *%w[E W].map { |mark| { "msg" => "non-zero return code", "stderr" => "#{mark}: Failed to fetch #{url}  #{why}\n#{mark}: #{ended}" } } ].each do |result|
        found = ansible("docker : Update apt", result).why
        expect(found).to have_attributes(sentence:, quote: include(why[/timed out|Temporary failure/])), result.to_s
      end
    end
    expect(ansible("docker : Get it", { "msg" => "could not connect to a.example.org: Connection timed out. Please try again later." }).why.host).to eq("a.example.org")
  end

  it "says which mirror a new instance's package lists couldn't come from, and that something else reads them" do
    apt = "E: The repository 'http://deb.debian.org/debian trixie Release' does not have a Release file.\nFailed to fetch http://deb.debian.org/debian trixie Release  "
    { "Cannot initiate the connection to deb.debian.org:80 (192.0.2.7). - connect (101: Network is unreachable)" => "queue-1 can't reach deb.debian.org.",
      "404  Not Found [IP: 192.0.2.7 80]" => "deb.debian.org doesn't have what queue-1 asked for." }.each do |why, sentence|
      found = ansible("package_lists : Stop where a package list couldn't be read", { "msg" => apt + why }).why
      expect(found).to have_attributes(sentence:, quote: include(why[/unreachable|404/])), why
    end
    lock = "E: Could not get lock /var/lib/apt/lists/lock. It is held by process 812 (apt-get)\nE: Unable to lock directory /var/lib/apt/lists/"
    expect(ansible("package_lists : Read the package lists", { "msg" => "non-zero return code", "attempts" => 30, "stderr" => lock }).why.sentence).to eq("queue-1 is installing updates.")
  end

  it "names no host of a link that is only advice" do
    { "See https://docs.example.org/help: could not connect to db.example.org" => "db.example.org", "could not connect to db.example.org, see https://docs.example.org/help" => "db.example.org", "See https://docs.example.org/help: connection timed out" => nil }.each do |msg, host|
      expect(ansible("docker : Get it", { "msg" => msg }).why.host).to eq(host), msg
    end
  end

  it "skips a failure that the play ignored" do
    lines = <<~LOG
      $ ansible-playbook playbook.yml --limit queue-1.example.net
      TASK [docker : Install] ***
      fatal: [queue-1.example.net]: FAILED! => {"msg": "No space left on device"}
      TASK [github_runner : Look] ***
      fatal: [queue-1.example.net]: FAILED! => {"msg": "something else"}
      ...ignoring
      Exited with status 2.
    LOG
    expect(failed(lines, message: "ansible-playbook exited with status 2").why.sentence).to eq("queue-1's disk is full.")
  end

  it "knows Packer's wait" do
    run = failed("$ packer build .\n==> vsphere-iso.debian: Waiting for SSH\nBuild 'vsphere-iso.debian' errored after 45 minutes: Timeout waiting for SSH.\n==> Some builds didn't complete successfully and had errors:\nExited with status 1.", message: "packer build exited with status 1")
    expect(run.why).to have_attributes(sentence: "It took too long.", tool: "Packer")
  end

  it "is quick on an error of many long lines" do
    [ "a", "a.b-", "https://", "lookup ", "cloudflare" ].each do |part|
      line = part * (3_900 / part.length)
      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      terraform("Error: could not connect to z\n#{([ line ] * 400).join("\n")}").why&.quote
      ansible("docker : Get it", { "msg" => ([ line ] * 400).join("\n") }).why&.quote
      expect(Process.clock_gettime(Process::CLOCK_MONOTONIC) - started).to be < 4, part
    end
  end

  it "has no quote, and breaks nothing, when that can't be read" do
    why = terraform(REGISTRY).why
    allow(Runs::LogQuote).to receive(:safe).and_raise(Regexp::TimeoutError)
    expect(why.quote).to be_nil
    why = terraform(REGISTRY).why
    allow(Runs::Why::Finder).to receive(:quote).and_raise("no")
    expect(why.quote).to be_nil
    expect(described_class.record!(why.run, "terraform exited with status 1", log: nil)).to be_nil
  end
end
