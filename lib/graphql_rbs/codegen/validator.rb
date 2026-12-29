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
        operations.reject(&:name).map { |op| at(op, "operation must be named") } +
          document.definitions.flat_map { |definition| unknown_scalars(definition) }
                  .group_by(&:last).map { |name, uses| unknown_scalar_error(name, uses.map(&:first)) }
      end

      private

      def unknown_scalar_error(name, nodes)
        others = nodes.uniq { |node| [node.filename, node.line, node.col] }.size - 1
        more = " (used in #{others} more place#{"s" if others > 1})" if others.positive?
        at(nodes.first, "custom scalar #{name} has no coder; add it under scalars: in the config#{more}")
      end

      # Returns pairs of a node and the name of a scalar without a coder.
      def unknown_scalars(definition)
        if definition.is_a?(GraphQL::Language::Nodes::FragmentDefinition)
          return selection_scalars(definition.selections, @schema.get_type(definition.type.name))
        end

        visited = {}
        definition.variables.flat_map { |v| input_scalars(v, v.type, visited) } +
          selection_scalars(definition.selections, @schema.root_type_for_operation(definition.operation_type))
      end

      def selection_scalars(selections, parent)
        selections.flat_map do |node|
          case node
          when GraphQL::Language::Nodes::Field
            type = @schema.get_field(parent, node.name).type.unwrap
            unknown_scalar(node, type) + (type.kind.composite? ? selection_scalars(node.selections, type) : [])
          when GraphQL::Language::Nodes::InlineFragment
            selection_scalars(node.selections, node.type ? @schema.get_type(node.type.name) : parent)
          else []
          end
        end
      end

      def input_scalars(node, type_node, visited)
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

        [[node, name]]
      end

      def at(node, message)
        "#{node.filename}:#{node.line}:#{node.col}: #{message}"
      end
    end
  end
end
