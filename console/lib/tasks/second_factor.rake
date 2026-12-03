# The lost-authenticator recovery (ADR 0006): only from the console VM, never from the web, so someone who took over an
# operator's Google session cannot reset the factor too.
namespace :second_factor do
  desc "Remove an operator's authenticator and recovery codes, so they can set up a new one: EMAIL=someone@example.com"
  task :reset, [ :email ] => :environment do |_task, args|
    email = args[:email].presence || ENV["EMAIL"].presence or abort "Usage: bin/rails second_factor:reset EMAIL=someone@example.com"
    operator = SecondFactors.reset!(email)
    puts "Reset the second factor of #{operator.email}. They can set up a new one under Your account."
  rescue SecondFactors::NotEnrolled => e
    abort "Nothing reset: #{e.message}."
  end
end
