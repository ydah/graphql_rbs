# typed: strict
# frozen_string_literal: true

require "cgi/escape"

module GraphqlRbs
  # One entry of the "errors" array of a GraphQL response.
  class Error
    #: String
    attr_reader :message

    #: Array[String | Integer]?
    attr_reader :path

    #: Hash[String, untyped]?
    attr_reader :extensions

    #: (message: String, path: Array[String | Integer]?, extensions: Hash[String, untyped]?) -> void
    def initialize(message:, path:, extensions:)
      @message = message
      @path = path
      @extensions = extensions
      freeze
    end

    #: (untyped raw) -> Array[GraphqlRbs::Error]
    def self.list(raw)
      return [] unless raw # some servers send false

      raw.map { |e| new(message: e.fetch("message").to_s, path: e["path"], extensions: e["extensions"]) }
    end
  end

  # Whatever keeps an operation from returning its data.
  class OperationError < StandardError
  end

  # The network failed. The cause is the error of the network, such as Errno::ECONNREFUSED or Net::ReadTimeout. The
  # server may have run the operation all the same.
  class ConnectionError < OperationError
  end

  class ResponseError < OperationError
    #: Array[GraphqlRbs::Error]
    attr_reader :errors

    #: (Array[GraphqlRbs::Error] errors) -> void
    def initialize(errors)
      @errors = errors
      super(errors.empty? ? "response has no data" : errors.map(&:message).join(", "))
    end
  end

  # The connection of a subscription ended before the server completed it.
  class StreamInterrupted < OperationError
    # The code that a WebSocket server closed the connection with, such as 4403 when it refuses the client.
    #: Integer?
    attr_reader :code

    #: (?String? message, ?code: Integer?) -> void
    def initialize(message = nil, code: nil)
      @code = code
      super(message)
    end
  end

  class HTTPError < OperationError
    #: Integer
    attr_reader :status

    #: String
    attr_reader :body

    # By their names in lower case, such as "retry-after".
    #: Hash[String, String]
    attr_reader :headers

    #: (Integer status, String body, ?Hash[String, String] headers) -> void
    def initialize(status, body, headers = {})
      @status = status
      # Net::HTTP leaves every body in binary, which cannot be joined with other text, for example in a log.
      text = body.encoding == Encoding::BINARY ? body.dup.force_encoding(Encoding::UTF_8) : body
      @body = text.valid_encoding? ? text : body #: String
      @headers = headers
      super("HTTP #{status}: #{excerpt(text)}")
    end

    private

    # An error page of a server says what is wrong after its styles and scripts.
    #: (String text) -> String
    def excerpt(text)
      start = text[0, 200].to_s.scrub
      return start unless start.lstrip.start_with?("<")

      markup = %r{<head\b.*?</head>|<script\b.*?</script>|<style\b.*?</style>|<!--.*?-->|<[^>]*>}mi
      words = CGI.unescapeHTML(text[0, 100_000].to_s.scrub.gsub(markup, " ")).split.join(" ")
      words.empty? ? start : words[0, 200].to_s
    end
  end

  # A response value that does not fit the generated types. The path is the value's position in the response.
  class DecodeError < OperationError
    # Adds one step to the path of an error raised while decoding the value at key. Anything else that was raised, by
    # a scalar coder for example, becomes a DecodeError whose cause is the original error.
    #: (String | Integer key, StandardError error) -> GraphqlRbs::DecodeError
    def self.under(key, error)
      error = new([], error.message) unless error.is_a?(DecodeError)
      error.prepend_key(key)
    end

    #: (Array[String | Integer] keys, ?String? reason) -> void
    def initialize(keys, reason = nil)
      @keys = keys
      @reason = reason
      super()
    end

    #: -> String
    def path = @keys.join(".")

    #: -> String
    def to_s
      @reason ? "invalid value at #{path}: #{@reason}" : "missing value for non-null field at #{path}"
    end

    #: (String | Integer key) -> GraphqlRbs::DecodeError
    def prepend_key(key)
      @keys = [key, *@keys]
      self
    end
  end

  class UnknownTypename < DecodeError
    #: (String typename) -> void
    def initialize(typename)
      super([], typename)
    end

    #: -> String
    def to_s = "#{path}: #{@reason}"
  end

  class UnknownEnumValue < DecodeError
    #: (String value) -> void
    def initialize(value)
      super([], value)
    end

    #: -> String
    def to_s = path.empty? ? @reason.to_s : "#{path}: #{@reason}"
  end
end
