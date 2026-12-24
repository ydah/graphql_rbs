# frozen_string_literal: true

module GraphqlRbs
  module Codegen
    # Finds the deprecated fields, arguments and enum values that the operations use. Expects a valid document.
    class Deprecations
      def self.warnings(schema, document)
        new(schema).tap { |deprecations| document.definitions.each { |d| deprecations.visit(d) } }.warnings
      end

      attr_reader :warnings

      def initialize(schema)
        @schema = schema
        @warnings = []
      end

      def visit(definition)
        if definition.is_a?(GraphQL::Language::Nodes::FragmentDefinition)
          return visit_selections(definition.selections, @schema.get_type(definition.type.name))
        end

        definition.variables.each { |v| visit_value(v.default_value, @schema.type_from_ast(v.type)) }
        visit_selections(definition.selections, @schema.root_type_for_operation(definition.operation_type))
      end

      private

      def visit_selections(selections, parent)
        selections.each do |node|
          case node
          when GraphQL::Language::Nodes::Field
            field = @schema.get_field(parent, node.name)
            name = "#{parent.graphql_name}.#{node.name}"
            check(node, name, field)
            node.arguments.each { |argument| visit_argument(argument, "#{name}(#{argument.name}:)", field) }
            visit_selections(node.selections, field.type.unwrap)
          when GraphQL::Language::Nodes::InlineFragment
            visit_selections(node.selections, node.type ? @schema.get_type(node.type.name) : parent)
          end
        end
      end

      def visit_argument(node, name, owner)
        argument = owner.arguments.fetch(node.name)
        check(node, name, argument)
        visit_value(node.value, argument.type)
      end

      # A custom scalar may take literals of any shape, so the type decides too.
      def visit_value(value, type)
        type = type.unwrap
        case value
        when Array then value.each { |v| visit_value(v, type) }
        when GraphQL::Language::Nodes::Enum
          check(value, "#{type.graphql_name}.#{value.name}", type.values.fetch(value.name)) if type.kind.enum?
        when GraphQL::Language::Nodes::InputObject
          return unless type.kind.input_object?

          value.arguments.each { |node| visit_argument(node, "#{type.graphql_name}.#{node.name}", type) }
        end
      end

      def check(node, name, member)
        reason = member.deprecation_reason or return
        @warnings << "#{node.filename}:#{node.line}:#{node.col}: #{name} is deprecated: #{reason.split.join(" ")}"
      end
    end
  end
end
