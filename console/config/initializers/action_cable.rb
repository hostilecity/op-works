# Every live stream re-checks its operator's session each minute and closes when it has ended (review R71-7).
Rails.application.config.to_prepare do
  Turbo::StreamsChannel.include(ApplicationCable::SessionCheck) unless Turbo::StreamsChannel.include?(ApplicationCable::SessionCheck)
end
