# frozen_string_literal: true

module GraphqlRbs
  module Codegen
    class Validator
      BUILTIN_SCALARS = %w[String Int Float Boolean ID].freeze

      # Returns warnings for the fragments that nothing uses. The documents that are sent do not have them.
      def self.validate!(schema, document, config)
        unused, errors = schema.validate(document).partition do |e|
          e.is_a?(GraphQL::StaticValidation::FragmentsAreUsedError) &&
            e.nodes.first.is_a?(GraphQL::Language::Nodes::FragmentDefinition)
        end
        errors = errors.empty? ? new(schema, config).errors(document) : errors.map { |e| located(e) }
        raise Error, errors.join("\n") unless errors.empty?

        unused.map { |e| located(e) }
      end

      def self.located(error)
        loc = error.to_h["locations"]&.first || {}
        "#{loc["filename"]}:#{loc["line"]}:#{loc["column"]}: #{error.message}"
      end

      def initialize(schema, config)
        @schema = schema
        @config = config
      end

      def errors(document)
        operations = document.definitions.grep(GraphQL::Language::Nodes::OperationDefinition)
        fragment_names = document.definitions.grep(GraphQL::Language::Nodes::FragmentDefinition).map(&:name)
        operations.flat_map { |op| operation_errors(op, fragment_names) } +
          document.definitions.flat_map { |definition| scalar_errors(definition) }.uniq
      end

      private

      def operation_errors(op, fragment_names)
        [
          ("operation must be named" unless op.name),
          ("operation #{op.name} has the same name as a fragment" if fragment_names.include?(op.name))
        ].compact.map { |message| at(op, message) }
      end

      def scalar_errors(definition)
        if definition.is_a?(GraphQL::Language::Nodes::FragmentDefinition)
          return selection_scalar_errors(definition.selections, @schema.get_type(definition.type.name))
        end

        visited = {}
        definition.variables.flat_map { |v| input_scalar_errors(v, v.type, visited) } +
          selection_scalar_errors(definition.selections, @schema.root_type_for_operation(definition.operation_type))
      end

      def selection_scalar_errors(selections, parent)
        selections.flat_map do |node|
          case node
          when GraphQL::Language::Nodes::Field
            type = @schema.get_field(parent, node.name).type.unwrap
            unknown_scalar(node, type) + (type.kind.composite? ? selection_scalar_errors(node.selections, type) : [])
          when GraphQL::Language::Nodes::InlineFragment
            selection_scalar_errors(node.selections, node.type ? @schema.get_type(node.type.name) : parent)
          else []
          end
        end
      end

      def input_scalar_errors(node, type_node, visited)
        type_node = type_node.of_type until type_node.is_a?(GraphQL::Language::Nodes::TypeName)
        walk_input(node, @schema.get_type(type_node.name), visited)
      end

      def walk_input(node, type, visited)
        return unknown_scalar(node, type) unless type.kind.input_object?
        return [] if visited[type.graphql_name]

        visited[type.graphql_name] = true
        type.arguments.values.flat_map { |arg| walk_input(node, arg.type.unwrap, visited) }
      end

      def unknown_scalar(node, type)
        name = type.graphql_name
        return [] unless type.kind.scalar? && !BUILTIN_SCALARS.include?(name) && !@config.scalars.key?(name)

        [at(node, "custom scalar #{name} has no coder; add it under scalars: in the config")]
      end

      def at(node, message)
        "#{node.filename}:#{node.line}:#{node.col}: #{message}"
      end
    end
  end
end
