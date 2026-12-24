require "rails_helper"

# The Docker tab (SERVICE-TABS-DOCKER; mockups services-v3-docker*.html).
RSpec.describe "Docker tab", :signed_in, type: :request do
  let!(:web) { docker_instance! }

  before { docker_access! }

  def tab(**options) = get(instance_path(web, tab: "docker", **options)).then { Nokogiri::HTML(response.body) }

  def words(node) = node&.text&.squish

  def dump(name) = ENV["RUN_DUMPS"] && File.write(File.join(ENV["RUN_DUMPS"], "#{name}.html"), response.body)

  def run!(job_type, state: "queued", actor: operator, **columns)
    Runs.start!(job_type:, parameters: { tenant: "legacy/fleet", instance: "web-1", **columns.delete(:parameters).to_h }, actor:).tap { _1.update_columns(state:, **columns) }
  end

  it "has a line for each container with its state, what is wrong, Logs and Restart, then the disk and the version" do
    docker_read!
    page = tab
    dump("docker-tab")
    rows = page.css(".c-dk").map { |row| [ words(row.at_css("strong")), words(row.at_css(".stt")), row.css(".act a").map(&:text) ] }
    expect(page.css(".c-dk .ico").map { _1["class"].split.last }).to eq(%w[grn grn grn amb gry]) # its state; the words say it too
    expect(page.at_css("#container_postgres_details.hit")["href"]).to eq(instance_path(web, tab: "docker", dialog: "container", container: "postgres"))
    expect(rows).to eq([ [ "postgres", "Healthy Up 2 days", %w[Logs Restart] ], [ "shop-web-4f1c2a9", "Healthy Up 2 days", %w[Logs Restart] ], [ "shop-job-4f1c2a9", "Running Up 2 days", %w[Logs Restart] ],
                         [ "kamal-proxy", "Running Up 2 days", %w[Logs Restart] ], [ "shop-web-9b0e771", "Stopped 2 days ago", %w[Logs] ] ])
    expect(page.css(".c-dk .why").map { words(_1) }).to eq([ "It can't look up names. Restart it to fix that." ])
    expect(words(page.at_css("#docker_head"))).to eq("Containers 4 running, 1 stopped Restart all")
    expect(words(page.at_css(".docker-key"))).to eq("Images 6.8 GBBuild cache 2.3 GBVolumes 1.9 GBContainers 200 MB")
    expect(words(page.at_css("#docker_free"))).to eq("Unused images 4.1 GB in 9 images Remove unused images")
    expect(words(page.at_css("section[aria-labelledby=about_heading]"))).to eq("Docker 28.5.1 Remove")
  end

  it "says what a container in trouble does" do
    docker_read!(containers: [ docker_container("postgres", kind: "postgres", health: "unhealthy"), docker_container("shop-web", state: "restarting", restarts: 14) ])
    page = tab
    dump("docker-trouble")
    expect(page.css(".c-dk").map { words(_1) }).to eq([ "postgres PostgreSQL Unhealthy Up 2 days Logs Restart Its health check is failing.", "shop-web App Restarting Logs Restart It keeps stopping. It has restarted 14 times." ])
    expect(words(page.at_css("#docker_head"))).to include("1 running, 1 restarting")
  end

  it "says when it wasn't read, couldn't be, or Docker is down" do
    expect(words(tab.at_css("#docker_asof"))).to eq("Not read yet Refresh")
    docker_read!
    DockerRead.sole.update_columns(state: "unreachable", found_at: Time.current.utc.beginning_of_day)
    page = tab
    expect(words(page.at_css("#docker_read_line"))).to eq("web-1 can't be reached. This is from today 00:00 UTC. Check again")
    expect(page.css(".c-dk").size).to eq(5)
    DockerRead.sole.update_columns(state: "down")
    page = tab
    expect(words(page.at_css("#docker_read_line"))).to eq("Docker isn't running on web-1. Restart Docker")
    expect(page.css(".c-dk")).to be_empty
  end

  it "keeps Docker while something on main needs it" do
    InstanceService.sole.update!(services: { "docker" => {}, "postgres" => {} })
    docker_read!
    expect(words(tab.at_css("#docker_kept"))).to eq("Can't remove: PostgreSQL needs it")
  end

  describe "restart" do
    before { docker_read! }

    it "names what goes down, and starts one run for all or for one" do
      dialog = tab(dialog: "restart").at_css("#docker_dialog")
      expect(words(dialog.at_css("h2"))).to eq("Restart 4 containers on web-1?")
      expect(dialog.css("li").map(&:text)).to eq(%w[postgres shop-web-4f1c2a9 shop-job-4f1c2a9 kamal-proxy])
      expect { post restart_services_instance_path(web) }.to change(Run, :count).by(1)
      expect(response).to redirect_to(instance_path(web, tab: "docker"))
      expect(Run.last).to have_attributes(job_type: "services_restart", parameters: { "tenant" => "legacy/fleet", "instance" => "web-1" }, started_by_label: operator.email)
      expect { post restart_services_instance_path(web), params: { container: "postgres" } }.not_to change(Run, :count) # one at a time
      page = tab
      expect(words(page.at_css("#docker_restart_line"))).to eq("Restarting 4 containers… Details")
      expect(page.css(".c-dk .act a").map(&:text).uniq).to eq([ "Logs" ])
      expect(tab(dialog: "restart").at_css("#docker_dialog")).to be_nil
    end

    it "restarts the one named, if it is there" do
      expect(words(tab(dialog: "restart", container: "kamal-proxy").at_css(".svc-db"))).to eq("Every app on web-1 is unreachable until it's back, and open connections drop.")
      expect(words(tab(dialog: "restart", container: "postgres").at_css(".svc-db"))).to eq("It is down until it's back.")
      post restart_services_instance_path(web), params: { container: "postgres" }
      expect(Run.last.parameters).to include("container" => "postgres")
      Run.delete_all
      [ "gone", "a b; reboot", "--all" ].each { |name| expect { post restart_services_instance_path(web), params: { container: name } }.not_to change(Run, :count) }
      expect(flash[:alert]).to eq("That container isn't on web-1 now.")
    end

    it "never starts one that is stopped, but by Retry of the restart that left it so" do
      ask = -> { post(restart_services_instance_path(web), params: { container: "shop-web-9b0e771" }) }
      expect(tab(dialog: "restart", container: "shop-web-9b0e771").at_css("#docker_dialog")).to be_nil
      expect { ask.call }.not_to change(Run, :count)
      expect(flash[:alert]).to eq("shop-web-9b0e771 isn't running: a restart would start it.")

      failed = run!("services_restart", state: "failed", failure_reason: "check_failed", summary: "web-1 can't be reached. Nothing was restarted.", finished_at: Time.current, parameters: { container: "shop-web-9b0e771" })
      played = -> { failed.log_lines.create!(position: 1, stream: "console", text: "$ ansible-playbook services_restart.yml --limit web-1.example.net") }
      played.call
      expect { ask.call }.not_to change(Run, :count) # that one touched nothing
      failed.update_columns(summary: "shop-web-9b0e771 didn't start again.")
      expect(words(tab(dialog: "restart", container: "shop-web-9b0e771").at_css("#docker_dialog h2"))).to eq("Restart shop-web-9b0e771?")
      expect(tab(dialog: "restart", container: "shop-web-other").at_css("#docker_dialog")).to be_nil
      docker_read!(containers: [ docker_container("shop-web-9b0e771", state: "exited", replaced: true) ]) # a deploy since
      expect { ask.call }.not_to change(Run, :count)
      expect(tab(dialog: "restart", container: "shop-web-9b0e771").at_css("#docker_dialog")).to be_nil
      docker_read!
      expect { ask.call }.to change(Run, :count).by(1)
    end

    it "says what won't come back, and that a GitHub job is waited for" do
      docker_read!(containers: [ docker_container("postgres"), docker_container("import-1", long_lived: false, starts_itself: false) ])
      RunnerRead.record!(tenant: "legacy/fleet", name: "web-1", run: nil, state: "busy", vm: { "runners" => [] })
      dialog = tab(dialog: "restart").at_css("#docker_dialog")
      expect(words(dialog.at_css("#docker_left"))).to eq("import-1 stops too, and doesn't start again by itself.")
      expect(words(dialog.at_css("#docker_job"))).to eq("A GitHub job is running on web-1. The restart waits for it, up to 30 minutes.")
    end

    it "is never offered on the console's own instance, nor taken" do
      allow(MoveRequest).to receive(:console_vm?).and_return(true)
      page = tab
      expect(words(page.at_css("#docker_blocked"))).to eq("Runs this console: can't restart")
      expect(page.css(".c-dk .act a").map(&:text).uniq).to eq([ "Logs" ])
      expect(page.at_css("#docker_images")).to be_nil
      expect([ words(page.at_css("#docker_kept_console")), page.at_css("#remove_docker") ]).to eq([ "Runs this console: change it by hand", nil ])
      expect(page.css(".c-dk .why").map { words(_1) }).to eq([ "It can't look up names. Restart it by hand." ])
      expect(words(tab(dialog: "container", container: "kamal-proxy").at_css("#docker_dialog dl dd:last-child"))).to eq("No. Restart it by hand")
      expect { post restart_services_instance_path(web) }.not_to change(Run, :count)
      expect { post prune_docker_instance_path(web) }.not_to change(Run, :count)
      expect(flash[:alert]).to eq("web-1 runs this console: removing images could break its deploy.")
      expect(words(page.at_css("#docker_images_blocked"))).to eq("Runs this console: can't remove them")
      expect { post refresh_docker_instance_path(web) }.to change { Run.where(job_type: "docker_read").count }.by(1)
    end

    it "says that a deploy gives the console's own app its names back" do
      allow(MoveRequest).to receive(:console_vm?).and_return(true)
      docker_read!(containers: [ docker_container("console-web-7d20c11", looks_up_names: false) ])
      expect(words(tab.at_css(".c-dk .why"))).to eq("It can't look up names. The next deploy fixes that.")
    end

    it "says how it went: done for 10 minutes, failed with Retry, or not known" do
      run = run!("services_restart", state: "succeeded", summary: "4 containers restarted. Down for 38 seconds at most.", finished_at: 9.minutes.ago)
      expect(words(tab.at_css("#docker_restart_line"))).to eq("4 containers restarted. Down for 38 seconds at most. Details")
      run.update_columns(finished_at: 11.minutes.ago)
      expect(tab.at_css("#docker_restart_line")).to be_nil
      run.update_columns(state: "failed", failure_reason: "check_failed", summary: "kamal-proxy didn't start again. The other 3 did.")
      expect(words(tab.at_css("#docker_restart_line"))).to eq("kamal-proxy didn't start again. The other 3 did. Details Retry")
      run.log_lines.create!(position: 1, stream: "console", text: "$ ansible-playbook services_restart.yml --limit web-1.example.net")
      run.update_columns(failure_reason: "interrupted", summary: nil, finished_at: 1.minute.from_now)
      expect(words(tab.at_css("#docker_restart_line"))).to eq("The console can't tell whether they are all back. Details Check again")
      DockerRead.sole.update_columns(found_at: 2.minutes.from_now)
      expect(tab.at_css("#docker_restart_line")).to be_nil # read since
    end

    it "says what it waits for" do
      run!("service_check")
      run!("services_restart")
      expect(words(tab.at_css("#docker_restart_line"))).to eq("Restart starts after the running check Details")
    end
  end

  describe "unused images" do
    it "says what goes and what stays, and starts one run" do
      docker_read!
      dialog = tab(dialog: "images").at_css("#docker_dialog")
      expect(words(dialog.at_css("h2"))).to eq("Remove 9 unused images?")
      expect(words(dialog.at_css("p"))).to eq("Frees about 4.1 GB. Images that a container uses stay, stopped ones too, so you can still roll back.")
      expect(words(dialog.css("p").last)).to eq("A deploy that has pulled its image but not started it fails.")
      expect(dialog.css("li").map { words(_1) }).to eq([ "ghcr.io/example/shop:1c77d021.1 GB", "ghcr.io/example/shop:e04a3b91.1 GB", "postgres:17, older438 MB", "6 more" ])
      2.times { post prune_docker_instance_path(web) }
      expect(Run.where(job_type: "docker_prune").count).to eq(1)
      expect(words(tab.at_css("#docker_free"))).to eq("Unused images Removing 9 images…")
      Run.where(job_type: "docker_prune").update_all(state: "failed", failure_reason: "refused", summary: "A GitHub job is running on web-1. Nothing was removed.", finished_at: Time.current)
      expect(words(tab.at_css("#docker_prune_line"))).to eq("A GitHub job is running on web-1. Nothing was removed. Details Retry")
      docker_read!(unused: [], unused_count: 0)
      Run.delete_all
      expect(words(tab.at_css("#docker_free"))).to eq("Unused images None")
    end
  end

  it "shows a container's details" do
    docker_read!
    expect(tab(dialog: "container", container: "kamal-proxy").css("#docker_dialog dl > *").map(&:text).each_slice(2).to_h).to eq(
      "State" => "Running, up 2 days", "Health check" => "None", "Image" => "basecamp/kamal-proxy:v0.9.0", "Newer build" => "Yes", "Ports" => "80 and 443", "After a restart" => "Starts by itself", "Looks up names" => "No. Restart it to fix that"
    )
  end

  describe "logs" do
    let(:result) { ContainerLogs::Result.new(lines: [ [ "2026-12-23T14:01:58", "a <b> [hidden]" ], [ nil, "fatal: no" ] ], more: true, problem: nil, read_at: Time.current) }

    before { docker_read! }

    def ask(**params) = post(container_logs_instance_path(web), params: { container: "postgres", lines: 1000, **params })

    it "asks for nothing until the form is posted, then shows the lines in that answer alone, in no cache" do
      allow(ContainerLogs).to receive(:asks_code?).and_return(false)
      expect(ContainerLogs).not_to receive(:read)
      page = tab(dialog: "logs", container: "postgres")
      expect(page.at_css("#docker_dialog form")["action"]).to eq(container_logs_instance_path(web))
      expect(page.at_css("meta[name=turbo-cache-control]")["content"]).to eq("no-cache")

      RSpec::Mocks.space.proxy_for(ContainerLogs).reset
      allow(ContainerLogs).to receive(:asks_code?).and_return(false)
      expect(ContainerLogs).to receive(:read).with(instance: web, container: "postgres", lines: 1000, actor: operator).and_return(result)
      ask
      page = Nokogiri::HTML(response.body)
      expect(response.headers["Cache-Control"]).to eq("no-store")
      expect(page.css(".docker-logs > div").map { words(_1) }).to eq([ "14:01:58a <b> [hidden]", "fatal: no" ])
      expect(page.css(".docker-logs .rd").map(&:text)).to eq([ "[hidden]" ])
      expect(words(page.at_css("#logs_more"))).to eq("These are the newest 2 lines. The older ones were too long to show.")
      expect(response.body).to include("Others can still show, and so can personal details.")
      expect(page.css("turbo-cable-stream-source")).to be_empty # nothing redraws it
    end

    it "asks for a code first, unless the setting says not to" do
      enrol_second_factor(operator)
      expect(ContainerLogs).not_to receive(:read)
      expect_second_factor_form(tab(dialog: "logs", container: "postgres").at_css("#logs_form"), "see postgres's logs on web-1", fill: { "lines" => "200" })
      expect(Run.where(job_type: "container_logs")).to be_empty
    end

    it "reads only a container the last read found, and only the numbers offered" do
      allow(ContainerLogs).to receive(:asks_code?).and_return(false)
      expect(ContainerLogs).not_to receive(:read)
      ask(container: "$(reboot)")
      expect(flash[:alert]).to eq("That container isn't on web-1 now.")
      expect([ "5", "999999", "", nil ].map { ContainerLogs.lines(_1) }.uniq).to eq([ 200 ])
    end

    it "says why there are none" do
      allow(ContainerLogs).to receive_messages(asks_code?: false, read: result.with(lines: [], more: false, problem: "web-1 can't be reached."))
      ask
      expect(words(Nokogiri::HTML(response.body).at_css("#logs_problem"))).to eq("web-1 can't be reached.")
      allow(ContainerLogs).to receive(:read).and_return(result.with(lines: [], more: false))
      ask
      expect(words(Nokogiri::HTML(response.body).at_css("#logs_empty"))).to eq("It hasn't logged anything.")
    end
  end

  it "keeps who asked for logs, a public key, off the run's page" do
    ask = "#{'a' * 32}:#{Base64.strict_encode64('k' * 32)}"
    get run_path(run!("container_logs", parameters: { container: "postgres", lines: 200, ask: }))
    expect(response.body).to include("postgres")
    expect(response.body).not_to include("a" * 32)
    expect(Nokogiri::HTML(response.body).css("#run_details dt").map(&:text)).not_to include("Ask")
  end

  it "says so when other logs are being read just then, and starts nothing" do
    allow(SealedHandover).to receive(:ask).and_raise(SealedHandover::Busy)
    result = ContainerLogs.read(instance: web, container: "postgres", lines: 200, actor: operator)
    expect(result).to have_attributes(lines: [], problem: "Other logs are being read. Try again in a moment.")
    expect(Run.where(job_type: "container_logs")).to be_empty
  end

  it "reads every instance with Docker hourly, once each" do
    2.times { DockerReadsJob.perform_now }
    expect(Run.where(job_type: "docker_read").pluck(:root, :started_by_type)).to eq([ [ "legacy/fleet", "system" ] ])
  end
end
