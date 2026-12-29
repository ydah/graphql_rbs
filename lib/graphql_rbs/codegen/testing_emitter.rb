# frozen_string_literal: true

module GraphqlRbs
  module Codegen
    # Writes what GraphqlRbs::Testing.data needs to know about each operation's response. A shape is a Hash (an object's
    # fields) or one of [:value, sample], [:typename, default], [:sample_missing, scalar], [:null, shape],
    # [:list, shape] and [:union, { typename => shape }, shape of the other types or nil].
    class TestingEmitter
      SAMPLES = { "Integer" => 1, "Float" => 1.0, "bool" => true }.freeze
      CODER_SAMPLES = { "GraphqlRbs::Scalars::ISO8601Time" => "2000-01-01T00:00:00Z",
                        "GraphqlRbs::Scalars::ISO8601Date" => "2000-01-01",
                        "GraphqlRbs::Scalars::BigDecimal" => "1.0" }.freeze

      def initialize(config)
        @config = config
      end

      def emit(program)
        @enums = program.types.grep(IR::Enum).to_h { |enum| [enum.const, enum.values.first[1]] }
        operations = program.operations.flat_map do |op|
          lines = render(object(op.data, op.children))
          ["", *wrap("GraphqlRbs::Testing.register(#{op.const.inspect}, ", lines, ")")]
        end
        ["# frozen_string_literal: true", "#{RubyEmitter::HEADER}. DO NOT EDIT.", "", 'require "graphql_rbs/testing"',
         *operations, ""].join("\n")
      end

      private

      def object(node, children = node.children)
        nodes = children.map { |child| child.is_a?(IR::Alias) ? child.node : child }.to_h { |child| [child.const, child] }
        node.fields.to_h { |field| [field.key, shape(field.type, field.key, nodes)] }
      end

      def shape(type, key, nodes)
        case type
        when IR::Nullable then [:null, shape(type.of, key, nodes)]
        when IR::List then [:list, shape(type.of, key, nodes)]
        else named(type, key, nodes)
        end
      end

      def named(type, key, nodes)
        case type.kind
        when :object then object(nodes.fetch(type.const))
        when :union
          union = nodes.fetch(type.const)
          [:union, union.variants.to_h { |name, node| [name, object(node)] }, union.fallback && object(union.fallback)]
        when :enum then [:value, @enums.fetch(type.const)]
        when :typename then [:typename, type.name]
        when :scalar then scalar(type, key)
        else [:value, SAMPLES.fetch(type.rbs, key)]
        end
      end

      def scalar(type, key)
        config = @config.scalars.fetch(type.name)
        return [:value, config[:sample]] unless config[:sample].nil?
        return [:value, CODER_SAMPLES[type.const]] if CODER_SAMPLES.key?(type.const)
        return [:sample_missing, type.name] unless type.const == "GraphqlRbs::Scalars::Passthrough"

        { "String" => [:value, key], "untyped" => [:value, {}] }.fetch(type.rbs) do
          SAMPLES.key?(type.rbs) ? [:value, SAMPLES[type.rbs]] : [:sample_missing, type.name]
        end
      end

      # The shape as lines of Ruby, one field per line.
      def render(shape)
        case shape
        when Hash then fields(shape)
        when Array
          tag, *rest = shape
          return ["[#{tag.inspect}, #{rest.first.inspect}]"] if %i[value typename sample_missing].include?(tag)

          parts = rest.map { |part| render(part) }
          wrap("[#{tag.inspect}, ", parts.reduce { |left, right| join(left, right) }, "]")
        else [shape.inspect]
        end
      end

      def fields(shape)
        return ["{}"] if shape.empty?

        ["{", *shape.flat_map { |key, value| wrap("#{key.inspect} => ", render(value), ",") }.map { |l| "  #{l}" }, "}"]
      end

      def join(left, right) = [*left[..-2], "#{left.last}, #{right.first}", *right.drop(1)]

      def wrap(prefix, lines, suffix)
        head, *tail = lines
        lines = ["#{prefix}#{head}", *tail]
        [*lines[..-2], "#{lines.last}#{suffix}"]
      end
    end
  end
end
