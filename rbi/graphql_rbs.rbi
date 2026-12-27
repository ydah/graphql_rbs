# typed: strict

module GraphqlRbs
  VERSION = T.let(T.unsafe(nil), String)
  NULL = T.let(T.unsafe(nil), GraphqlRbs::Null)

  class OperationError < StandardError; end
  class ConnectionError < OperationError; end

  class ResponseError < OperationError
    sig { returns(T::Array[GraphqlRbs::Error]) }
    def errors; end

    sig { params(errors: T::Array[GraphqlRbs::Error]).void }
    def initialize(errors); end
  end

  class HTTPError < OperationError
    sig { returns(Integer) }
    def status; end

    sig { returns(String) }
    def body; end

    sig { returns(T::Hash[String, String]) }
    def headers; end

    sig { params(status: Integer, body: String, headers: T::Hash[String, String]).void }
    def initialize(status, body, headers = {}); end
  end

  class StreamInterrupted < OperationError
    sig { returns(T.nilable(Integer)) }
    def code; end

    sig { params(message: T.nilable(String), code: T.nilable(Integer)).void }
    def initialize(message = nil, code: nil); end
  end

  class DecodeError < OperationError
    sig { params(key: T.any(String, Integer), error: StandardError).returns(GraphqlRbs::DecodeError) }
    def self.under(key, error); end

    sig { params(keys: T::Array[T.any(String, Integer)], reason: T.nilable(String)).void }
    def initialize(keys, reason = nil); end

    sig { returns(String) }
    def path; end

    sig { params(key: T.any(String, Integer)).returns(GraphqlRbs::DecodeError) }
    def prepend_key(key); end
  end

  class UnknownTypename < DecodeError
    sig { params(typename: String).void }
    def initialize(typename); end
  end

  class UnknownEnumValue < DecodeError
    sig { params(value: String).void }
    def initialize(value); end
  end

  class Error
    sig { returns(String) }
    def message; end

    sig { returns(T.nilable(T::Array[T.any(String, Integer)])) }
    def path; end

    sig { returns(T.nilable(T::Hash[String, T.untyped])) }
    def extensions; end

    sig do
      params(
        message: String,
        path: T.nilable(T::Array[T.any(String, Integer)]),
        extensions: T.nilable(T::Hash[String, T.untyped])
      ).void
    end
    def initialize(message:, path:, extensions:); end

    sig { params(raw: T.untyped).returns(T::Array[GraphqlRbs::Error]) }
    def self.list(raw); end
  end

  class Object
    sig { returns(T::Hash[Symbol, T.untyped]) }
    def to_h; end

    sig { params(state: T.untyped).returns(String) }
    def to_json(state = nil); end

    sig { params(keys: T.nilable(T::Array[Symbol])).returns(T::Hash[Symbol, T.untyped]) }
    def deconstruct_keys(keys); end

    sig { params(other: T.untyped).returns(T::Boolean) }
    def ==(other); end

    sig { params(other: T.untyped).returns(T::Boolean) }
    def eql?(other); end

    sig { returns(Integer) }
    def hash; end
  end

  class Enum
    sig { returns(String) }
    def value; end

    sig { params(state: T.untyped).returns(String) }
    def to_json(state = nil); end

    sig { params(options: T.untyped).returns(String) }
    def as_json(options = nil); end

    sig { params(value: String, unknown: T::Boolean).void }
    def initialize(value, unknown: false); end

    sig { returns(T::Boolean) }
    def unknown?; end

    sig { returns(String) }
    def to_s; end

    sig { returns(String) }
    def to_graphql; end

    sig { params(other: T.untyped).returns(T::Boolean) }
    def ==(other); end

    sig { params(other: T.untyped).returns(T::Boolean) }
    def eql?(other); end

    sig { returns(Integer) }
    def hash; end
  end

  class Null; end

  class Upload
    sig { returns(T.untyped) }
    def io; end

    sig { returns(String) }
    def filename; end

    sig { returns(String) }
    def content_type; end

    sig { params(io: T.untyped, filename: T.nilable(String), content_type: String).void }
    def initialize(io, filename: nil, content_type: T.unsafe(nil)); end

    sig { void }
    def rewind; end
  end

  class Client
    HEADERS = T.let(T.unsafe(nil), T::Hash[String, String])
    UPLOAD_HEADERS = T.let(T.unsafe(nil), T::Hash[String, String])

    sig { params(persisted_queries: T::Boolean).void }
    def initialize(persisted_queries: false); end

    sig do
      params(document: String, operation_name: String, variables: T::Hash[String, T.untyped])
        .returns(T::Hash[String, T.untyped])
    end
    def post(document, operation_name, variables); end

    sig do
      params(
        document: String,
        operation_name: String,
        variables: T::Hash[String, T.untyped],
        block: T.proc.params(response: T::Hash[String, T.untyped]).void
      ).void
    end
    def stream(document, operation_name, variables, &block); end

    sig do
      type_parameters(:T, :R)
        .params(
          items: T::Enumerable[T.type_parameter(:T)],
          block: T.proc.params(arg0: GraphqlRbs::Client, arg1: T.type_parameter(:T)).returns(T.type_parameter(:R))
        ).returns(T::Array[T.type_parameter(:R)])
    end
    def batch(items, &block); end

    private

    sig do
      params(document: String, operation_name: String, variables: T::Hash[String, T.untyped])
        .returns(T::Hash[String, T.untyped])
    end
    def payload(document, operation_name, variables); end

    sig { params(status: Integer, body: String, headers: T::Hash[String, String]).returns(T::Hash[String, T.untyped]) }
    def parse(status, body, headers = {}); end
  end

  class Faraday < Client
    sig { params(connection: T.untyped, persisted_queries: T::Boolean).void }
    def initialize(connection, persisted_queries: false); end
  end

  class HTTP < Client
    sig do
      params(
        url: T.any(String, URI::Generic),
        headers: T.any(T::Hash[String, String], T.proc.returns(T::Hash[String, String])),
        timeout: Numeric,
        keep_alive: T.nilable(Numeric),
        persisted_queries: T::Boolean
      ).void
    end
    def initialize(url, headers: T.unsafe(nil), timeout: T.unsafe(nil), keep_alive: nil, persisted_queries: false); end
  end

  class WebSocket < Client
    PROTOCOL = T.let(T.unsafe(nil), String)

    sig do
      params(
        url: T.any(String, URI::Generic),
        headers: T.any(T::Hash[String, String], T.proc.returns(T::Hash[String, String])),
        connection_params: T.any(T::Hash[String, T.untyped], T.proc.returns(T.nilable(T::Hash[String, T.untyped]))),
        timeout: Numeric
      ).void
    end
    def initialize(url, headers: T.unsafe(nil), connection_params: T.unsafe(nil), timeout: T.unsafe(nil)); end
  end

  module Testing
    sig { params(operation: String, shape: T::Hash[String, T.untyped]).void }
    def self.register(operation, shape); end

    sig do
      params(operation: T.untyped, overrides: T::Hash[T.untyped, T.untyped]).returns(T::Hash[String, T.untyped])
    end
    def self.data(operation, overrides = {}); end

    class StubClient < Client
      sig { void }
      def initialize; end

      sig do
        params(
          operation: T.untyped,
          data: T.nilable(T::Hash[T.untyped, T.untyped]),
          errors: T.nilable(T::Array[T::Hash[T.untyped, T.untyped]]),
          extensions: T.nilable(T::Hash[T.untyped, T.untyped]),
          answer: T.nilable(T.proc.params(arg0: T::Hash[String, T.untyped]).returns(T::Hash[T.untyped, T.untyped]))
        ).void
      end
      def stub(operation, data: nil, errors: nil, extensions: nil, &answer); end

      sig do
        params(
          operation: T.untyped,
          events: T.any(T::Hash[T.untyped, T.untyped], Exception),
          answer: T.nilable(
            T.proc.params(arg0: T::Hash[String, T.untyped])
             .returns(T::Array[T.any(T::Hash[T.untyped, T.untyped], Exception)])
          )
        ).void
      end
      def stub_events(operation, *events, &answer); end

      sig { params(operation: T.untyped).returns(T::Array[T::Hash[String, T.untyped]]) }
      def calls(operation); end
    end
  end

  module Scalars
    class ISO8601Time
      sig { params(value: String).returns(Time) }
      def self.decode(value); end

      sig { params(value: Time).returns(String) }
      def self.encode(value); end
    end

    class ISO8601Date
      sig { params(value: String).returns(Date) }
      def self.decode(value); end

      sig { params(value: Date).returns(String) }
      def self.encode(value); end
    end

    class BigDecimal
      sig { params(value: T.any(String, Numeric)).returns(::BigDecimal) }
      def self.decode(value); end

      sig { params(value: ::BigDecimal).returns(String) }
      def self.encode(value); end
    end

    class Passthrough
      sig { params(value: T.untyped).returns(T.untyped) }
      def self.decode(value); end

      sig { params(value: T.untyped).returns(T.untyped) }
      def self.encode(value); end
    end
  end

  sig do
    type_parameters(:T)
      .params(load: T.proc.params(arg0: T.nilable(String)).returns(T.nilable(T.type_parameter(:T))))
      .returns(T::Enumerator[T.type_parameter(:T)])
  end
  def self.pages(&load); end

  sig do
    type_parameters(:T)
      .params(max_wait: Numeric, block: T.proc.params(arg0: T.nilable(OperationError)).returns(T.type_parameter(:T)))
      .returns(T.type_parameter(:T))
  end
  def self.reconnect(max_wait: 30, &block); end

  sig { params(variables: T::Hash[String, T.untyped]).returns(T::Hash[String, T.untyped]) }
  def self.variables(variables); end

  sig { params(value: T.untyped).returns(T.untyped) }
  def self.encode(value); end

  sig do
    params(value: T.untyped, depth: Integer, block: T.proc.params(arg0: T.untyped).returns(T.untyped))
      .returns(T.untyped)
  end
  def self.map(value, depth = 0, &block); end

  sig { params(hash: T::Hash[String, T.untyped], key: String).returns(T.untyped) }
  def self.fetch(hash, key); end

  sig { params(value: T.untyped).returns(T.untyped) }
  def self.non_null(value); end

  sig do
    params(hash: T::Hash[String, T.untyped], key: String, block: T.proc.params(arg0: T.untyped).returns(T.untyped))
      .returns(T.untyped)
  end
  def self.required(hash, key, &block); end

  sig do
    params(hash: T::Hash[String, T.untyped], key: String, block: T.proc.params(arg0: T.untyped).returns(T.untyped))
      .returns(T.untyped)
  end
  def self.optional(hash, key, &block); end

  sig { params(values: T.untyped, block: T.proc.params(arg0: T.untyped).returns(T.untyped)).returns(T.untyped) }
  def self.list(values, &block); end
end
