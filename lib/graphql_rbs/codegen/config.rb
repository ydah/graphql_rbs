# frozen_string_literal: true

require "yaml"

module GraphqlRbs
  module Codegen
    Config = Data.define(:root, :schema, :documents, :namespace, :ruby_out, :rbs_out, :rbi_out, :sorbet_sigil,
                         :enum_unknown, :scalars, :persisted_documents, :testing) do
      def self.load(path)
        raw = YAML.safe_load_file(path) || {}
        raise Error, "#{path}: expected a mapping" unless raw.is_a?(Hash)

        new(root: File.dirname(path), **parse(raw, path))
      rescue Psych::DisallowedClass => e
        raise Error, "#{path}: #{e.message}; put the value in quotes"
      end

      def self.parse(raw, path)
        fail_with = ->(message) { raise Error, "#{path}: #{message}" }
        verify(raw, fail_with)
        { schema: raw["schema"], documents: Array(raw["documents"]), namespace: raw["namespace"],
          ruby_out: raw["output"]["ruby"], rbs_out: raw["output"]["rbs"], rbi_out: raw["output"]["rbi"],
          sorbet_sigil: sorbet_sigil(raw), enum_unknown: raw.fetch("enum_unknown", "value"),
          persisted_documents: raw["persisted_documents"], testing: raw["testing"],
          scalars: parse_scalars(raw.fetch("scalars", {}), fail_with) }
      end

      def self.verify(raw, fail_with)
        missing = missing_keys(raw)
        fail_with.call("missing required key(s): #{missing.join(", ")}") unless missing.empty?
        fail_with.call("namespace must be a constant path") unless raw["namespace"].match?(/\A[A-Z]\w*(::[A-Z]\w*)*\z/)
        unless %w[value raise].include?(raw.fetch("enum_unknown", "value"))
          fail_with.call("enum_unknown must be value or raise")
        end
        %w[persisted_documents testing].each do |key|
          fail_with.call("#{key} must be a path") unless raw[key].nil? || raw[key].is_a?(String)
        end
      end

      # With RBI files Sorbet need not read the generated Ruby files, which only have types for its RBS comments.
      def self.sorbet_sigil(raw) = raw.fetch("sorbet_sigil", raw["output"]["rbi"] ? "ignore" : "true").to_s

      def self.missing_keys(raw)
        %w[schema documents namespace output].reject { |key| raw[key] } +
          %w[ruby rbs].reject { |key| raw.dig("output", key) }.map { |key| "output.#{key}" }
      end

      def self.parse_scalars(raw, fail_with)
        raw.to_h do |name, spec|
          unless spec.is_a?(Hash) && spec["coder"] && spec["type"]
            fail_with.call("scalars.#{name} needs both coder and type")
          end

          type = spec["type"].to_s
          [name, { coder: spec["coder"].to_s, type: type.include?("|") ? "(#{type})" : type,
                   sample: spec["sample"] }]
        end
      end
    end
  end
end
