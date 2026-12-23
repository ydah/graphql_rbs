# frozen_string_literal: true

require "json"

module GraphqlRbs
  module Codegen
    module SchemaLoader
      # graphql-ruby accepts these unless told not to, but the spec forbids them and other servers reject them.
      LEGACY_RULES = %i[
        allow_legacy_invalid_empty_selections_on_union allow_legacy_invalid_field_conflicts
        allow_legacy_invalid_return_type_conflicts allow_legacy_invalid_variable_usages
      ].freeze

      module_function

      def load(path)
        schema = parse(path)
        LEGACY_RULES.each { |rule| schema.public_send(rule, false) if schema.respond_to?(rule) }
        schema
      end

      def parse(path)
        text = File.read(path, encoding: "UTF-8")
        return GraphQL::Schema.from_definition(text) unless path.end_with?(".json")

        json = JSON.parse(text)
        GraphQL::Schema.from_introspection(json.key?("data") ? json : { "data" => json })
      rescue Errno::ENOENT
        raise Error, "schema not found: #{path}"
      rescue GraphQL::Error, JSON::ParserError => e
        raise Error, "#{path}: #{e.message}"
      end

      def fetch(url, headers)
        response = GraphqlRbs::HTTP.new(url, headers: -> { headers })
                                   .post(GraphQL::Introspection::INTROSPECTION_QUERY, "IntrospectionQuery", {})
        if response["errors"]
          raise Error, "introspection failed: #{response["errors"].map do |e|
            e["message"]
          end.join(", ")}"
        end

        "#{JSON.pretty_generate(response)}\n"
      end
    end
  end
end
