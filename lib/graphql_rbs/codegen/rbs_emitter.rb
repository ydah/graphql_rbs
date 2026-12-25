# frozen_string_literal: true

module GraphqlRbs
  module Codegen
    class RbsEmitter
      FROM_H = "(Hash[String, untyped] h)"

      def initialize(config)
        @config = config
      end

      def emit(program)
        files = {}
        types = program.types.map { |t| type(t) }
        fragments = program.fragments.map { |f| fragment(f) }
        files["types.rbs"] = file(nil, ["module Types", *blocks(types), "end"]) if types.any?
        files["fragments.rbs"] = file(nil, ["module Fragments", *blocks(fragments), "end"]) if fragments.any?
        program.operations.each { |op| files["#{op.file}.rbs"] = file(op.source, operation(op)) }
        files
      end

      private

      def file(source, lines)
        nested = @config.namespace.split("::").reverse.reduce(lines) do |inner, name|
          ["module #{name}", *indent(inner), "end"]
        end
        ["#{RubyEmitter::HEADER}#{" from #{source}" if source}. DO NOT EDIT.", "", *nested, ""].join("\n")
      end

      def indent(lines) = lines.map { |l| l.empty? ? l : "  #{l}" }

      def blocks(list) = indent(list.each_with_index.flat_map { |b, i| i.zero? ? b : ["", *b] })

      def members(nested, lines) = indent([*nested.flat_map { |n| [*n, ""] }, *lines])

      def short(const) = const.split("::").last

      def type(node)
        if node.is_a?(IR::Enum)
          return [*node.doc, "class #{short(node.const)} < GraphqlRbs::Enum",
                  *indent([*node.values.flat_map { |c, _, doc| [*doc, "#{c}: #{node.const}"] },
                           "def self.values: () -> Array[#{node.const}]",
                           "def self.decode: (String raw) -> #{node.const}"]), "end"]
        end

        sig = node.fields.map { |f| "#{"?" if f.optional}#{f.name}: #{IR.input_rbs(f)}" }.join(", ")
        [*node.doc, "class #{short(node.const)} < GraphqlRbs::Object",
         *indent([*node.fields.flat_map { |f| [*f.doc, "attr_reader #{f.name}: #{IR.input_rbs(f)}"] },
                  "def initialize: (#{sig}) -> void", "def to_graphql: () -> Hash[String, untyped]"]), "end"]
      end

      # Plain methods rather than attr_reader: an attr_reader would declare an instance variable, and Steep rejects
      # the narrower type the including class gives the same variable.
      def fragment(node)
        ["module #{short(node.const)}",
         *members(node.children.map { |c| fragment(c) },
                  [*includes(node),
                   *node.fields.flat_map { |f| [*f.doc, "def #{f.name}: () -> #{IR.rbs(f.type)}"] }]), "end"]
      end

      def includes(node) = node.includes.map { |c| "include #{c}" }

      def operation(op)
        variables = op.variables.map { |v| "#{"?" if v.optional}#{v.name}: #{IR.input_rbs(v)}" }
        ["class #{short(op.const)}",
         *members([["DOCUMENT: String", "OPERATION_NAME: String"], *op.children.map { |c| child(c) }, klass(op.data),
                   result(op)],
                  [execute(op, ["GraphqlRbs::Client client", *variables].join(", "))]), "end"]
      end

      def execute(op, params)
        result = "#{op.const}::Result"
        return "def self.subscribe: (#{params}) { (#{result}) -> void } -> void" if op.subscription?

        "def self.execute: (#{params}) -> #{result}"
      end

      def child(node) = node.is_a?(IR::Union) ? union(node) : klass(node)

      def klass(node)
        init = node.fields.map { |f| "#{f.name}: #{IR.rbs(f.type)}" }.join(", ")
        ["class #{short(node.const)} < GraphqlRbs::Object",
         *members(node.children.map { |c| child(c) },
                  [*includes(node), *node.fields.flat_map { |f| [*f.doc, "attr_reader #{f.name}: #{IR.rbs(f.type)}"] },
                   "def initialize: (#{init}) -> void", "def self.from_h: #{FROM_H} -> #{node.const}"]), "end"]
      end

      def union(node)
        classes = [*node.variants.map { |_, k| k }, node.fallback].compact
        ["module #{short(node.const)}",
         *members(classes.map { |k| klass(k) },
                  ["def self.from_h: #{FROM_H} -> (#{classes.map(&:const).join(" | ")})"]), "end"]
      end

      def result(op)
        data = "#{op.const}::Data"
        ["class Result < GraphqlRbs::Object",
         *indent(["attr_reader data: #{data}?", "attr_reader errors: Array[GraphqlRbs::Error]",
                  "attr_reader extensions: Hash[String, untyped]?",
                  "def initialize: (data: #{data}?, errors: Array[GraphqlRbs::Error], " \
                  "extensions: Hash[String, untyped]?) -> void",
                  "def data!: () -> #{data}"]), "end"]
      end
    end
  end
end
