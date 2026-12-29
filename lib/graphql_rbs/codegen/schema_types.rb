# frozen_string_literal: true

module GraphqlRbs
  module Codegen
    # What the types of a schema say about each other.
    class SchemaTypes
      def initialize(schema)
        @schema = schema
        @possible = {}
      end

      def type(name) = @schema.get_type(name)
      def root(operation_type) = @schema.root_type_for_operation(operation_type)
      def possible(type) = @possible[type.graphql_name] ||= @schema.possible_types(type).sort_by(&:graphql_name)

      # True when every object that can be `parent` is also a `type`, so a selection on `type` always applies.
      def covers?(type, parent) = (possible(parent) - possible(type)).empty?
      def covering(parent) = ->(type) { covers?(type, parent) }
      def applies_to(object_type) = ->(type) { possible(type).include?(object_type) }

      # An object that is of all these types has the field as the narrowest of their definitions says.
      def narrowest_field(name, types)
        types.uniq.filter_map { |type| @schema.get_field(type, name) }
             .reduce { |first, other| fits?(first.type, other.type) || !fits?(other.type, first.type) ? first : other }
      end

      private

      # True when every value of the type is also one of the other. In a valid operation they have the same lists.
      def fits?(type, other)
        return type.non_null? && fits?(type.of_type, other.of_type) if other.non_null?
        return fits?(type.of_type, other) if type.non_null?

        type.list? ? fits?(type.of_type, other.of_type) : covers?(other, type)
      end
    end
  end
end
