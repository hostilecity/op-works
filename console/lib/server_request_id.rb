# Drops a client's X-Request-Id before ActionDispatch::RequestId, so every request id is one the server made (review
# R70-6). Audit events and log lines carry the id, and a request must not be able to point them at another request.
class ServerRequestId
  def initialize(app) = @app = app

  def call(env)
    env.delete("HTTP_X_REQUEST_ID")
    @app.call(env)
  end
end
