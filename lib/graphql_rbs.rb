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

  # Runs the block again whenever a connection fails in it, with the error, which is nil at first. Waits up to a second
  # before, then up to twice as long every time, but never longer than max_wait. A connection that lasted longer than
  # that starts over. An error that would only come again, such as a refused token, is raised.
  #: [T] (?max_wait: Numeric) { (GraphqlRbs::OperationError?) -> T } -> T
  def self.reconnect(max_wait: 30, &)
    longest = max_wait #: untyped
    error = nil #: GraphqlRbs::OperationError?
    failures = 0
    started_at = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    begin
      yield error
    rescue ConnectionError, StreamInterrupted, HTTPError => e
      raise unless temporary?(e)

      failures = 0 if Process.clock_gettime(Process::CLOCK_MONOTONIC) - started_at > longest
      sleep((0.5 + (rand / 2)) * (2.0**failures).clamp(0, longest)) # not all clients of a server at once
      failures += 1
      error = e
      started_at = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      retry
    end
  end

  # The codes from 4400 to 4499 have the meanings of HTTP's statuses.
  #: (GraphqlRbs::OperationError error) -> bool
  def self.temporary?(error)
    case error
    when HTTPError then error.status >= 500 || [408, 429].include?(error.status)
    when StreamInterrupted then !(4400..4499).cover?(error.code) || error.code == 4408
    else true
    end
  end
  private_class_method :temporary?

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
