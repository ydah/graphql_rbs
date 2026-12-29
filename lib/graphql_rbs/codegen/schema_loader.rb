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

      # Finds what graphql-ruby fails on without naming it.
      class Mistakes < GraphQL::Language::Visitor
        def self.in(document)
          defined = document.definitions.grep(GraphQL::Language::Nodes::DirectiveDefinition).map(&:name)
          new(document, defined + GraphQL::Schema.default_directives.keys).tap(&:visit).found
        end

        attr_reader :found

        def initialize(document, directives)
          super(document)
          @directives = directives
          @found = []
        end

        def on_directive(node, parent)
          add(node, "directive @#{node.name} is not defined") unless @directives.include?(node.name)
          super
        end

        def on_field_definition(node, parent)
          add(node, "field #{node.name} has no type") unless node.type
          super
        end

        def on_input_value_definition(node, parent)
          add(node, "#{node.name} has no type") unless node.type
          super
        end

        private

        def add(node, message) = @found << [node.line, node.col, message]
      end
      private_constant :Mistakes

      # graphql-ruby goes through a type's ancestors for every lookup, and a loaded schema does not change.
      module FieldCache
        def get_field(parent, name, *)
          return super unless parent.is_a?(Module)

          fields = ((@field_cache ||= {}.compare_by_identity)[parent] ||= {})
          fields.fetch(name) { fields[name] = super }
        end
      end
      private_constant :FieldCache

      module_function

      def load(path)
        schema = parse(path).extend(FieldCache)
        LEGACY_RULES.each { |rule| schema.public_send(rule, false) if schema.respond_to?(rule) }
        schema.validate_timeout(nil) # it protects a server from its clients, and failed a project with many operations
        schema
      end

      def parse(path)
        text = File.read(path, encoding: "UTF-8")
        path.end_with?(".json") ? parse_json(path, JSON.parse(text)) : parse_sdl(path, text)
      rescue Errno::ENOENT
        raise Error, "schema not found: #{path}"
      rescue GraphQL::Error, JSON::ParserError => e
        raise Error, "#{path}: #{e.message}"
      end

      def parse_sdl(path, text)
        DefaultedDeprecations.build(GraphQL::Schema.method(:from_definition), text) do |reasons|
          document = DefaultedDeprecations.take_from_sdl(GraphQL.parse(text), reasons)
          GraphQL::Schema::BuildFromDefinition.from_document(GraphQL::Schema, document, default_resolve: nil)
        end
      rescue GraphQL::Error
        raise
      rescue StandardError => e # graphql-ruby checks little and fails with any error
        mistakes = Mistakes.in(GraphQL.parse(text)).map { |line, col, message| "#{path}:#{line}:#{col}: #{message}" }
        raise Error, mistakes.empty? ? "#{path}: invalid schema: #{e.message}" : mistakes.join("\n")
      end

      def parse_json(path, json)
        json = { "data" => json } unless json.is_a?(Hash) && (json.key?("data") || json.key?("errors"))
        unless json["data"].is_a?(Hash) && json["data"]["__schema"].is_a?(Hash)
          errors = " but errors: #{JSON.generate(json["errors"])}" if json["errors"]
          raise Error, "#{path}: not the result of an introspection query, it has no __schema#{errors}"
        end

        from_introspection(json)
      rescue KeyError, NoMethodError, TypeError, ArgumentError => e
        raise Error, "#{path}: invalid introspection result: #{e.message}"
      end

      # graphql-ruby leaves out @oneOf and the interfaces of an interface.
      def from_introspection(json)
        schema = DefaultedDeprecations.build(GraphQL::Schema.method(:from_introspection), json) do |reasons|
          GraphQL::Schema.from_introspection(DefaultedDeprecations.take_from_json(json, reasons))
        end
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

        schema = parse_json(url.sub(%r{//[^/]*@}, "//"), response)
        path.end_with?(".json") ? "#{JSON.pretty_generate(response)}\n" : schema.to_definition
      rescue HTTPError, ConnectionError, ArgumentError, URI::InvalidURIError => e
        raise Error, "#{url}: #{e.message}".gsub(%r{//[^/\s]*@}, "//") # without a user and a password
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
