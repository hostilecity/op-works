require "rails_helper"

# A renamed instance's backups stay in the folder of its first name (INSTANCE-RENAME, ADR 0018), and so does pgBackRest's
# passphrase, which is derived from it.
RSpec.describe "The backup folder of a renamed instance" do
  let(:job) { Runs::RestoreJob.new }
  let(:reader) { instance_double(Integrations::BackupBucket::Reader) }

  def host(**vars) = job.instance_variable_set(:@hostvars, { "instance_name" => "shop-1" }.merge(vars.transform_keys(&:to_s)))

  it "is the instance's name, or the one its services file says" do
    dump = Integrations::BackupBucket::Reader::Entry.new(name: "pgdump/daily/web-1/app/1.dump.age", bytes: 1, updated_at: Time.current)
    allow(reader).to receive(:list) { |prefix| prefix == "pgdump/daily/web-1/app/" ? [ dump ] : [] }
    host
    expect(job.send(:latest_dumps, reader, %w[app])).to eq("app" => nil)
    host(backup_agent_folder: "web-1")
    expect(job.send(:latest_dumps, reader, %w[app])).to eq("app" => dump)
  end

  it "is where the PostgreSQL tab says they are" do
    helper = ApplicationController.helpers
    instance = Instance.new(name: "shop-1")
    expect(helper.pg_repository({ "method" => "pgbackrest", "folder" => "web-1" }, instance)).to end_with("/pgbackrest/web-1")
    expect(helper.pg_repository({ "method" => "pg_dump", "interval" => "daily" }, instance)).to end_with("/pgdump/daily/shop-1/")
  end

  it "is written on the instance by the role, from the same variable" do
    role = Rails.root.join("../ansible/roles/backup_agent")
    expect(YAML.safe_load_file(role.join("defaults/main.yml"))["backup_agent_folder"]).to eq("{{ instance_name }}")
    expect(role.join("templates/pgbackrest.conf.j2").read).to include("repo1-path=/pgbackrest/{{ backup_agent_folder }}")
    expect(role.join("templates/backup.env.j2").read).to include("INSTANCE={{ backup_agent_folder | quote }}")
  end
end
