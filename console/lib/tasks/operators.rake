# Operator allowlist (FR-S.3, ADR 0006). The first operator is added here, on the console VM; there is no sign-up.
namespace :operators do
  desc "Allow a Google account to sign in: EMAIL=someone@example.com"
  task allow: :environment do
    email = ENV.fetch("EMAIL") { abort "Usage: bin/rails operators:allow EMAIL=someone@example.com" }
    entry = OperatorAllowlistEntry.allow!(email)
    puts "Allowed #{entry.email}."
  rescue ActiveRecord::RecordInvalid => e
    abort "Not allowed: #{e.record.errors.full_messages.to_sentence}"
  end

  desc "Remove a Google account from the allowlist (signs it out on its next request): EMAIL=..."
  task disallow: :environment do
    email = ENV.fetch("EMAIL") { abort "Usage: bin/rails operators:disallow EMAIL=someone@example.com" }
    abort "#{email} is not on the allowlist." unless OperatorAllowlistEntry.disallow!(email)
    puts "Removed #{OperatorAllowlistEntry.normalize(email)}."
  end

  desc "List the allowlist and when each operator last signed in"
  task list: :environment do
    last_sign_in = Operator.group(:email).maximum(:last_signed_in_at) # the latest, if one email has had two Google accounts
    entries = OperatorAllowlistEntry.order(:email)
    puts "The allowlist is empty. Add the first operator with operators:allow EMAIL=..." if entries.none?
    entries.each do |entry|
      last = last_sign_in[entry.email]
      puts "#{entry.email}  #{last ? "last signed in #{last.utc.iso8601}" : 'never signed in'}"
    end
  end
end
