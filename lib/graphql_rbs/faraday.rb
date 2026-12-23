# typed: strict
# frozen_string_literal: true

module GraphqlRbs
  # Sends operations through a Faraday connection, whose URL is the endpoint. The connection's middleware and adapter
  # take care of headers, retries, timeouts and connection reuse.
  class Faraday < Client
    #: (untyped connection) -> void
    def initialize(connection)
      super()
      @connection = connection
    end

    #: (String document, String operation_name, Hash[String, untyped] variables) -> Hash[String, untyped]
    def post(document, operation_name, variables)
      response = @connection.post(nil, JSON.generate(payload(document, operation_name, variables)), HEADERS)
      # The connection's own middleware may have parsed the body.
      body = response.body
      parse(response.status, body.is_a?(String) ? body : JSON.generate(body))
    end
  end
end
