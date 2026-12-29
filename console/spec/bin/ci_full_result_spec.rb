require "rails_helper"
require "open3"

# bin/ci-full-result, by which the one job of a pull request with other files too says what the full workflow said
# (CI-ONE-JOB), with a stand-in for curl that answers from files.
RSpec.describe "bin/ci-full-result" do
  let(:dir) { Pathname(Dir.mktmpdir) }
  let(:sha) { "a" * 40 }

  before do
    # The runs' answers one after another, the last one again and again. An empty one is GitHub not answering.
    dir.join("curl").write(<<~SH)
      #!/bin/sh
      cat > "#{dir}/config"; for url; do :; done; echo "$url" >> "#{dir}/calls"
      case "$url" in
        */jobs\\?*) cat "#{dir}/jobs" ;;
        *) set -- "#{dir}"/runs.*; answer=$1; [ $# -gt 1 ] && { cat "$answer" > "#{dir}/now"; rm "$answer"; answer="#{dir}/now"; }; [ -s "$answer" ] || exit 22; cat "$answer" ;;
      esac
    SH
    dir.join("curl").chmod(0o755)
    jobs("Console CI" => "success")
  end

  after { FileUtils.remove_entry(dir) }

  def runs(*answers) = answers.each_with_index { |answer, i| dir.join("runs.#{i}").write(answer.is_a?(Array) ? { workflow_runs: answer }.to_json : answer.to_s) }

  def run(id, status = "completed", conclusion = "success") = { id:, status:, conclusion:, html_url: "https://github.com/o/r/actions/runs/#{id}" }

  def jobs(all) = dir.join("jobs").write({ jobs: all.map { |name, conclusion| { name:, conclusion: } } }.to_json)

  def result(starts: 600, ends: 600, head: sha)
    env = { "PATH" => "#{dir}:#{ENV.fetch('PATH')}", "GH_TOKEN" => "the-token", "HEAD_SHA" => head, "GITHUB_REPOSITORY" => "o/r", "CI_FULL_EVERY" => "0", "CI_FULL_STARTS" => starts.to_s, "CI_FULL_ENDS" => ends.to_s }
    said, status = Open3.capture2e(env, RbConfig.ruby, Rails.root.join("bin/ci-full-result").to_s, "console-ci-full.yml", "Console CI")
    [ status.success?, said ]
  end

  it "waits for the full run on the same commit, through answers that never came, and passes when its job did" do
    runs([], "", "<html>", [ run(7, "in_progress", nil) ], [ run(6, "completed", "failure"), run(7) ])
    expect(result).to match([ true, /GitHub didn't answer.*can't be read.*Waiting for \S+runs\/7\n.*runs\/7: Console CI passed/m ])
    expect(dir.join("calls").readlines(chomp: true)).to include("https://api.github.com/repos/o/r/actions/workflows/console-ci-full.yml/runs?head_sha=#{sha}&event=pull_request&per_page=100", "https://api.github.com/repos/o/r/actions/runs/7/jobs?per_page=100")
    expect(dir.join("config").read).to include("Bearer the-token")
    expect(dir.join("calls").read).not_to include("the-token")
  end

  it "fails when the run failed or was cancelled, or its job was skipped or isn't there" do
    %w[failure cancelled skipped].each do |conclusion|
      runs([ run(7, "completed", conclusion) ])
      expect(result).to match([ false, /Console CI didn't pass \(#{conclusion}\)/ ])
    end
    runs([ run(7) ])
    [ { "Console CI" => "skipped" }, { "bin/ci" => "success" } ].each do |all|
      jobs(all)
      expect(result.first).to be(false)
    end
  end

  it "fails when there is no such run, none ends, or it doesn't know the commit" do
    runs([])
    expect(result(starts: 0)).to match([ false, /hasn't started/ ])
    runs([ run(7, "queued", nil) ])
    expect(result(starts: 0, ends: 0)).to match([ false, /hasn't ended/ ])
    expect(result(head: "")).to match([ false, /usage/ ])
  end
end
