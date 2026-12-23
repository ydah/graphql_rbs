# typed: strict
# frozen_string_literal: true

require "json"
require "graphql_rbs"

module GraphqlRbs
  # Test support; not loaded by graphql_rbs itself.
  module Testing
    # A Client that answers with responses registered per generated operation class.
    class StubClient < Client
      #: -> void
      def initialize
        super
        @responses = {} #: Hash[String, Hash[String, untyped]]
        @calls = {} #: Hash[String, Array[Hash[String, untyped]]]
      end

      # Registers what the operation returns, replacing an earlier response. The hashes may use symbol keys. Data that
      # the operation cannot decode raises a DecodeError here rather than in the code under test.
      #: (
      #|   untyped operation, ?data: Hash[untyped, untyped]?, ?errors: Array[Hash[untyped, untyped]]?,
      #|   ?extensions: Hash[untyped, untyped]?
      #| ) -> void
      def stub(operation, data: nil, errors: nil, extensions: nil)
        response = JSON.parse(JSON.generate({ data:, errors:, extensions: }.compact))
        operation.const_get(:Data).from_h(response["data"]) if data
        GraphqlRbs::Error.list(response["errors"])
        @responses[operation.const_get(:DOCUMENT)] = response
      end

      # The variables of every call of the operation, as they would be sent.
      #: (untyped operation) -> Array[Hash[String, untyped]]
      def calls(operation) = @calls.fetch(operation.const_get(:DOCUMENT), [])

      #: (String document, String operation_name, Hash[String, untyped] variables) -> Hash[String, untyped]
      def post(document, operation_name, variables)
        response = @responses.fetch(document) { raise ArgumentError, "no response is stubbed for #{operation_name}" }
        (@calls[document] ||= []) << variables
        response
      end
    end
  end
end
