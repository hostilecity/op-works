require "rails_helper"

RSpec.describe OpnsenseAlias do
  # What choosing it puts in an outbound rule's note.
  it "has its description as a note the field and the tenant's file take as it is" do
    note = ->(description) { described_class.new(name: "Mail", alias_type: "host", description:).note }
    expect([ note.(nil), note.(""), note.(" \n\t "), note.("\u200B"), note.("\u3164"), note.("\u00A0 \u3000"), note.("\u2800\uFE0F\u2028") ]).to all(be_nil)
    expect(note.(" Mail\r\n\tout\u0007 ")).to eq("Mail out")
    expect(note.("Mail\u2028\u2029out")).to eq("Mail out")
    expect(note.("pay\u202Egpj\u200Bload")).to eq("paygpjload") # nothing hidden from who reads the field
    expect(note.("x" * 255)).to eq("x" * 200)
    expect(note.("#{'x' * 199} y")).to eq("x" * 199)
    expect(note.("\u{1F4E7}" * 150)).to eq("\u{1F4E7}" * 100) # as maxlength counts
    [ "x" * 255, '${"a"} %{ b } "c" \\', "\u{1F4E7}" * 150, "caf\u00E9 <b>" ].each { expect(Generated::TenantAccessFile.note(note.(_1))).to eq(note.(_1)) }
  end
end
