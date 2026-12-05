require "rails_helper"

# Whether a requested name already resolves (P2-REQUEST): <name>-vm in each of the Cloudflare integration's zones.
RSpec.describe VmRequest::Dns do
  let(:operator) { create(:operator) }
  let(:dns) { instance_double(Resolv::DNS, :timeouts= => nil) }

  before do
    Integration.transaction { Integration.for("cloudflare").change!(settings: { zones: "example.net, homealert.example" }, secret: "cf-token-#{'c' * 30}", actor: operator) }
    allow(Resolv::DNS).to receive(:open).and_yield(dns)
  end

  it "names the first zone where <name>-vm has an A or CNAME record, asking with a short timeout" do
    allow(dns).to receive(:getresources).and_return([])
    allow(dns).to receive(:getresources).with("web-vm.homealert.example", Resolv::DNS::Resource::IN::CNAME).and_return([ :record ])
    expect(described_class.taken("web")).to eq("web-vm.homealert.example")
    expect(dns).to have_received(:timeouts=).with(1)
    expect(described_class.taken("free")).to be_nil
  end

  it "doesn't block a request when DNS can't be asked" do
    allow(dns).to receive(:getresources).and_raise(Resolv::ResolvError)
    expect(described_class.taken("web")).to be_nil
  end

  it "gives up within its budget, however many zones (review R89-7)" do
    allow(Timeout).to receive(:timeout).with(described_class::BUDGET).and_raise(Timeout::Error)
    expect(described_class.taken("web")).to be_nil
  end
end
