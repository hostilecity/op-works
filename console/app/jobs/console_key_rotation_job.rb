# Every few minutes (config/recurring.yml): goes on with the rotation of the console's key, if there is one (ConsoleKeyRotation), after a
# worker that was stopped, an instance that is back or a backup that was checked.
class ConsoleKeyRotationJob < ApplicationJob
  queue_as :default

  def perform = ConsoleKeyRotation.go_on!
end
