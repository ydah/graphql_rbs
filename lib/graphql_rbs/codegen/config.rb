# frozen_string_literal: true

require "yaml"

module GraphqlRbs
  module Codegen
    CONFIG_KEYS = %w[schema documents namespace output autoload sorbet_sigil enum_unknown persisted_documents
                     testing scalars].freeze
    CONFIG_CHOICES = { "autoload" => %w[false true], "enum_unknown" => %w[value raise],
                       "sorbet_sigil" => %w[ignore false true strict strong] }.freeze
    private_constant :CONFIG_KEYS, :CONFIG_CHOICES

    Config = Data.define(:root, :schema, :documents, :namespace, :ruby_out, :rbs_out, :rbi_out, :autoload,
                         :sorbet_sigil, :enum_unknown, :scalars, :persisted_documents, :testing) do
      def self.load(path)
        raw = YAML.safe_load_file(path, aliases: true) || {}
        raise Error, "#{path}: expected a mapping" unless raw.is_a?(Hash)

        new(root: File.dirname(path), **parse(raw, path))
      rescue Errno::ENOENT
        raise Error, "config not found: #{path}"
      rescue Psych::DisallowedClass => e
        raise Error, "#{path}: #{e.message}; put the value in quotes"
      rescue Psych::SyntaxError => e
        raise Error, e.message # which has the path
      rescue Psych::Exception => e
        raise Error, "#{path}: #{e.message}"
      end

      def self.parse(raw, path)
        fail_with = ->(message) { raise Error, "#{path}: #{message}" }
        verify(raw, fail_with)
        { schema: raw["schema"], documents: Array(raw["documents"]), namespace: raw["namespace"],
          ruby_out: raw["output"]["ruby"], rbs_out: raw["output"]["rbs"], rbi_out: raw["output"]["rbi"],
          autoload: raw["autoload"].to_s == "true", sorbet_sigil: sorbet_sigil(raw),
          enum_unknown: raw.fetch("enum_unknown", "value"),
          persisted_documents: raw["persisted_documents"], testing: raw["testing"],
          scalars: parse_scalars(raw["scalars"].to_h, fail_with) }
      end

      def self.verify(raw, fail_with)
        verify_keys(raw, fail_with)
        missing = missing_keys(raw)
        fail_with.call("missing required key(s): #{missing.join(", ")}") unless missing.empty?
        verify_paths(raw, fail_with)
        unless raw["namespace"].to_s.match?(/\A[A-Z]\w*(::[A-Z]\w*)*\z/)
          fail_with.call("namespace must be a constant path")
        end
        CONFIG_CHOICES.each do |key, values|
          fail_with.call("#{key} must be #{values.join(" or ")}") unless values.include?(raw.fetch(key, values[0]).to_s)
        end
      end

      def schema_path = File.expand_path(schema, root)

      # A misspelled key would leave its default in place without a word.
      def self.verify_keys(raw, fail_with)
        unknown = raw.keys - CONFIG_KEYS
        { "output" => %w[ruby rbs rbi], "scalars" => nil }.each do |key, known|
          value = raw[key] || {}
          fail_with.call("#{key} must be a mapping") unless value.is_a?(Hash)
          unknown += (value.keys - known).map { |name| "#{key}.#{name}" } if known
        end
        fail_with.call("unknown key(s): #{unknown.join(", ")}") unless unknown.empty?
      end

      def self.verify_paths(raw, fail_with)
        paths = raw.slice("schema", "persisted_documents", "testing").compact.to_a +
                raw["output"].compact.map { |key, path| ["output.#{key}", path] } +
                Array(raw["documents"]).map { |path| ["documents", path] }
        paths.each { |key, path| fail_with.call("#{key} must be a path") unless path.is_a?(String) }
      end

      # With RBI files Sorbet need not read the generated Ruby files, which only have types for its RBS comments.
      def self.sorbet_sigil(raw) = raw.fetch("sorbet_sigil", raw["output"]["rbi"] ? "ignore" : "true").to_s

      def self.missing_keys(raw)
        %w[schema documents namespace output].reject { |key| raw[key] } +
          %w[ruby rbs].reject { |key| raw.dig("output", key) }.map { |key| "output.#{key}" }
      end

      # A coder of the application is not loaded here, but a misspelled one of the runtime would fail only on a value.
      def self.verify_coder(scalar, coder, fail_with)
        name = coder[/\A(?:::)?GraphqlRbs::Scalars::(.+)\z/, 1]
        return if name.nil? || Scalars.constants.map(&:to_s).include?(name)

        fail_with.call("scalars.#{scalar}.coder: there is no #{coder}, only #{Scalars.constants.sort.join(", ")}")
      end

      def self.rbs_type?(text)
        !RBS::Parser.parse_type(text, require_eof: true).nil?
      rescue RBS::ParsingError
        false
      end

      def self.parse_scalars(raw, fail_with)
        raw.to_h do |name, spec|
          unless spec.is_a?(Hash) && spec["coder"] && spec["type"]
            fail_with.call("scalars.#{name} needs both coder and type")
          end
          unknown = spec.keys - %w[coder type sample]
          fail_with.call("unknown key(s): #{unknown.map { |key| "scalars.#{name}.#{key}" }.join(", ")}") if unknown.any?

          verify_coder(name, spec["coder"].to_s, fail_with)
          type = spec["type"].to_s
          fail_with.call("scalars.#{name}.type: #{type} is not an RBS type") unless rbs_type?(type)
          [name, { coder: spec["coder"].to_s, type: type.include?("|") ? "(#{type})" : type,
                   sample: spec["sample"] }]
        end
      end
    end
  end
end
