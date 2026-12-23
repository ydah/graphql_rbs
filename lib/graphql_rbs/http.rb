# typed: strict
# frozen_string_literal: true

require "json"
require "net/http"
require "uri"

module GraphqlRbs
  # Default Client: one POST per operation with Net::HTTP, no retries.
  class HTTP < Client
    # keep_alive is the number of seconds an idle connection may be reused; nil opens a connection for every request.
    #: (
    #|   String | URI::Generic url, ?headers: ^() -> Hash[String, String], ?timeout: Numeric, ?keep_alive: Numeric?
    #| ) -> void
    def initialize(url, headers: -> { {} }, timeout: 30, keep_alive: nil)
      super()
      uri = URI(url)
      raise ArgumentError, "not an HTTP or HTTPS URL: #{url}" unless uri.is_a?(URI::HTTP)

      @uri = uri #: URI::HTTP
      @headers = headers
      @timeout = timeout
      @keep_alive = keep_alive
      @idle = [] #: Array[Net::HTTP]
      @idle_pid = Process.pid #: Integer
      @lock = Mutex.new #: Mutex
    end

    #: (String document, String operation_name, Hash[String, untyped] variables) -> Hash[String, untyped]
    def post(document, operation_name, variables)
      # Not the URI itself: older Net::HTTP versions rebuild its host from the Host header and break IPv6 ones.
      request = Net::HTTP::Post.new(@uri.request_uri)
      request["Content-Type"] = "application/json"
      request["Accept"] = "application/graphql-response+json, application/json"
      @headers.call.each { |name, value| request[name] = value }
      request.body = JSON.generate(payload(document, operation_name, variables))
      response = send_request(request)
      parse(response.code.to_i, response.body.to_s)
    end

    private

    # The request body. Override it for a server that takes another shape, such as persisted documents.
    #: (String document, String operation_name, Hash[String, untyped] variables) -> Hash[String, untyped]
    def payload(document, operation_name, variables)
      { "query" => document, "operationName" => operation_name, "variables" => variables }
    end

    # A connection goes back to the idle list only after a complete response, so a failed one is never reused.
    # Net::HTTP reconnects before sending when the connection has been idle too long or the server has closed it.
    #: (Net::HTTPRequest request) -> Net::HTTPResponse
    def send_request(request)
      http = checkout || connect
      response = http.request(request)
      reusable = !@keep_alive.nil?
      @lock.synchronize { @idle.push(http) } if reusable
      response
    ensure
      http.finish if http&.started? && !reusable
    end

    # A forked child must not write to the connections its parent still uses.
    #: -> Net::HTTP?
    def checkout
      @lock.synchronize do
        if @idle_pid != Process.pid
          @idle = []
          @idle_pid = Process.pid
        end
        @idle.pop
      end
    end

    #: -> Net::HTTP
    def connect
      options = { use_ssl: @uri.scheme == "https", open_timeout: @timeout, read_timeout: @timeout,
                  write_timeout: @timeout, keep_alive_timeout: @keep_alive || 0 }
      Net::HTTP.start(@uri.hostname.to_s, @uri.port, **options)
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
