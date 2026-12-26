# typed: strict
# frozen_string_literal: true

require "net/http"
require "uri"

module GraphqlRbs
  # Default Client: one POST per operation with Net::HTTP, no retries.
  class HTTP < Client
    # headers is a Hash, or a proc that every request calls. keep_alive is the number of seconds an idle connection may
    # be reused; nil opens a connection for every request.
    #: (
    #|   String | URI::Generic url, ?headers: Hash[String, String] | ^() -> Hash[String, String],
    #|   ?timeout: Numeric, ?keep_alive: Numeric?, ?persisted_queries: bool
    #| ) -> void
    def initialize(url, headers: -> { {} }, timeout: 30, keep_alive: nil, persisted_queries: false)
      super(persisted_queries: persisted_queries)
      uri = URI(url)
      raise ArgumentError, "not an HTTP or HTTPS URL: #{url}" unless uri.is_a?(URI::HTTP)

      @uri = uri #: URI::HTTP
      @headers = headers.is_a?(Hash) ? -> { headers } : headers #: ^() -> Hash[String, String]
      @timeout = timeout
      @keep_alive = keep_alive
      @idle = [] #: Array[[Net::HTTP, Float]]
      @idle_pid = Process.pid #: Integer
      @lock = Mutex.new #: Mutex
    end

    #: (String document, String operation_name, Hash[String, untyped] variables) -> Hash[String, untyped]
    def post(document, operation_name, variables)
      exchange(payload(document, operation_name, variables)) do |payload|
        status, body, headers = transfer(payload)
        parse(status, body, headers)
      end
    end

    #: [T, R] (Enumerable[T] items) { (Client, T) -> R } -> Array[R]
    def batch(items, &block) = batched(items, block) { |payloads| transfer(payloads) }

    # Runs a subscription over Server-Sent Events, in the "distinct connections mode" of the graphql-sse protocol. It
    # takes a connection of its own. timeout is how long the server may stay silent, comments included.
    #: (
    #|   String document, String operation_name, Hash[String, untyped] variables
    #| ) { (Hash[String, untyped]) -> void } -> void
    def stream(document, operation_name, variables, &block)
      request = build_request(payload(document, operation_name, variables))
      request["Accept"] = "text/event-stream"
      request["Accept-Encoding"] = "identity" # a decompressor could hold events back
      http = connecting { connect }
      # break, because leaving the block normally would wait for the rest of the body.
      interruptible(operation_name, block) do |receiver|
        http.request(request) { |response| break read_stream(response, operation_name, &receiver) }
      end
    ensure
      http.finish if http&.started?
    end

    private

    #: (Hash[String, untyped] | Array[Hash[String, untyped]] payload) -> [Integer, String, Hash[String, String]]
    def transfer(payload)
      request = build_request(payload)
      response = connecting { send_request(request) }
      [response.code.to_i, response.body.to_s, response.each_header.to_h]
    end

    #: (Hash[String, untyped] | Array[Hash[String, untyped]] payload) -> Net::HTTPRequest
    def build_request(payload)
      # Not the URI itself: older Net::HTTP versions rebuild its host from the Host header and break IPv6 ones.
      request = Net::HTTP::Post.new(@uri.request_uri)
      HEADERS.each { |name, value| request[name] = value }
      @headers.call.each { |name, value| request[name] = value }
      write_body(request, payload)
      request
    end

    #: (Net::HTTPRequest request, Hash[String, untyped] | Array[Hash[String, untyped]] payload) -> void
    def write_body(request, payload)
      form = form(payload)
      return request.body = JSON.generate(payload) unless form

      UPLOAD_HEADERS.each { |name, value| request[name] ||= value }
      parts = form.map do |name, value|
        next [name, value] unless value.is_a?(Upload)

        [name, value.io, { filename: value.filename, content_type: value.content_type }]
      end
      request.set_form(parts, "multipart/form-data")
    end

    #: (Net::HTTPResponse response) -> bool
    def event_stream?(response)
      response.is_a?(Net::HTTPOK) && response.content_type == "text/event-stream"
    end

    #: (Net::HTTPResponse response, String operation_name) { (Hash[String, untyped]) -> void } -> void
    def read_stream(response, operation_name, &block)
      unless event_stream?(response)
        return block.call(parse(response.code.to_i, response.read_body.to_s, response.each_header.to_h))
      end

      events = EventStream.new
      response.read_body do |chunk|
        events.feed(chunk) do |event, data|
          return if event == "complete" # rubocop:disable Lint/NonLocalExitFromIterator

          block.call(parse(200, data)) if event == "next"
        end
      end
      raise StreamInterrupted, "the server ended the stream of #{operation_name} without completing it"
    end

    # A connection goes back to the idle list only after a complete response, so a failed one is never reused.
    # Net::HTTP reconnects before sending when the connection has been idle too long or the server has closed it.
    #: (Net::HTTPRequest request) -> Net::HTTPResponse
    def send_request(request)
      http = checkout || connect
      response = http.request(request)
      reusable = !@keep_alive.nil?
      checkin(http) if reusable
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
        http, = @idle.pop
        http
      end
    end

    # Closes the connections nobody took in time. The latest one is taken first, so some of a busy moment never are.
    #: (Net::HTTP http) -> void
    def checkin(http)
      now = Process.clock_gettime(Process::CLOCK_MONOTONIC).to_f
      limit = @keep_alive || 0
      expired = @lock.synchronize do
        @idle.push([http, now])
        old, @idle = @idle.partition { |_, since| limit < now - since }
        old
      end
      expired.map(&:first).each(&:finish)
    end

    #: -> Net::HTTP
    def connect
      options = { use_ssl: @uri.scheme == "https", open_timeout: @timeout, read_timeout: @timeout,
                  write_timeout: @timeout, keep_alive_timeout: @keep_alive || 0,
                  ignore_eof: false } # raises for a body that was cut off
      Net::HTTP.start(@uri.hostname.to_s, @uri.port, **options)
    end
  end
end
