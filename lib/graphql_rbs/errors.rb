# typed: strict
# frozen_string_literal: true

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
      return [] if raw.nil?

      raw.map { |e| new(message: e.fetch("message").to_s, path: e["path"], extensions: e["extensions"]) }
    end
  end

  class ResponseError < StandardError
    #: Array[GraphqlRbs::Error]
    attr_reader :errors

    #: (Array[GraphqlRbs::Error] errors) -> void
    def initialize(errors)
      @errors = errors
      super(errors.empty? ? "response has no data" : errors.map(&:message).join(", "))
    end
  end

  class HTTPError < StandardError
    #: Integer
    attr_reader :status

    #: String
    attr_reader :body

    #: (Integer status, String body) -> void
    def initialize(status, body)
      @status = status
      @body = body
      super("HTTP #{status}: #{body[0, 200]}")
    end
  end

  class DecodeError < StandardError
    #: String
    attr_reader :path

    #: (String path) -> void
    def initialize(path)
      @path = path
      super("missing value for non-null field at #{path}")
    end
  end

  class UnknownTypename < StandardError; end
  class UnknownEnumValue < StandardError; end
end
