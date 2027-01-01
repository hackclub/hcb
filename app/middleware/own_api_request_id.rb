# frozen_string_literal: true

# A v5 request ID is how support finds a request, so clients don't get to pick
# it. Runs before ActionDispatch::RequestId, which would use theirs.
class OwnApiRequestId
  def initialize(app)
    @app = app
  end

  def call(env)
    env.delete("HTTP_X_REQUEST_ID") if env["PATH_INFO"].to_s.start_with?("/api/v5/")
    @app.call(env)
  end

end
