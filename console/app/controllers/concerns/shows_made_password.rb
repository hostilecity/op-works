# The one time a password the console made is shown (MADE-PASSWORD, AC-4.3): the answer to the post that made it is its
# change's page with the password over it. It isn't redirected to, so the password is in no address, flash, session or cookie,
# and no other request can show it: a reload posts nothing (once_controller.js puts the change's address in place), and without
# that script a post again is refused, as the change is open. In no cache: the browser's, Turbo's or the one behind Back.
module ShowsMadePassword
  extend ActiveSupport::Concern

  PURPOSE = "change_service_secret".freeze

  private

  def show_made_password(change, made)
    response.headers["Cache-Control"] = "no-store"
    @change = change
    @made_password = made
    lookup_context.prefixes = [ "change_requests" ] # its page's partials, not this controller's of the same name
    render "change_requests/show"
  end
end
