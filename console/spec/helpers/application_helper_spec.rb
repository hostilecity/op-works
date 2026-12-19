require "rails_helper"

RSpec.describe ApplicationHelper do
  describe "#status" do
    { ok: "var(--color-ok)", warn: "var(--color-warn)", fail: "var(--color-fail)", off: "#80868b" }.each do |kind, color|
      it "draws a #{kind} icon beside the words, so status is never colour alone" do
        html = helper.status(kind, "Running")

        expect(html).to include(color)
        expect(html).to include('aria-hidden="true"')
        expect(html).to end_with("Running</span>")
      end
    end

    it "escapes its words" do
      expect(helper.status(:ok, "<b>x</b>")).to end_with("&lt;b&gt;x&lt;/b&gt;</span>")
    end

    it "refuses an unknown status" do
      expect { helper.status(:maybe, "x") }.to raise_error(KeyError)
    end
  end

  describe "#icon" do
    it "draws an inline, hidden SVG" do
      expect(helper.icon(:plus, size: 18)).to include('width="18"', 'aria-hidden="true"', "M12 5v14")
    end

    it "refuses an unknown icon" do
      expect { helper.icon(:nope) }.to raise_error(KeyError)
    end
  end
end
