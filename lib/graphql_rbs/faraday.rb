# typed: strict
# frozen_string_literal: true

module GraphqlRbs
  # Sends operations through a Faraday connection, whose URL is the endpoint. The connection's middleware and adapter
  # take care of headers, retries, timeouts and connection reuse.
  class Faraday < Client
    #: (untyped connection, ?persisted_queries: bool) -> void
    def initialize(connection, persisted_queries: false)
      super(persisted_queries: persisted_queries)
      @connection = connection
    end

    #: (String document, String operation_name, Hash[String, untyped] variables) -> Hash[String, untyped]
    def post(document, operation_name, variables)
      exchange(payload(document, operation_name, variables)) do |payload|
        status, body, headers = transfer(payload)
        parse(status, body, headers)
      end
    end

    #: (
    #|   String _document, String operation_name, Hash[String, untyped] _variables
    #| ) { (Hash[String, untyped]) -> void } -> void
    def stream(_document, operation_name, _variables, &)
      raise ArgumentError, "#{self.class} does not run subscriptions, subscribe to #{operation_name} with a " \
                           "GraphqlRbs::HTTP or a GraphqlRbs::WebSocket"
    end

    #: [T, R] (Enumerable[T] items) { (Client, T) -> R } -> Array[R]
    def batch(items, &block) = batched(items, block) { |payloads| transfer(payloads) }

    private

    #: (Hash[String, untyped] | Array[Hash[String, untyped]] payload) -> [Integer, String, Hash[String, String]]
    def transfer(payload)
      form = form(payload)
      response = form ? post_form(form) : request(JSON.generate(payload), HEADERS)
      # The connection's own middleware may have parsed the body.
      body = response.body
      headers = response.headers.to_h { |name, value| [name.downcase, value.to_s] }
      [response.status, body.is_a?(String) ? body : JSON.generate(body), headers]
    end

    #: (Hash[String, String | Upload] form) -> untyped
    def post_form(form)
      unless defined?(::Faraday::Multipart) &&
             @connection.builder.handlers.include?(::Faraday::Multipart::Middleware)
        raise ArgumentError, "to send files, add the faraday-multipart gem and `request :multipart` to the connection"
      end

      body = form.transform_values do |value|
        next value unless value.is_a?(Upload)

        # The gem writes the name into a header as it is.
        filename = value.filename.gsub(/["\r\n]/, '"' => "%22", "\r" => "%0D", "\n" => "%0A")
        ::Faraday::Multipart::FilePart.new(value.io, value.content_type, filename)
      end
      request(body, HEADERS.merge(UPLOAD_HEADERS, "Content-Type" => "multipart/form-data"))
    end

    # The connection's middleware, such as faraday-retry, has seen Faraday's own error before.
    #: (untyped body, Hash[String, String] headers) -> untyped
    def request(body, headers)
      @connection.post(nil, body, headers)
    rescue ::Faraday::ConnectionFailed, ::Faraday::TimeoutError, ::Faraday::SSLError, *NETWORK_ERRORS => e
      raise ConnectionError, e.message
    end
  end
end
