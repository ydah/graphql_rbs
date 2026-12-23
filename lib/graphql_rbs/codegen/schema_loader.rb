# frozen_string_literal: true

require "json"

module GraphqlRbs
  module Codegen
    module SchemaLoader
      module_function

      def load(path)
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
