# typed: strict
# frozen_string_literal: true

require_relative "graphql_rbs/version"
require_relative "graphql_rbs/errors"
require_relative "graphql_rbs/object"
require_relative "graphql_rbs/enum"
require_relative "graphql_rbs/upload"
require_relative "graphql_rbs/rounds"
require_relative "graphql_rbs/client"
require_relative "graphql_rbs/event_stream"
require_relative "graphql_rbs/http"
require_relative "graphql_rbs/faraday"
require_relative "graphql_rbs/web_socket"
require_relative "graphql_rbs/scalars"

module GraphqlRbs
  class Null
    #: -> String
    def inspect = "GraphqlRbs::NULL"
  end

  # Passed as a variable or input field to send an explicit null; nil means "omit".
  NULL = Null.new.freeze #: GraphqlRbs::Null

  # Every page of a connection. The block gets the cursor to load after, nil at first, and returns the connection,
  # which needs pageInfo { hasNextPage endCursor }, or nil to stop.
  #: [T] () { (String?) -> T? } -> Enumerator[T]
  def self.pages(&load)
    Enumerator.new do |pages|
      after = nil #: String?
      loop do
        connection = load.call(after) #: untyped
        break if connection.nil?

        pages << connection
        info = connection.page_info
        break unless info.has_next_page

        previous = after
        after = info.end_cursor
        # Going on would load the same pages forever.
        raise ArgumentError, "the next page starts at the same cursor" if after.nil? || after == previous
      end
    end
  end

  #: (Hash[String, untyped] variables) -> Hash[String, untyped]
  def self.variables(variables)
    variables.compact.transform_values { |value| encode(value) }
  end

  #: (untyped value) -> untyped
  def self.encode(value)
    case value
    when Null then nil
    when Array then value.map { |v| encode(v) }
    else value.respond_to?(:to_graphql) ? value.to_graphql : value
    end
  end

  # Yields the scalars in lists nested depth levels deep. An array below that is the value of a scalar.
  #: (untyped value, ?Integer depth) { (untyped) -> untyped } -> untyped
  def self.map(value, depth = 0, &block)
    return value if value.nil? || value.is_a?(Null)

    depth.zero? ? yield(value) : value.map { |v| map(v, depth - 1, &block) }
  end

  #: (Hash[String, untyped] hash, String key) -> untyped
  def self.fetch(hash, key)
    value = hash[key]
    raise DecodeError, [key] if value.nil?

    value
  end

  #: (untyped value) -> untyped
  def self.non_null(value)
    raise DecodeError, [] if value.nil?

    value
  end

  # The helpers below learn the position of a value only when decoding it fails: each one puts its key or index in
  # front of the error's path on the way up, so a response that decodes costs no path strings.

  #: (Hash[String, untyped] hash, String key) { (untyped) -> untyped } -> untyped
  def self.required(hash, key, &)
    value = fetch(hash, key)
    begin
      yield value
    rescue StandardError => e
      raise DecodeError.under(key, e)
    end
  end

  #: (Hash[String, untyped] hash, String key) { (untyped) -> untyped } -> untyped
  def self.optional(hash, key, &)
    value = hash[key]
    return if value.nil?

    begin
      yield value
    rescue StandardError => e
      raise DecodeError.under(key, e)
    end
  end

  #: (untyped values) { (untyped) -> untyped } -> untyped
  def self.list(values, &)
    index = -1
    values.map do |value|
      index += 1
      yield value
    rescue StandardError => e
      raise DecodeError.under(index, e)
    end
  end
end
