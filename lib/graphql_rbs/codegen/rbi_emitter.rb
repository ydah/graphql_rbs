# frozen_string_literal: true

module GraphqlRbs
  module Codegen
    # Sorbet signatures that do not depend on its experimental RBS comments.
    class RbiEmitter
      GENERICS = %w[Array Hash Set Range Enumerable Enumerator Class].freeze
      LITERALS = { String => "String", Symbol => "Symbol", Integer => "Integer", true => "TrueClass",
                   false => "FalseClass" }.freeze
      BASES = { RBS::Types::Bases::Bool => "T::Boolean", RBS::Types::Bases::Nil => "NilClass" }.freeze

      def self.type(rbs) = convert(RBS::Parser.parse_type(rbs))

      # Types that Sorbet cannot express become T.untyped.
      def self.convert(type)
        case type
        when RBS::Types::Optional then nilable(type.type)
        when RBS::Types::Union then union(type.types)
        when RBS::Types::Intersection then "T.all(#{type.types.map { |t| convert(t) }.join(", ")})"
        when RBS::Types::ClassInstance then instance(type)
        when RBS::Types::ClassSingleton then "T.class_of(#{type.name})"
        when RBS::Types::Tuple then "[#{type.types.map { |t| convert(t) }.join(", ")}]"
        when RBS::Types::Literal then literal(type.literal)
        else BASES.fetch(type.class, "T.untyped")
        end
      end

      def self.literal(value) = LITERALS[value] || LITERALS.fetch(value.class)

      def self.nilable(type)
        inner = convert(type)
        inner == "T.untyped" ? inner : "T.nilable(#{inner})"
      end

      def self.union(types)
        members = types.map { |t| convert(t) }.uniq
        members.size == 1 ? members.first : "T.any(#{members.join(", ")})"
      end

      def self.instance(type)
        name = type.name.to_s
        return name if type.args.empty?

        name = "T::#{name}" if GENERICS.include?(name)
        "#{name}[#{type.args.map { |t| convert(t) }.join(", ")}]"
      end
      private_class_method :convert, :literal, :nilable, :union, :instance

      def initialize(config)
        @config = config
      end

      def emit(program)
        files = {}
        types = program.types.map { |t| type(t) }
        fragments = program.fragments.map { |f| fragment(f) }
        files["types.rbi"] = file(nil, ["module Types", *body(types), "end"]) if types.any?
        files["fragments.rbi"] = file(nil, ["module Fragments", *body(fragments), "end"]) if fragments.any?
        program.operations.each { |op| files["#{op.file}.rbi"] = file(op.source, operation(op)) }
        files
      end

      private

      def file(source, lines)
        nested = @config.namespace.split("::").reverse.reduce(lines) do |inner, name|
          ["module #{name}", *indent(inner), "end"]
        end
        ["# typed: strict", "#{RubyEmitter::HEADER}#{" from #{source}" if source}. DO NOT EDIT.", "", *nested,
         ""].join("\n")
      end

      def indent(lines) = lines.map { |l| l.empty? ? l : "  #{l}" }

      def body(blocks) = indent(blocks.each_with_index.flat_map { |b, i| i.zero? ? b : ["", *b] })

      def short(const) = const.split("::").last

      def constant(name, type) = "#{name} = T.let(T.unsafe(nil), #{type})"

      # params: [[name, sig type, "" or the default as written in the def]]
      def method(name, params, returns, modifier: nil)
        sig = [modifier, ("params(#{params.map { |n, t, _| "#{n}: #{t}" }.join(", ")})" if params.any?), returns]
        list = params.map { |n, _, suffix| "#{n}#{suffix}" }.join(", ")
        ["sig { #{sig.compact.join(".")} }", "def #{name}#{"(#{list})" if params.any?}; end"]
      end

      def reader(name, rbs, modifier: nil)
        method(name, [], "returns(#{self.class.type(rbs)})", modifier:)
      end

      def constructor(fields) = method("initialize", fields, "void")

      def keywords(fields) = fields.map { |f| [f.name, self.class.type(IR.rbs(f.type)), ":"] }

      def arguments(list)
        list.map { |a| [a.name, self.class.type(IR.input_rbs(a)), a.optional ? ": nil" : ":"] }
      end

      def from_h(returns) = method("self.from_h", [["h", "T::Hash[String, T.untyped]", ""]], "returns(#{returns})")

      def type(node)
        node.is_a?(IR::Enum) ? enum(node) : input(node)
      end

      def enum(node)
        [*node.doc, "class #{short(node.const)} < GraphqlRbs::Enum",
         *body([node.values.flat_map { |name, _, doc| [*doc, constant(name, node.const)] },
                reader("self.values", "Array[#{node.const}]"),
                method("self.decode", [["raw", "String", ""]], "returns(#{node.const})")]), "end"]
      end

      def input(node)
        [*node.doc, "class #{short(node.const)} < GraphqlRbs::Object",
         *body([*node.fields.map { |f| [*f.doc, *reader(f.name, IR.input_rbs(f))] },
                constructor(arguments(node.fields)),
                reader("to_graphql", "Hash[String, untyped]")]), "end"]
      end

      def fragment(node)
        readers = node.fields.map { |f| [*f.doc, *reader(f.name, IR.rbs(f.type), modifier: "abstract")] }
        ["module #{short(node.const)}",
         *body([["extend T::Helpers", "interface!"], *includes(node), *node.children.map { |c| fragment(c) },
                *readers]), "end"]
      end

      def includes(node) = node.includes.empty? ? [] : [node.includes.map { |c| "include #{c}" }]

      def operation(op)
        ["class #{short(op.const)}",
         *body([%w[DOCUMENT OPERATION_NAME].map { |name| constant(name, "String") },
                *op.children.map { |c| child(c) }, klass(op.data), result(op), execute(op)]), "end"]
      end

      def execute(op)
        params = [["client", "GraphqlRbs::Client", ""], *arguments(op.variables)]
        return method("self.execute", params, "returns(#{op.const}::Result)") unless op.subscription?

        block = "T.proc.params(result: #{op.const}::Result).void"
        sig, definition = method("self.subscribe", [*params, ["block", block, ""]], "void")
        [sig, definition.sub("block)", "&block)")]
      end

      def child(node) = node.is_a?(IR::Union) ? union(node) : klass(node)

      def klass(node)
        readers = node.fields.map do |f|
          [*f.doc, *reader(f.name, IR.rbs(f.type), modifier: ("override" if f.override))]
        end
        ["class #{short(node.const)} < GraphqlRbs::Object",
         *body([*includes(node), *node.children.map { |c| child(c) }, *readers, constructor(keywords(node.fields)),
                from_h(node.const)]), "end"]
      end

      def union(node)
        classes = [*node.variants.map { |_, k| k }, node.fallback].compact
        ["module #{short(node.const)}",
         *body([*classes.map { |k| klass(k) }, from_h(self.class.type(classes.map(&:const).join(" | ")))]), "end"]
      end

      def result(op)
        data = "#{op.const}::Data"
        fields = { "data" => "#{data}?", "errors" => "Array[GraphqlRbs::Error]",
                   "extensions" => "Hash[String, untyped]?" }
        ["class Result < GraphqlRbs::Object",
         *body([*fields.map { |name, rbs| reader(name, rbs) },
                constructor(fields.map { |name, rbs| [name, self.class.type(rbs), ":"] }),
                reader("data!", data)]), "end"]
      end
    end
  end
end
