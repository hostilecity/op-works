require "rails_helper"
require "open3"

# bin/ci-specs, which splits the suite for Console CI and puts its parts together again (CI-PARALLEL): nothing may be left out.
RSpec.describe "bin/ci-specs" do
  let(:script) { Rails.root.join("bin/ci-specs").to_s }
  let(:files) { Dir.glob("spec/**/*_spec.rb", base: Rails.root) }

  def ci_specs(*args) = Open3.capture2e(RbConfig.ruby, script, *args)

  # In a process of its own, as spec/bin/ci_scope_spec.rb does: what the module's method says, as JSON.
  def asked(code)
    out, status = Open3.capture2e(RbConfig.ruby, "-rjson", "-e", "load ARGV[0]; puts JSON.generate([ #{code} ])", script)
    expect(status).to be_success, out
    JSON.parse(out).first
  end

  def report(*files, failed: 0, broken: 0)
    { summary: { example_count: files.size, duration: 1.0, failure_count: failed, errors_outside_of_examples_count: broken }, examples: files.map { { id: "./#{_1}[1:1]", run_time: 6.2 } } }
  end

  it "puts every spec file in one part, whatever the number of parts" do
    [ 1, 4, 7 ].each do |of|
      parts = (1..of).map { |n| ci_specs("list", "#{n}/#{of}").first.lines(chomp: true) }
      expect(parts.flatten).to match_array(files), of.to_s
      expect(parts).to all(be_present)
    end
  end

  it "gives the parts as much to do, a file it doesn't know included" do
    split = %q(CiSpecs.split(2, files: %w[a b c d new], seconds: { "a" => 60, "b" => 30, "c" => 20, "d" => 10, "gone" => 99 }))
    expect(asked(split)).to eq([ %w[a new], %w[b c d] ])
  end

  it "knows slow files by names that are still there" do
    expect(YAML.safe_load_file(Rails.root.join("config/ci_spec_seconds.yml")).keys - files).to be_empty
  end

  it "says when a part failed, ran what another did, or a file ran in none" do
    problem = ->(*reports) { asked("CiSpecs.problem_with(JSON.parse(#{reports.to_json.inspect}), files: %w[spec/a_spec.rb spec/b_spec.rb])") }
    expect(problem.(report("spec/a_spec.rb"), report("spec/b_spec.rb"))).to be_nil
    expect(problem.(report("spec/a_spec.rb"), report("spec/b_spec.rb", failed: 1))).to eq("1 failed")
    expect(problem.(report("spec/a_spec.rb"), report("spec/b_spec.rb", broken: 1))).to eq("1 failed") # a file that doesn't load
    expect(problem.(report("spec/a_spec.rb"), report("spec/a_spec.rb", "spec/b_spec.rb"))).to eq("more than one part ran spec/a_spec.rb")
    expect(problem.(report("spec/a_spec.rb"), report)).to eq("no part ran spec/b_spec.rb")
  end

  # Coverage as RSpec's run leaves it, of every file in app/ and lib/, each line run by one part or the other but those left.
  def covered(part, leave: nil)
    lines = Rails.root.glob("{app,lib}/**/*.rb").to_h do |file|
      [ file.to_s, { "lines" => file.readlines.each_index.map { |i| i % 2 == part ? 1 : 0 }.tap { |all| all[0] = 0 if leave == file.relative_path_from(Rails.root).to_s } } ]
    end
    { "part #{part}" => { "coverage" => lines, "timestamp" => Time.now.to_i } }
  end

  it "passes only with every part there and every line run by one of them" do
    Dir.mktmpdir do |dir|
      put = lambda do |part, files, **left|
        FileUtils.mkdir_p("#{dir}/specs-#{part}")
        File.write("#{dir}/specs-#{part}/specs.json", report(*files).to_json)
        File.write("#{dir}/specs-#{part}/coverage.json", covered(part, **left).to_json)
      end
      merge = lambda do
        out, status = Open3.capture2e({ "COVERAGE" => nil, "COVERAGE_MINIMUM" => nil }, RbConfig.ruby, "-e", "load ARGV.shift; CiSpecs.merge('2', ARGV.first)", script, dir)
        [ status.success?, out ]
      end
      put.(0, files.drop(1))
      expect(merge.()).to match([ false, /1 parts are here, not 2/ ])
      put.(1, files.first(1))
      passed, out = merge.()
      expect(passed).to be(true), out
      expect(out).to include("Part 1: #{files.size - 1} examples in 1 s", "#{files.min}: 6")
      put.(0, files.drop(1), leave: "app/models/tenant.rb")
      put.(1, files.first(1), leave: "app/models/tenant.rb")
      expect(Dir.glob("#{dir}/.report/*")).to be_present # and not in coverage/, where it would count for the suite running this
      expect(merge.()).to match([ false, /Line coverage \(99\.\d+%\) is below/ ])

      # SimpleCov alone passes each of these.
      { "{}" => "covers no file", { a: { coverage: {}, timestamp: 1 } }.to_json => "covers no file", "" => "can't be read", "[]" => "can't be read", '{"a": 1}' => "can't be read",
        { a: { coverage: { "/elsewhere/app/a.rb" => { lines: [ 1 ] } }, timestamp: 1 } }.to_json => "covers /elsewhere/app/a.rb, which isn't here" }.each do |left, problem|
        File.write("#{dir}/specs-1/coverage.json", left)
        expect(merge.()).to eq([ false, "bin/ci-specs: specs-1/coverage.json #{problem}\n" ])
      end
      # And these: every line run of the one file that is named, and all but one file's.
      only = { a: { coverage: { Rails.root.join("app/models/tenant.rb") => { lines: [ 1 ] } }, timestamp: 1 } }.to_json
      2.times { |part| File.write("#{dir}/specs-#{part}/coverage.json", only) }
      expect(merge.()).to match([ false, /\Abin\/ci-specs: no part's coverage has app\/\S+, app\/\S+, app\/\S+ and \d+ more\n\z/ ])
      2.times { |part| File.write("#{dir}/specs-#{part}/coverage.json", covered(part).tap { _1.values.sole["coverage"].delete(Rails.root.join("lib/trusted_proxies.rb").to_s) }.to_json) }
      expect(merge.()).to eq([ false, "bin/ci-specs: no part's coverage has lib/trusted_proxies.rb\n" ])
      FileUtils.rm("#{dir}/specs-1/coverage.json")
      expect(merge.()).to eq([ false, "bin/ci-specs: specs-1/coverage.json is missing\n" ])
    end
  end

  # In a copy of its own: run clears coverage/ and tmp/ci-part/, which the suite running this writes to.
  it "fails when its part's specs fail, and leaves what they covered when they pass" do
    Dir.mktmpdir do |dir|
      %w[bin config spec].each { |name| FileUtils.mkdir_p("#{dir}/#{name}") }
      FileUtils.cp(script, "#{dir}/bin/ci-specs")
      File.write("#{dir}/config/ci_spec_seconds.yml", "{}")
      File.write("#{dir}/spec/a_spec.rb", "")
      # RSpec's run, in place of the script's own call of it.
      stand_in = 'load ARGV.shift; passed = ARGV.shift == "passed"; CiSpecs.define_singleton_method(:system) { |*, **| FileUtils.mkdir_p("#{CiSpecs::ROOT}/coverage"); ' \
                 'File.write("#{CiSpecs::ROOT}/coverage/.resultset.json", "{}"); passed }; CiSpecs.run("1/1")'
      run = ->(specs) { Open3.capture2e(RbConfig.ruby, "-e", stand_in, "#{dir}/bin/ci-specs", specs).then { |out, status| [ status.success?, out ] } }
      expect(run.("failed")).to eq([ false, "" ])
      expect(File).not_to exist("#{dir}/tmp/ci-part/coverage.json")
      expect(run.("passed")).to eq([ true, "" ])
      expect(File).to exist("#{dir}/tmp/ci-part/coverage.json")
    end
  end

  it "runs in bin/ci whole, or as the part asked for, with the checks in a part of their own" do
    run = lambda do |part|
      script = 'require "active_support"; CI = Class.new { def self.run(&steps) = new.instance_eval(&steps); def step(title, *command) = puts("#{title}: #{command.join(" ")}") }; load ARGV[0]'
      out, status = Open3.capture2e({ "CI_PART" => part, "GITHUB_ACTIONS" => nil }, RbConfig.ruby, "-e", script, Rails.root.join("config/ci.rb").to_s)
      [ status.success?, out.lines(chomp: true) ]
    end
    whole = run.(nil).last
    expect(whole.map { _1[/\A[^:]+(?:: [A-Z]\w+)?/] }).to include("Setup", "Style: Ruby", "Security: Brakeman", "Tests: RSpec")
    expect(whole.last).to eq("Tests: RSpec: CI=1 COVERAGE_MINIMUM=100 bundle exec rspec")
    expect(run.("checks").last).to eq(whole[..-2])
    expect(run.("2/4").last).to eq([ *whole.first(2), "Tests: RSpec, part 2/4: bin/ci-specs run 2/4" ])
    expect(run.("x")).to eq([ false, [ "CI_PART is checks, or a part of the specs such as 2/4" ] ])
  end

  it "refuses what isn't a part" do
    [ %w[list 5/4], %w[list 0/4], %w[run x], %w[merge x y], [] ].each { |args| expect(ci_specs(*args).last).not_to be_success, args.join(" ") }
  end
end
