# The mail for an alert (Alerts). Plain text, with a link back to the console.
class AlertMailer < ApplicationMailer
  def alert(to:, subject:, body:)
    @body = body
    mail(to:, subject: "[Homelab Cloud] #{subject}")
  end
end
