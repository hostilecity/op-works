# Small record builders for specs, and time helpers.
module RecordHelpers
  # An operator as a first sign-in leaves one, without the pages. Only :operator is known.
  def create(kind, **attributes)
    raise ArgumentError, "no builder for #{kind}" unless kind == :operator

    @operator_sequence = (@operator_sequence || 0) + 1
    Operator.create!(email: "operator#{@operator_sequence}@example.com", google_uid: (2_000_000_000_000 + @operator_sequence).to_s,
                     name: "Example Operator", **attributes)
  end
end

RSpec.configure do |config|
  config.include RecordHelpers
  config.include ActiveSupport::Testing::TimeHelpers
end
