module Integrations
  # What an operator typed was refused; nothing was saved. errors: messages by field name.
  class Invalid < StandardError
    attr_reader :errors

    def initialize(errors)
      @errors = errors
      super(errors.map { |field, message| "#{field} #{message}" }.join("; "))
    end
  end
end
