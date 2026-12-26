# typed: strict
# frozen_string_literal: true

require "net/http"
require "socket"
require "uri"

module GraphqlRbs
  # Runs subscriptions over the graphql-transport-ws protocol, each on a connection of its own. Needs the
  # websocket-driver gem.
  class WebSocket < Client
    PROTOCOL = "graphql-transport-ws" #: String

    # connection_params is the payload of connection_init. It and headers are a Hash, or a proc that every subscription
    # calls. timeout is how long the server may stay silent, pings included.
    #: (
    #|   String | URI::Generic url, ?headers: Hash[String, String] | ^() -> Hash[String, String],
    #|   ?connection_params: Hash[String, untyped] | ^() -> Hash[String, untyped]?, ?timeout: Numeric
    #| ) -> void
    def initialize(url, headers: -> { {} }, connection_params: -> {}, timeout: 30)
      require "websocket/driver"
      super()
      uri = URI(url)
      raise ArgumentError, "not a ws or wss URL: #{url}" unless %w[ws wss].include?(uri.scheme) && uri.hostname

      @uri = uri #: URI::Generic
      @headers = headers.is_a?(Hash) ? -> { headers } : headers #: ^() -> Hash[String, String]
      params = connection_params
      @connection_params = params.is_a?(Hash) ? -> { params } : params #: ^() -> Hash[String, untyped]?
      @timeout = timeout
    end

    #: (String _document, String operation_name, Hash[String, untyped] _variables) -> Hash[String, untyped]
    def post(_document, operation_name, _variables)
      raise ArgumentError, "#{self.class} only runs subscriptions, send #{operation_name} with a GraphqlRbs::HTTP"
    end

    #: (
    #|   String document, String operation_name, Hash[String, untyped] variables
    #| ) { (Hash[String, untyped]) -> void } -> void
    def stream(document, operation_name, variables, &block)
      subscribe = { "id" => "1", "type" => "subscribe", "payload" => payload(document, operation_name, variables) }
      headers = { **@headers.call, **credentials(@uri) } # the driver keeps the first of two with the same name
      connection = connecting { Connection.new(@uri, headers, @timeout) }
      init = { "type" => "connection_init", "payload" => @connection_params.call }.compact
      interruptible(operation_name, block) do |receiver|
        connection.write_message(init)
        run(connection, operation_name, subscribe, &receiver)
      end
    ensure
      connection&.close
    end

    private

    #: (
    #|   Connection connection, String operation_name, Hash[String, untyped] subscribe
    #| ) { (Hash[String, untyped]) -> void } -> void
    def run(connection, operation_name, subscribe, &block)
      while (text = connection.read_message)
        type, response = parse_message(text)
        case type
        when "connection_ack" then connection.write_message(subscribe)
        when "ping" then connection.write_message({ "type" => "pong" })
        when "next" then block.call(response)
        when "error" then return block.call(response)
        when "complete" then return
        end
      end
      raise StreamInterrupted.new("the server ended the stream of #{operation_name}: #{connection.end_reason}",
                                  code: connection.end_code)
    end

    # Returns the type of a message, and the GraphQL response if it has one.
    #: (String text) -> [String, Hash[String, untyped]]
    def parse_message(text)
      message = begin
        JSON.parse(text)
      rescue JSON::ParserError
        nil
      end
      type, payload = message.values_at("type", "payload") if message.is_a?(Hash)
      payload = { "errors" => payload } if type == "error"
      return [type, payload] if %w[next error].include?(type) ? graphql?(payload) : type.is_a?(String)

      raise StreamInterrupted, "the server sent an invalid message: #{text[0, 200]}"
    end

    # A socket and the driver that reads and writes WebSocket frames on it.
    class Connection
      # The driver calls url and write.
      #: String
      attr_reader :url

      #: String
      attr_reader :end_reason

      #: Integer?
      attr_reader :end_code

      #: (URI::Generic uri, Hash[String, String] headers, Numeric timeout) -> void
      def initialize(uri, headers, timeout)
        @url = uri.to_s.sub(%r{//[^/@]*@}, "//") #: String # or the driver would send what is in it undecoded
        @end_reason = "the connection was lost" #: String
        @end_code = nil #: Integer?
        @messages = [] #: Array[String]
        @driver = ::WebSocket::Driver.client(self, protocols: [PROTOCOL]) #: untyped
        headers.each { |name, value| @driver.set_header(name, value) }
        @driver.on(:message) { |event| @messages << event.data }
        @driver.on(:close) do |event|
          @end_code = event.code
          @end_reason = "#{event.code} #{event.reason}".strip
        end
        @timeout = timeout #: Numeric
        options = { connect_timeout: timeout } #: Hash[Symbol, untyped]
        @tcp = Socket.tcp(uri.hostname.to_s, uri.port.to_i, **options) #: untyped
        @io = @tcp #: untyped
        start_tls(uri.hostname.to_s) if uri.scheme == "wss"
        @driver.start
      rescue StandardError
        @tcp&.close
        raise
      end

      #: (String data) -> void
      def write(data)
        @io.write(data)
      end

      # The driver holds messages back until the handshake is done.
      #: (Hash[String, untyped] message) -> void
      def write_message(message)
        @driver.text(JSON.generate(message))
      end

      # Returns nil when the connection has ended.
      #: -> String?
      def read_message
        while @messages.empty?
          return if @driver.state == :closed

          data = wait { @io.read_nonblock(16_384, exception: false) }
          return if data.nil?

          @driver.parse(data)
          status = @driver.status
          raise HTTPError.new(status, end_reason, @driver.headers.to_h) if status && status != 101
        end
        @messages.shift
      end

      #: -> void
      def close
        @driver.close
      rescue IOError, SystemCallError, OpenSSL::SSL::SSLError
        nil # the server is gone already
      ensure
        @io.close
      end

      private

      #: (String hostname) -> void
      def start_tls(hostname)
        context = OpenSSL::SSL::SSLContext.new
        context.set_params # verifies the certificate and its host name
        @io = OpenSSL::SSL::SSLSocket.new(@tcp, context)
        @io.sync_close = true
        @io.hostname = hostname
        wait { @io.connect_nonblock(exception: false) }
      end

      # Repeats a nonblocking operation until it is done. IO#timeout does not limit reads from a Socket.
      #: () { () -> untyped } -> untyped
      def wait(&)
        loop do
          case result = yield
          when :wait_readable then @tcp.wait_readable(@timeout) || raise(Net::ReadTimeout)
          when :wait_writable then @tcp.wait_writable(@timeout) || raise(Net::WriteTimeout)
          else return result
          end
        end
      end
    end
  end
end
