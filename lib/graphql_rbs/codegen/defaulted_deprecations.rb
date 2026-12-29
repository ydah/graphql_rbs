# frozen_string_literal: true

module GraphqlRbs
  module Codegen
    # graphql-ruby refuses @deprecated on every non-null argument, although one with a default value is optional. So the
    # schema is built without these, and gets their reasons afterwards.
    module DefaultedDeprecations
      Nodes = GraphQL::Language::Nodes

      class << self
        # The block builds the schema after it took the reasons out of the source, into a Hash by the names that lead to
        # the argument.
        def build(build, source)
          build.call(source)
        rescue ArgumentError
          schema = yield(reasons = {})
          raise if reasons.empty?

          reasons.each { |names, reason| give_back(schema, names, reason) }
          schema
        end

        def take_from_sdl(node, reasons, path = [])
          return take_from_argument(node, reasons, path) if node.is_a?(Nodes::InputValueDefinition)

          node.merge(%i[definitions fields arguments].select { |member| node.respond_to?(member) }.to_h do |member|
            [member, node.public_send(member).map { |child| take_from_sdl(child, reasons, [*path, name(child)]) }]
          end)
        end

        def take_from_json(value, reasons, path = [])
          case value
          when Array then value.map { |item| take_from_json(item, reasons, path) }
          when Hash
            path = [*path, value.key?("locations") ? "@#{value["name"]}" : value["name"]] if value["name"]
            if value["deprecationReason"] && value["defaultValue"] && value["type"]["kind"] == "NON_NULL"
              reasons[path] = value["deprecationReason"]
              value = value.except("deprecationReason")
            end
            value.transform_values { |item| take_from_json(item, reasons, path) }
          else value
          end
        end

        private

        def take_from_argument(node, reasons, path)
          deprecated = node.directives.find { |directive| directive.name == "deprecated" }
          return node unless deprecated && !node.default_value.nil? && node.type.is_a?(Nodes::NonNullType)

          reasons[path] = deprecated.arguments.first&.value || GraphQL::Schema::Directive::DEFAULT_DEPRECATION_REASON
          node.merge(directives: node.directives - [deprecated])
        end

        def name(node) = node.is_a?(Nodes::DirectiveDefinition) ? "@#{node.name}" : node.name

        def give_back(schema, names, reason)
          owner, *field, argument = names
          member = owner.start_with?("@") ? schema.directives.fetch(owner.delete_prefix("@")) : schema.get_type(owner)
          member = member.get_field(field.first) if field.any?
          GraphQL::Schema::Member::HasDeprecationReason.instance_method(:deprecation_reason=)
                                                       .bind_call(member.arguments.fetch(argument), reason)
        end
      end
    end
  end
end
