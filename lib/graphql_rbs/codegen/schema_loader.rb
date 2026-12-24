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
      # What the options of GraphQL::Introspection.query need from the server.
      CAPABILITIES = {
        include_schema_description: %w[schema.description],
        include_specified_by_url: %w[type.specifiedByURL],
        include_is_one_of: %w[type.isOneOf],
        include_is_repeatable: %w[directive.isRepeatable],
        include_deprecated_args: %w[input.isDeprecated field.args.includeDeprecated directive.args.includeDeprecated
                                    type.inputFields.includeDeprecated]
      }.freeze
      # Asks a server which newer parts of introspection it knows, because it refuses a query with an unknown one.
      CAPABILITIES_QUERY = <<~GRAPHQL
        query Capabilities {
          schema: __type(name: "__Schema") { ...Fields }
          type: __type(name: "__Type") { ...Fields }
          field: __type(name: "__Field") { ...Fields }
          directive: __type(name: "__Directive") { ...Fields }
          input: __type(name: "__InputValue") { ...Fields }
        }
        fragment Fields on __Type { fields { name args { name } } }
      GRAPHQL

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
        from_introspection(json.key?("data") ? json : { "data" => json })
      rescue Errno::ENOENT
        raise Error, "schema not found: #{path}"
      rescue GraphQL::Error, JSON::ParserError => e
        raise Error, "#{path}: #{e.message}"
      end

      # graphql-ruby leaves out @oneOf and the interfaces of an interface.
      def from_introspection(json)
        schema = GraphQL::Schema.from_introspection(json)
        json["data"]["__schema"]["types"].each do |type|
          loaded = schema.get_type(type["name"])
          loaded.one_of if type["isOneOf"]
          next unless type["kind"] == "INTERFACE"

          type["interfaces"]&.each { |interface| loaded.implements(schema.get_type(interface["name"])) }
        end
        schema
      end

      # Returns the schema of a server as JSON or, unless path ends in .json, as SDL.
      def fetch(url, headers, path)
        client = GraphqlRbs::HTTP.new(url, headers: -> { headers })
        response = client.post(GraphQL::Introspection.query(**capabilities(client)), "IntrospectionQuery", {})
        if response["errors"]
          raise Error, "introspection failed: #{response["errors"].map { |e| e["message"] }.join(", ")}"
        end
        return "#{JSON.pretty_generate(response)}\n" if path.end_with?(".json")

        from_introspection(response).to_definition
      rescue HTTPError, IOError, SocketError, SystemCallError, Timeout::Error, OpenSSL::SSL::SSLError,
             ArgumentError, URI::InvalidURIError => e
        raise Error, "#{url}: #{e.message}"
      end

      def capabilities(client)
        data = client.post(CAPABILITIES_QUERY, "Capabilities", {})["data"].to_h.compact
        known = data.flat_map do |type, fields|
          fields["fields"].to_a.flat_map do |field|
            name = "#{type}.#{field["name"]}"
            [name, *field["args"].map { |arg| "#{name}.#{arg["name"]}" }]
          end
        end
        CAPABILITIES.transform_values { |needed| (needed - known).empty? }
      end
    end
  end
end
