# typed: strict
# frozen_string_literal: true

require "json"
require "graphql_rbs"

module GraphqlRbs
  # Test support; not loaded by graphql_rbs itself.
  module Testing
    @shapes = {} #: Hash[String, untyped]

    # Called by the file that the generator writes for the config's testing key.
    #: (String operation, Hash[String, untyped] shape) -> void
    def self.register(operation, shape)
      @shapes[operation] = shape
    end

    # Response data for the operation: the overrides, completed with a sample value for each non-null field they leave
    # out. A nullable field is nil and a list is empty unless given. The overrides use the response's keys.
    #: (untyped operation, ?Hash[untyped, untyped] overrides) -> Hash[String, untyped]
    def self.data(operation, overrides = {})
      shape = @shapes.fetch(operation.name) do
        raise ArgumentError, "#{operation.name} is not registered; require the file the config's testing key names"
      end
      Sample.fill(shape, JSON.parse(JSON.generate(overrides)), [])
    end

    module Sample
      NOT_GIVEN = ::Object.new.freeze #: untyped

      #: (untyped shape, untyped given, Array[String | Integer] path) -> untyped
      def self.fill(shape, given, path)
        return object(shape, given, path) if shape.is_a?(Hash)

        kind, inner, other = shape
        return union(inner, other, given, path) if kind == :union
        return list(inner, given, path) if kind == :list
        return given.nil? || given.equal?(NOT_GIVEN) ? nil : fill(inner, given, path) if kind == :null
        return given unless given.equal?(NOT_GIVEN)
        if kind == :sample_missing
          raise ArgumentError,
                "give #{path.join(".")}, or set scalars.#{inner}.sample in the config"
        end

        inner
      end

      #: (Hash[String, untyped] fields, untyped given, Array[String | Integer] path) -> untyped
      def self.object(fields, given, path)
        given = Hash.new if given.equal?(NOT_GIVEN) # rubocop:disable Style/EmptyLiteral
        return given unless given.is_a?(Hash)

        unknown = given.keys - fields.keys - ["__typename"] # which the generator adds to selections on abstract types
        unless unknown.empty?
          raise ArgumentError, "the operation does not select #{[*path, unknown.first].join(".")}; " \
                               "it selects #{fields.keys.join(", ")}"
        end
        given.merge(fields.to_h do |key, shape|
          # Under an alias, __typename still has to name the type that the overrides chose.
          chosen = shape.is_a?(Array) && shape.first == :typename
          default = chosen ? given.fetch("__typename", NOT_GIVEN) : NOT_GIVEN
          [key, fill(shape, given.fetch(key, default), [*path, key])]
        end)
      end

      #: (untyped shape, untyped given, Array[String | Integer] path) -> untyped
      def self.list(shape, given, path)
        return [] if given.equal?(NOT_GIVEN)
        return given unless given.is_a?(Array)

        given.each_with_index.map { |element, index| fill(shape, element, [*path, index]) }
      end

      # __typename picks the type; without it, the first one the operation has a type condition for.
      #: (Hash[String, untyped] variants, untyped other, untyped given, Array[String | Integer] path) -> untyped
      def self.union(variants, other, given, path)
        return given unless given.is_a?(Hash) || given.equal?(NOT_GIVEN)

        given = Hash.new if given.equal?(NOT_GIVEN) # rubocop:disable Style/EmptyLiteral
        name = given.fetch("__typename") { variants.keys.first }
        fields = variants.fetch(name, other)
        raise ArgumentError, "#{path.join(".")} cannot be a #{name}" if fields.nil?

        object({ **fields, "__typename" => [:value, name] }, { **given, "__typename" => name }, path)
      end
    end
    private_constant :Sample

    # A Client that answers with responses registered per generated operation class.
    class StubClient < Client
      #: -> void
      def initialize
        super
        @responses = {} #: Hash[String, ^(Hash[String, untyped]) -> Array[untyped]]
        @calls = {} #: Hash[String, Array[Hash[String, untyped]]]
      end

      # Registers what the operation returns, replacing an earlier response. The hashes may use symbol keys. Data that
      # the operation cannot decode raises a DecodeError here rather than in the code under test. A block answers
      # every call instead: it gets the variables as they would be sent, and returns a hash of the same keywords.
      #: (
      #|   untyped operation, ?data: Hash[untyped, untyped]?, ?errors: Array[Hash[untyped, untyped]]?,
      #|   ?extensions: Hash[untyped, untyped]?
      #| ) ?{ (Hash[String, untyped]) -> Hash[untyped, untyped] } -> void
      def stub(operation, data: nil, errors: nil, extensions: nil, &answer)
        return stub_events(operation, { data:, errors:, extensions: }.compact) unless answer

        @responses[operation.const_get(:DOCUMENT)] = ->(variables) { check(operation, [answer.call(variables)]) }
      end

      # Registers what a subscription yields, in order: hashes with data, errors and extensions, checked like stub's.
      # An exception among them, such as a StreamInterrupted, is raised at its place. A block answers every
      # subscription instead: it gets the variables as they would be sent, and returns an array of the same.
      #: (
      #|   untyped operation, *(Hash[untyped, untyped] | Exception) events
      #| ) ?{ (Hash[String, untyped]) -> Array[Hash[untyped, untyped] | Exception] } -> void
      def stub_events(operation, *events, &answer)
        responses = check(operation, events)
        @responses[operation.const_get(:DOCUMENT)] =
          answer ? ->(variables) { check(operation, answer.call(variables)) } : ->(_variables) { responses }
      end

      # The variables of every call of the operation, as they would be sent.
      #: (untyped operation) -> Array[Hash[String, untyped]]
      def calls(operation) = @calls.fetch(operation.const_get(:DOCUMENT), [])

      #: (String document, String operation_name, Hash[String, untyped] variables) -> Hash[String, untyped]
      def post(document, operation_name, variables)
        stream(document, operation_name, variables) { |response| return response }
        raise ArgumentError, "no response is stubbed for #{operation_name}"
      end

      #: (
      #|   String document, String operation_name, Hash[String, untyped] variables
      #| ) { (Hash[String, untyped]) -> void } -> void
      def stream(document, operation_name, variables, &block)
        record(document, operation_name, variables).each do |event|
          raise event if event.is_a?(Exception)

          block.call(event)
        end
      end

      private

      #: (untyped operation, Array[Hash[untyped, untyped] | Exception] events) -> Array[untyped]
      def check(operation, events)
        events.map do |event|
          next event if event.is_a?(Exception)

          response = JSON.parse(JSON.generate(event)) #: Hash[String, untyped]
          operation.const_get(:Data).from_h(response["data"]) if response["data"]
          GraphqlRbs::Error.list(response["errors"])
          response
        end
      end

      #: (String document, String operation_name, Hash[String, untyped] variables) -> Array[untyped]
      def record(document, operation_name, variables)
        answer = @responses.fetch(document) { raise ArgumentError, "no response is stubbed for #{operation_name}" }
        (@calls[document] ||= []) << variables
        answer.call(variables)
      end
    end
  end
end
