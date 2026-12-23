# typed: strict
# frozen_string_literal: true

require "json"

module GraphqlRbs
  # Subclass it and implement post to send operations another way. The private methods are there for clients that talk
  # GraphQL over HTTP.
  class Client
    HEADERS = {
      "Content-Type" => "application/json", "Accept" => "application/graphql-response+json, application/json"
    }.freeze #: Hash[String, String]

    #: (String document, String operation_name, Hash[String, untyped] variables) -> Hash[String, untyped]
    def post(document, operation_name, variables)
      raise NotImplementedError, "#{self.class}#post"
    end

    # Yields every response of a subscription, and returns when the server completes it.
    #: (
    #|   String document, String operation_name, Hash[String, untyped] variables
    #| ) { (Hash[String, untyped]) -> void } -> void
    def stream(document, operation_name, variables, &)
      raise NotImplementedError, "#{self.class}#stream"
    end

    private

    # The request body. Override it for a server that takes another shape, such as persisted documents.
    #: (String document, String operation_name, Hash[String, untyped] variables) -> Hash[String, untyped]
    def payload(document, operation_name, variables)
      { "query" => document, "operationName" => operation_name, "variables" => variables }
    end

    # A GraphQL-over-HTTP server may answer 4xx with a well-formed GraphQL body; that body is the result.
    #: (Integer status, String body) -> Hash[String, untyped]
    def parse(status, body)
      json = begin
        JSON.parse(body)
      rescue JSON::ParserError
        nil
      end
      return json if json.is_a?(Hash) && (json.key?("data") || json.key?("errors"))

      raise HTTPError.new(status, body)
    end
  end
end
