# typed: strict

module GraphqlRbs
  VERSION = T.let(T.unsafe(nil), String)
  NULL = T.let(T.unsafe(nil), GraphqlRbs::Null)

  class ResponseError < StandardError
    sig { returns(T::Array[GraphqlRbs::Error]) }
    def errors; end

    sig { params(errors: T::Array[GraphqlRbs::Error]).void }
    def initialize(errors); end
  end

  class HTTPError < StandardError
    sig { returns(Integer) }
    def status; end

    sig { returns(String) }
    def body; end

    sig { params(status: Integer, body: String).void }
    def initialize(status, body); end
  end

  class DecodeError < StandardError
    sig { returns(String) }
    def path; end

    sig { params(path: String).void }
    def initialize(path); end
  end

  class UnknownTypename < StandardError; end

  class UnknownEnumValue < StandardError; end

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

    sig { params(_keys: T.nilable(T::Array[Symbol])).returns(T::Hash[Symbol, T.untyped]) }
    def deconstruct_keys(_keys); end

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

  class Client
    sig do
      params(document: String, operation_name: String, variables: T::Hash[String, T.untyped])
        .returns(T::Hash[String, T.untyped])
    end
    def post(document, operation_name, variables); end
  end

  class HTTP < Client
    sig do
      params(
        url: T.any(String, URI::Generic),
        headers: T.proc.returns(T::Hash[String, String]),
        timeout: Numeric
      ).void
    end
    def initialize(url, headers: T.unsafe(nil), timeout: T.unsafe(nil)); end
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

  sig { params(variables: T::Hash[String, T.untyped]).returns(T::Hash[String, T.untyped]) }
  def self.variables(variables); end

  sig { params(value: T.untyped).returns(T.untyped) }
  def self.encode(value); end

  sig { params(value: T.untyped, block: T.proc.params(arg0: T.untyped).returns(T.untyped)).returns(T.untyped) }
  def self.map(value, &block); end

  sig { params(hash: T::Hash[String, T.untyped], key: String, path: String).returns(T.untyped) }
  def self.fetch(hash, key, path); end

  sig { params(value: T.untyped, path: String).returns(T.untyped) }
  def self.non_null(value, path); end

  sig { params(path: String, key: T.any(String, Integer)).returns(String) }
  def self.path(path, key); end
end
