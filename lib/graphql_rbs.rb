# typed: strict
# frozen_string_literal: true

require_relative "graphql_rbs/version"
require_relative "graphql_rbs/errors"
require_relative "graphql_rbs/object"
require_relative "graphql_rbs/enum"
require_relative "graphql_rbs/client"
require_relative "graphql_rbs/http"
require_relative "graphql_rbs/scalars"

module GraphqlRbs
  class Null
    #: -> String
    def inspect = "GraphqlRbs::NULL"
  end

  # Passed as a variable or input field to send an explicit null; nil means "omit".
  NULL = Null.new.freeze #: GraphqlRbs::Null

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

  #: (untyped value) { (untyped) -> untyped } -> untyped
  def self.map(value, &block)
    case value
    when nil, Null then value
    when Array then value.map { |v| map(v, &block) }
    else yield value
    end
  end

  #: (Hash[String, untyped] hash, String key, String path) -> untyped
  def self.fetch(hash, key, path)
    non_null(hash[key], path(path, key))
  end

  #: (untyped value, String path) -> untyped
  def self.non_null(value, path)
    raise DecodeError, path if value.nil?

    value
  end

  #: (String path, String | Integer key) -> String
  def self.path(path, key)
    path.empty? ? key.to_s : "#{path}.#{key}"
  end
end
