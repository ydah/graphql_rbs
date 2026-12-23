# frozen_string_literal: true

module GraphqlRbs
  module Codegen
    # Adds __typename to every selection set on a union or interface, so decoding can pick the concrete class.
    class Transformer
      Nodes = GraphQL::Language::Nodes

      def initialize(schema)
        @schema = schema
      end

      def call(document)
        document.merge(definitions: document.definitions.map { |definition| definition(definition) })
      end

      private

      def definition(node)
        parent = if node.is_a?(Nodes::FragmentDefinition)
                   @schema.get_type(node.type.name)
                 else
                   @schema.root_type_for_operation(node.operation_type)
                 end
        node.merge(selections: selections(node.selections, parent))
      end

      def selections(nodes, parent)
        nodes.map do |node|
          case node
          when Nodes::Field then field(node, parent)
          when Nodes::InlineFragment
            node.merge(selections: selections(node.selections, node.type ? @schema.get_type(node.type.name) : parent))
          else node
          end
        end
      end

      def field(node, parent)
        return node if node.selections.empty?

        type = @schema.get_field(parent, node.name).type.unwrap
        children = selections(node.selections, type)
        if type.kind.abstract? && children.none? { |c| typename?(c) }
          children = [Nodes::Field.new(name: "__typename"), *children]
        end
        node.merge(selections: children)
      end

      def typename?(node)
        node.is_a?(Nodes::Field) && node.name == "__typename" && !node.alias && node.directives.empty?
      end
    end
  end
end
