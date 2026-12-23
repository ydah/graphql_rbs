# typed: strict
# frozen_string_literal: true

require "json"
require "net/http"
require "uri"

module GraphqlRbs
  # Default Client: one POST per operation with Net::HTTP, no retries.
  class HTTP < Client
    #: (String | URI::Generic url, ?headers: ^() -> Hash[String, String], ?timeout: Numeric) -> void
    def initialize(url, headers: -> { {} }, timeout: 30)
      super()
      @uri = URI(url) #: URI::Generic
      @headers = headers
      @timeout = timeout
    end

    #: (String document, String operation_name, Hash[String, untyped] variables) -> Hash[String, untyped]
    def post(document, operation_name, variables)
      request = Net::HTTP::Post.new(@uri)
      request["Content-Type"] = "application/json"
      request["Accept"] = "application/graphql-response+json, application/json"
      @headers.call.each { |name, value| request[name] = value }
      request.body = JSON.generate({ "query" => document, "operationName" => operation_name, "variables" => variables })
      options = { use_ssl: @uri.scheme == "https", open_timeout: @timeout, read_timeout: @timeout,
                  write_timeout: @timeout }
      response = Net::HTTP.start(@uri.hostname.to_s, @uri.port, **options) { |http| http.request(request) }
      parse(response.code.to_i, response.body.to_s)
    end

    private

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
